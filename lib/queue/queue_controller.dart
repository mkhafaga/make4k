import 'dart:collection';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../pipeline/upscale_plan.dart';
import 'image_header.dart';

enum QueueItemState { reading, ready, unreadable }

/// One image waiting to be made 4K.
class QueueItem {
  QueueItem(this.path);

  final String path;
  QueueItemState state = QueueItemState.reading;
  int? width;
  int? height;
  String? error;

  String get name => p.basename(path);

  int? get aiPasses {
    final w = width, h = height;
    return w == null || h == null ? null : planAiPasses(w > h ? w : h);
  }

  ({int width, int height})? get outputDims {
    final w = width, h = height;
    return w == null || h == null ? null : outputSize(w, h);
  }
}

/// Result of adding paths: how many images were queued and how many dropped
/// files were skipped (not images, or already queued).
typedef AddResult = ({int added, int notImages, int duplicates});

/// Runs file work off the UI thread.
typedef BackgroundRunner = Future<R> Function<R>(R Function() work);

Future<R> _runInIsolate<R>(R Function() work) => Isolate.run(work);

/// The list of images to process.
class QueueController extends ChangeNotifier {
  /// [background] runs folder listing and size reading; tests can run it inline.
  QueueController({BackgroundRunner? background}) : _background = background ?? _runInIsolate;

  final BackgroundRunner _background;
  final List<QueueItem> _items = [];

  UnmodifiableListView<QueueItem> get items => UnmodifiableListView(_items);
  bool get isEmpty => _items.isEmpty;

  static String _key(String path) => p.normalize(p.absolute(path)).toLowerCase();

  /// Adds image files and every image inside the given folders (recursively),
  /// then reads each image's size in the background.
  Future<AddResult> addPaths(Iterable<String> paths) async {
    final known = {for (final i in _items) _key(i.path)};
    final added = <QueueItem>[];
    var notImages = 0, duplicates = 0;

    void consider(String path) {
      if (!isSupportedImage(path)) {
        notImages++;
      } else if (!known.add(_key(path))) {
        duplicates++;
      } else {
        added.add(QueueItem(p.normalize(p.absolute(path))));
      }
    }

    for (final path in paths) {
      if (FileSystemEntity.isDirectorySync(path)) {
        final files = await _background(() => _imagesIn(path));
        files.forEach(consider);
      } else if (FileSystemEntity.isFileSync(path)) {
        consider(path);
      }
    }

    if (added.isNotEmpty) {
      _items.addAll(added);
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
      final size = await _background(() => readImageSize(path));
      item
        ..width = size.width
        ..height = size.height
        ..state = QueueItemState.ready;
    } on Object {
      item
        ..state = QueueItemState.unreadable
        ..error = "Can't read this image (unsupported or damaged file)";
    }
    if (_items.contains(item)) notifyListeners();
  }

  void remove(QueueItem item) {
    if (_items.remove(item)) notifyListeners();
  }

  void clear() {
    if (_items.isEmpty) return;
    _items.clear();
    notifyListeners();
  }
}

/// Image files in [dir] and its subfolders, sorted by path.
List<String> _imagesIn(String dir) {
  final files = <String>[];
  try {
    for (final e in Directory(dir).listSync(recursive: true, followLinks: false)) {
      if (e is File && isSupportedImage(e.path)) files.add(e.path);
    }
  } on FileSystemException {
    // Unreadable subfolder: keep what was found.
  }
  files.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  return files;
}
