import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:make4k/engine/engine_service.dart';
import 'package:make4k/pipeline/image_ops.dart';
import 'package:make4k/pipeline/upscale_pipeline.dart';
import 'package:make4k/pipeline/upscale_plan.dart';
import 'package:make4k/queue/failure_log.dart';
import 'package:make4k/queue/queue_controller.dart';
import 'package:path/path.dart' as p;

/// An upscaler the test drives by hand: each run waits until [finish] or
/// [fail] is called for its file, and stops when cancelled.
class FakeUpscaler implements Upscaler {
  final calls = <String>[];
  final boosts = <bool>[];
  final _pending = <String, Completer<UpscaleResult>>{};
  final _progress = <String, UpscaleProgress?>{};

  @override
  Future<UpscaleResult> run(
    String inputPath, {
    required UpscaleModel model,
    required int gpuId,
    UpscaleProgress? onProgress,
    CancelToken? cancel,
    bool detailBoost = true,
    bool restoreFaces = false,
    OutputOptions output = const OutputOptions(),
  }) {
    final name = p.basename(inputPath);
    calls.add(name);
    boosts.add(detailBoost);
    final c = Completer<UpscaleResult>();
    _pending[name] = c;
    _progress[name] = onProgress;
    // Poll the token like the real pipeline does between steps.
    Timer.periodic(const Duration(milliseconds: 5), (t) {
      if (c.isCompleted) {
        t.cancel();
      } else if (cancel?.isCancelled ?? false) {
        t.cancel();
        c.completeError(UpscaleCancelled());
      }
    });
    return c.future;
  }

  void progress(String name, double v) => _progress[name]?.call(UpscaleStage.upscaling, v);

  void finish(String name) => _pending[name]!.complete(
    UpscaleResult(
      outputPath: p.join(p.dirname(name), '${p.basenameWithoutExtension(name)}_4K.png'),
      sourceWidth: 10,
      sourceHeight: 10,
      width: 3840,
      height: 3840,
      aiPasses: 2,
    ),
  );

  void fail(String name, Object error) => _pending[name]!.completeError(error);
}

void main() {
  late Directory tmp;
  late QueueController q;
  late FakeUpscaler up;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('make4k_run_');
    q = QueueController();
    up = FakeUpscaler();
    final png = img.encodePng(img.Image(width: 10, height: 10));
    final files = [
      for (final n in ['a', 'b', 'c']) File(p.join(tmp.path, '$n.png'))..writeAsBytesSync(png),
    ];
    await q.addPaths(files.map((f) => f.path));
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<void> tick() => Future<void>.delayed(const Duration(milliseconds: 30));

  QueueItem item(String name) => q.items.firstWhere((i) => i.name == name);

  test('processes images one at a time and reports progress', () async {
    final run = q.start(up, model: UpscaleModel.photo, gpuId: 1);
    await tick();
    expect(up.calls, ['a.png']);
    expect(item('a.png').state, QueueItemState.working);
    expect(q.runTotal, 3);

    up.progress('a.png', 0.5);
    expect(item('a.png').progress, 0.5);
    expect(q.overallProgress, closeTo(0.5 / 3, 1e-9));

    up.finish('a.png');
    await tick();
    expect(item('a.png').state, QueueItemState.done);
    expect(up.calls, ['a.png', 'b.png']);

    up.finish('b.png');
    await tick();
    up.fail('c.png', EngineException('AI engine failed (exit code 1)'));
    final summary = await run;

    expect(summary.done, 2);
    expect(summary.failed, 1);
    expect(item('c.png').state, QueueItemState.failed);
    expect(item('c.png').error, 'AI engine failed (exit code 1)');
    expect(q.isRunning, isFalse);
  });

  test('cancel current skips to the next image', () async {
    final run = q.start(up, model: UpscaleModel.photo, gpuId: 1);
    await tick();
    q.cancelCurrent();
    await tick();
    expect(item('a.png').state, QueueItemState.cancelled);
    expect(up.calls, ['a.png', 'b.png']);
    up.finish('b.png');
    await tick();
    up.finish('c.png');
    final summary = await run;
    expect((summary.done, summary.cancelled), (2, 1));
  });

  test('cancel all stops the run and leaves the rest ready', () async {
    final run = q.start(up, model: UpscaleModel.photo, gpuId: 1);
    await tick();
    q.cancelAll();
    final summary = await run;
    expect(summary.cancelled, 1);
    expect(item('a.png').state, QueueItemState.cancelled);
    expect(item('b.png').state, QueueItemState.ready);
    expect(up.calls, ['a.png']);
  });

  test('a new run retries failed and cancelled images, not finished ones', () async {
    final first = q.start(up, model: UpscaleModel.photo, gpuId: 1);
    await tick();
    up.finish('a.png');
    await tick();
    up.fail('b.png', ImageDecodeException('b.png'));
    await tick();
    q.cancelAll();
    await first;

    up.calls.clear();
    final second = q.start(up, model: UpscaleModel.photo, gpuId: 1);
    await tick();
    expect(up.calls, ['b.png']);
    up.finish('b.png');
    await tick();
    up.finish('c.png');
    await second;
    expect(up.calls, ['b.png', 'c.png']);
    expect(q.items.every((i) => i.state == QueueItemState.done), isTrue);
  });

  test('images added during a run join it', () async {
    final run = q.start(up, model: UpscaleModel.photo, gpuId: 1);
    await tick();
    final d = File(p.join(tmp.path, 'd.png'))..writeAsBytesSync(img.encodePng(img.Image(width: 10, height: 10)));
    await q.addPaths([d.path]);
    expect(q.runTotal, 4);
    for (final n in ['a', 'b', 'c', 'd']) {
      await tick();
      up.finish('$n.png');
    }
    final summary = await run;
    expect(summary.done, 4);
  });

  test('the image being processed cannot be removed; clear waits for the run', () async {
    final run = q.start(up, model: UpscaleModel.photo, gpuId: 1);
    await tick();
    q.remove(item('a.png'));
    q.clear();
    expect(q.items, hasLength(3));
    q.cancelAll();
    await run;
    q.clear();
    expect(q.isEmpty, isTrue);
  });

  test('describeFailure gives short reasons', () {
    expect(describeFailure(ImageDecodeException('x')), contains("Can't read this image"));
    expect(describeFailure(ImageDecodeException('x', 'The file is empty (0 bytes)')), 'The file is empty (0 bytes)');
    expect(
      describeFailure(EngineException('AI engine failed (exit code 3)', 'details')),
      'AI engine failed (exit code 3)',
    );
    expect(
      describeFailure(SaveException('x', "Can't save the 4K image next to the original: the disk is full")),
      contains('the disk is full'),
    );
    expect(
      describeFailure(ImageDecodeException('x', "Can't open the file: The system cannot find the file specified.")),
      "Can't open the file: The system cannot find the file specified.",
    );
    expect(
      describeFailure(SaveException(r'C:\pics\a_4K.jpg', r"Couldn't save the 4K image in C:\pics: Access is denied.")),
      r"Couldn't save the 4K image in C:\pics: Access is denied.",
    );
    expect(
      describeFailure(const FileSystemException('Cannot open file', 'x', OSError('Access is denied.', 5))),
      'File error: Access is denied. (x)',
    );
    expect(describeFailure(StateError('boom')), 'Unexpected error: Bad state: boom');
  });

  test('describeSaveError names the cause', () {
    String reason(int code) => describeSaveError(FileSystemException('x', 'y', OSError('msg', code)));
    expect(reason(5), contains('read-only or protected'));
    expect(reason(3), contains('folder no longer exists'));
    expect(reason(112), contains('disk is full'));
    expect(reason(32), contains('in use by another app'));
    expect(reason(999), endsWith(': msg'));
  });

  test('any error, even an unexpected one, fails only its image; the run goes on and it is logged', () async {
    final log = FailureLog(p.join(tmp.path, 'make4k.log'));
    final q2 = QueueController(log: log);
    await q2.addPaths(q.items.map((i) => i.path));
    final run = q2.start(up, model: UpscaleModel.photo, gpuId: 1);
    await tick();
    up.fail('a.png', StateError('engine crashed'));
    await tick();
    up.fail('b.png', EngineException('AI engine failed (exit code 0xC0000005)', 'vkQueueSubmit failed'));
    await tick();
    up.finish('c.png');
    final summary = await run;
    expect((summary.done, summary.failed), (1, 2));
    expect(q2.items.map((i) => i.error), [
      'Unexpected error: Bad state: engine crashed',
      'AI engine failed (exit code 0xC0000005)',
      null,
    ]);
    final lines = File(log.path).readAsLinesSync();
    expect(lines, hasLength(2));
    expect(lines[1], endsWith('b.png | AI engine failed (exit code 0xC0000005) | vkQueueSubmit failed'));
  });
}
