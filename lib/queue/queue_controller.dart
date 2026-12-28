import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../engine/engine_service.dart';
import '../pipeline/image_ops.dart' show ImageDecodeException, SaveException, osMessage;
import '../pipeline/upscale_pipeline.dart';
import '../pipeline/upscale_plan.dart';
import 'failure_log.dart';
import 'image_header.dart';

enum QueueItemState {
  /// Size still being read.
  reading,

  /// Waiting to be made 4K.
  ready,

  /// Being made 4K right now.
  working,
  done,
  failed,
  cancelled,

  /// Not an image we can read; never processed.
  unreadable,
}

/// One image in the list.
class QueueItem {
  QueueItem(this.path);

  final String path;
  QueueItemState state = QueueItemState.reading;
  int? width;
  int? height;
  String? error;

  /// While working: the current step and this image's progress (0..1).
  UpscaleStage? stage;
  double progress = 0;

  /// When done: where the 4K image was saved.
  UpscaleResult? result;

  /// The output settings its planned work is shown for (kept in step with
  /// [QueueController.output]).
  OutputOptions output = const OutputOptions();

  CancelToken? _cancel;

  String get name => p.basename(path);

  /// How this image becomes 4K with [output], once its size is known.
  ShapePlan? get shapePlan {
    final w = width, h = height;
    return w == null || h == null ? null : planShapeFor(w, h, output);
  }

  int? get aiPasses => shapePlan?.aiPasses;

  ({int width, int height})? get outputDims {
    final plan = shapePlan;
    return plan == null ? null : (width: plan.width, height: plan.height);
  }

  /// Will be included when "Make 4K" is pressed.
  bool get isPending =>
      state == QueueItemState.ready || state == QueueItemState.failed || state == QueueItemState.cancelled;
}

/// Result of adding paths: how many images were queued and how many dropped
/// files were skipped (not images, or already queued).
typedef AddResult = ({int added, int notImages, int duplicates});

/// Outcome of one "Make 4K" run.
typedef RunSummary = ({int done, int failed, int cancelled, String? lastOutput});

/// Runs file work off the UI thread.
typedef BackgroundRunner = Future<R> Function<R>(R Function() work);

Future<R> _runInIsolate<R>(R Function() work) => Isolate.run(work);

// Background jobs are built here so they capture only the path, never the
// controller (whose listeners reach the widget tree and can't be sent).
List<String> Function() _listImagesJob(String dir) =>
    () => _imagesIn(dir);

({int width, int height}) Function() _readSizeJob(String path) =>
    () => readImageSize(path);

/// Short, user-facing reason an image failed.
String describeFailure(Object error) => switch (error) {
  ImageDecodeException(:final message) => message,
  SaveException(:final message) => message,
  OutputFolderException(:final message) => message,
  EngineException(:final message) => message,
  FileSystemException() => 'File error: ${osMessage(error)}${error.path == null ? '' : ' (${error.path})'}',
  OutOfMemoryError() => 'Not enough memory for this image',
  _ => 'Unexpected error: $error',
};

/// Everything known about a failure, for the log file.
String failureDetails(Object error) => switch (error) {
  ImageDecodeException(:final details) => details,
  SaveException(:final path, :final details) => '$path: $details',
  EngineException(:final details) => details,
  _ => error.toString(),
};

/// The list of images, and running "Make 4K" over it one image at a time.
class QueueController extends ChangeNotifier {
  /// [background] runs folder listing and size reading; tests can run it inline.
  /// Failures are written to [log] when given.
  QueueController({BackgroundRunner? background, this.log}) : _background = background ?? _runInIsolate;

  final BackgroundRunner _background;

  /// Where failures are recorded, one line each.
  final FailureLog? log;
  final List<QueueItem> _items = [];

  UnmodifiableListView<QueueItem> get items => UnmodifiableListView(_items);
  bool get isEmpty => _items.isEmpty;

  // ---- run state ----
  bool _running = false;
  bool _stopRequested = false;

  /// The finished image being made 4K again, when this run is only for it.
  QueueItem? _redo;

  /// Whether waiting images belong to the current run (not in a redo).
  bool get _takesWaiting => _running && _redo == null;
  QueueItem? _current;
  int _runTotal = 0;
  int _runFinished = 0;

  bool get isRunning => _running;
  QueueItem? get current => _current;

  /// Images in this run, and how many are finished (done, failed or cancelled).
  int get runTotal => _runTotal;
  int get runFinished => _runFinished;

  /// Progress of the whole run (0..1).
  double get overallProgress =>
      _runTotal == 0 ? 0 : ((_runFinished + (_current?.progress ?? 0)) / _runTotal).clamp(0.0, 1.0);

  bool get hasPending => _items.any((i) => i.isPending || i.state == QueueItemState.reading);

  OutputOptions _output = const OutputOptions();

  /// The output settings the planned work in the list is shown for (shape:
  /// target size and AI passes). Set when settings change and by [start].
  OutputOptions get output => _output;
  set output(OutputOptions value) {
    if (value == _output) return;
    _output = value;
    for (final i in _items) {
      i.output = value;
    }
    notifyListeners();
  }

  static String _key(String path) => p.normalize(p.absolute(path)).toLowerCase();

  /// Adds image files and every image inside the given folders (recursively),
  /// then reads each image's size in the background. Images added during a
  /// run are included in it, unless it only redoes one image.
  Future<AddResult> addPaths(Iterable<String> paths) async {
    final candidates = <String>[];
    for (final path in paths) {
      if (FileSystemEntity.isDirectorySync(path)) {
        candidates.addAll(await _background(_listImagesJob(path)));
      } else if (FileSystemEntity.isFileSync(path)) {
        candidates.add(path);
      }
    }

    // Checked against the list only now, after the last await: another add
    // may have finished while a folder was being listed (#48).
    final known = {for (final i in _items) _key(i.path)};
    final added = <QueueItem>[];
    var notImages = 0, duplicates = 0;
    for (final path in candidates) {
      if (!isQueueableImage(path)) {
        notImages++;
      } else if (!known.add(_key(path))) {
        duplicates++;
      } else {
        added.add(QueueItem(p.normalize(p.absolute(path)))..output = _output);
      }
    }

    if (added.isNotEmpty) {
      _items.addAll(added);
      if (_takesWaiting) _runTotal += added.length;
      notifyListeners();
      for (final item in added) {
        await _readSize(item);
      }
    }
    return (added: added.length, notImages: notImages, duplicates: duplicates);
  }

  Future<void> _readSize(QueueItem item) async {
    final path = item.path;
    try {
      final size = await _background(_readSizeJob(path));
      item
        ..width = size.width
        ..height = size.height
        ..state = QueueItemState.ready;
    } on Object catch (e) {
      item
        ..state = QueueItemState.unreadable
        ..error = describeFailure(e);
      log?.add(path, item.error!, failureDetails(e));
      if (_takesWaiting) _runTotal--; // won't be processed
    }
    if (_items.contains(item)) notifyListeners();
  }

  /// Removes an image from the list. The image being processed can't be
  /// removed; cancel it instead.
  void remove(QueueItem item) {
    if (item == _current) return;
    if (_takesWaiting && (item.isPending || item.state == QueueItemState.reading)) _runTotal--;
    if (_items.remove(item)) notifyListeners();
  }

  /// Empties the list (not while a run is in progress).
  void clear() {
    if (_items.isEmpty || _running) return;
    _items.clear();
    notifyListeners();
  }

  /// Makes every pending image 4K, one at a time. Failed and cancelled images
  /// from an earlier run are retried.
  ///
  /// With [redo], makes only that finished image 4K again. Its earlier result
  /// stays on disk (the new one gets its own name), and is what the list shows
  /// again if the redo is cancelled.
  Future<RunSummary> start(
    Upscaler upscaler, {
    required UpscaleModel model,
    required int gpuId,
    bool detailBoost = true,
    bool restoreFaces = false,
    OutputOptions output = const OutputOptions(),
    QueueItem? redo,
  }) async {
    if (_running || (redo != null && (redo.state != QueueItemState.done || !_items.contains(redo)))) {
      return (done: 0, failed: 0, cancelled: 0, lastOutput: null);
    }
    this.output = output;
    if (redo == null) {
      for (final i in _items) {
        if (i.state == QueueItemState.failed || i.state == QueueItemState.cancelled) {
          i
            ..state = QueueItemState.ready
            ..error = null;
        }
      }
    }
    _running = true;
    _redo = redo;
    _stopRequested = false;
    _runFinished = 0;
    _runTotal = redo != null ? 1 : _items.where((i) => i.isPending || i.state == QueueItemState.reading).length;
    notifyListeners();

    var done = 0, failed = 0, cancelled = 0;
    String? lastOutput;
    try {
      while (!_stopRequested) {
        if (redo != null && _runFinished > 0) break;
        final next = redo ?? _items.where((i) => i.state == QueueItemState.ready).firstOrNull;
        if (next == null) {
          // Images still having their size read join as soon as they're ready.
          if (_items.any((i) => i.state == QueueItemState.reading)) {
            await Future<void>.delayed(const Duration(milliseconds: 50));
            continue;
          }
          break;
        }

        final token = CancelToken();
        _current = next
          ..state = QueueItemState.working
          ..stage = UpscaleStage.preparing
          ..progress = 0
          .._cancel = token;
        notifyListeners();

        try {
          final result = await upscaler.run(
            next.path,
            model: model,
            gpuId: gpuId,
            cancel: token,
            detailBoost: detailBoost,
            restoreFaces: restoreFaces,
            output: output,
            onProgress: (stage, value) {
              next
                ..stage = stage
                ..progress = value;
              notifyListeners();
            },
          );
          next
            ..result = result
            ..state = QueueItemState.done
            ..progress = 1;
          lastOutput = result.outputPath;
          done++;
        } on UpscaleCancelled {
          next.state = redo == null ? QueueItemState.cancelled : QueueItemState.done;
          cancelled++;
        } on Object catch (e) {
          // Whatever went wrong, it stays with this image: the run moves on.
          next
            ..state = QueueItemState.failed
            ..error = describeFailure(e);
          log?.add(next.path, next.error!, failureDetails(e));
          failed++;
        }
        next
          ..stage = null
          .._cancel = null;
        _current = null;
        _runFinished++;
        notifyListeners();
      }
    } finally {
      _running = false;
      _redo = null;
      _current = null;
      notifyListeners();
    }
    return (done: done, failed: failed, cancelled: cancelled, lastOutput: lastOutput);
  }

  /// Stops the image being processed; the run continues with the next one.
  void cancelCurrent() => _current?._cancel?.cancel();

  /// Stops the run. Images not reached yet stay in the list, ready.
  void cancelAll() {
    if (!_running) return;
    _stopRequested = true;
    cancelCurrent();
    notifyListeners();
  }
}

/// Image files in [dir] and its subfolders, sorted by path.
List<String> _imagesIn(String dir) {
  final files = <String>[];
  try {
    for (final e in Directory(dir).listSync(recursive: true, followLinks: false)) {
      if (e is File && isQueueableImage(e.path)) files.add(e.path);
    }
  } on FileSystemException {
    // Unreadable subfolder: keep what was found.
  }
  files.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  return files;
}
