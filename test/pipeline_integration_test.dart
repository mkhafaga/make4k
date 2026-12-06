// End-to-end runs of the 4K pipeline on the real engine. Skipped without the
// engine or a Vulkan GPU (for example on CI runners).
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:make4k/engine/engine_service.dart';
import 'package:make4k/pipeline/upscale_pipeline.dart';
import 'package:make4k/queue/queue_controller.dart';
import 'package:path/path.dart' as p;

Future<void> main() async {
  final engine = EngineService(engineDir: p.join(Directory.current.path, 'engine'));
  final status = await engine.probe();
  final skip = !engine.isInstalled
      ? 'engine not downloaded (run tools/fetch_engine.ps1)'
      : !status.ready
          ? 'no Vulkan GPU on this machine'
          : false;
  final pipeline = UpscalePipeline(engine);

  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('make4k_pipe_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  /// Writes a test picture with a gradient and shapes.
  String makeImage(String name, int w, int h) {
    final image = img.Image(width: w, height: h);
    for (final px in image) {
      px
        ..r = 255 * px.x ~/ w
        ..g = 255 * px.y ~/ h
        ..b = 128;
    }
    img.fillCircle(image, x: w ~/ 2, y: h ~/ 2, radius: h ~/ 4, color: img.ColorRgb8(255, 255, 255));
    final file = p.join(tmp.path, name);
    File(file).writeAsBytesSync(name.endsWith('.png') ? img.encodePng(image) : img.encodeJpg(image));
    return file;
  }

  ({int w, int h}) sizeOf(String file) {
    final i = img.decodeImage(File(file).readAsBytesSync())!;
    return (w: i.width, h: i.height);
  }

  Future<UpscaleResult> run(String file, {List<double>? progress, CancelToken? cancel}) =>
      pipeline.run(
        file,
        model: UpscaleModel.photo,
        gpuId: status.selected!.id,
        onProgress: (stage, v) => progress?.add(v),
        cancel: cancel,
      );

  const t = Timeout(Duration(minutes: 3));

  test('tiny PNG: two AI passes, PNG out', () async {
    final progress = <double>[];
    final r = await run(makeImage('tiny.png', 64, 48), progress: progress);
    expect(r.aiPasses, 2);
    expect(p.basename(r.outputPath), 'tiny_4K.png');
    expect(sizeOf(r.outputPath), (w: 3840, h: 2880));
    expect(progress.first, 0);
    expect(progress.last, 1);
    for (var i = 1; i < progress.length; i++) {
      expect(progress[i], greaterThanOrEqualTo(progress[i - 1]), reason: 'progress never goes back');
    }
  }, skip: skip, timeout: t);

  test('720p JPEG: one AI pass, JPEG out at exactly 3840x2160', () async {
    final r = await run(makeImage('hd.jpg', 1280, 720));
    expect(r.aiPasses, 1);
    expect(p.basename(r.outputPath), 'hd_4K.jpg');
    expect(sizeOf(r.outputPath), (w: 3840, h: 2160));
  }, skip: skip, timeout: t);

  test('portrait 1440p: scaled to 1920 first, one pass, 2160x3840', () async {
    final r = await run(makeImage('tall.jpg', 1440, 2560));
    expect(r.aiPasses, 1);
    expect(sizeOf(r.outputPath), (w: 2160, h: 3840));
  }, skip: skip, timeout: t);

  test('already larger than 4K: resized only', () async {
    final r = await run(makeImage('huge.jpg', 5000, 2500));
    expect(r.aiPasses, 0);
    expect(sizeOf(r.outputPath), (w: 3840, h: 1920));
  }, skip: skip, timeout: t);

  test('never overwrites an earlier result', () async {
    final src = makeImage('again.jpg', 1000, 750);
    final first = await run(src);
    final second = await run(src);
    expect(p.basename(first.outputPath), 'again_4K.jpg');
    expect(p.basename(second.outputPath), 'again_4K (2).jpg');
  }, skip: skip, timeout: t);

  test('a queue run makes every image 4K with the real engine', () async {
    final q = QueueController();
    await q.addPaths([makeImage('q1.png', 64, 48), makeImage('q2.jpg', 1280, 720)]);
    final summary = await q.start(pipeline, model: UpscaleModel.photo, gpuId: status.selected!.id);
    expect((summary.done, summary.failed, summary.cancelled), (2, 0, 0));
    expect(q.items.map((i) => i.state), everyElement(QueueItemState.done));
    expect(q.items.map((i) => p.basename(i.result!.outputPath)), ['q1_4K.png', 'q2_4K.jpg']);
    expect(sizeOf(q.items.last.result!.outputPath), (w: 3840, h: 2160));
  }, skip: skip, timeout: t);

  // Needs no engine or GPU: images above 4K skip the AI. The callbacks hold a
  // ReceivePort, which can't be sent to an isolate, like the app's widget tree.
  test('isolate work never captures the progress callback or listeners', () async {
    final unsendable = ReceivePort();
    addTearDown(unsendable.close);
    final stages = <UpscaleStage>[];
    final r = await pipeline.run(
      makeImage('big.jpg', 5000, 2500),
      model: UpscaleModel.photo,
      gpuId: 0,
      onProgress: (stage, v) {
        unsendable.hashCode;
        stages.add(stage);
      },
    );
    expect(r.aiPasses, 0);
    expect(stages.last, UpscaleStage.done);

    final q = QueueController()..addListener(() => unsendable.hashCode);
    makeImage('folder_a.png', 64, 48);
    final added = await q.addPaths([tmp.path]);
    expect(added.added, greaterThanOrEqualTo(2));
    expect(q.items.map((i) => i.state), everyElement(QueueItemState.ready));
  }, timeout: t);

  for (final model in UpscaleModel.values) {
    test('transparent PNG keeps its alpha and colours with the ${model.name} model', () async {
      final src = p.join(tmp.path, 'clear_${model.name}.png');
      final image = img.Image(width: 64, height: 48, numChannels: 4);
      for (final px in image) {
        px
          ..r = 200
          ..g = 120
          ..b = 40
          ..a = px.x < 32 ? 255 : 0;
      }
      File(src).writeAsBytesSync(img.encodePng(image));
      final r = await pipeline.run(src, model: model, gpuId: status.selected!.id);
      final out = img.decodePng(File(r.outputPath).readAsBytesSync())!;
      expect((out.width, out.height, out.numChannels), (3840, 2880, 4));
      final opaque = out.getPixel(800, 1440), clear = out.getPixel(3000, 1440);
      expect(opaque.a, 255);
      expect(clear.a, 0);
      expect((opaque.r - 200).abs() + (opaque.g - 120).abs() + (opaque.b - 40).abs(), lessThan(30));
    }, skip: skip, timeout: t);
  }

  test('Restore faces restores the face in a small portrait', () async {
    // Public-domain NASA portrait; the face engine lives in the built app.
    final built = EngineService(engineDir: p.join('build', 'windows', 'x64', 'runner', 'Release', 'engine'));
    if (!built.facesInstalled) {
      markTestSkipped('app not built');
      return;
    }
    final src = p.join(tmp.path, 'portrait.jpg');
    File('test/fixtures/portrait_small.jpg').copySync(src);
    final r = await UpscalePipeline(built).run(src, model: UpscaleModel.photo, gpuId: status.selected!.id, restoreFaces: true);
    expect(r.faceError, isNull);
    expect(r.facesRestored, 1);
    expect(sizeOf(r.outputPath), (w: 3072, h: 3840));
  }, skip: skip, timeout: t);

  test('cancel leaves no output', () async {
    final src = makeImage('stop.jpg', 1280, 720);
    final token = CancelToken();
    final future = run(src, cancel: token);
    token.cancel();
    await expectLater(future, throwsA(isA<UpscaleCancelled>()));
    expect(tmp.listSync().map((e) => p.basename(e.path)), isNot(contains(startsWith('stop_4K'))));
  }, skip: skip, timeout: t);

  test('tiny 1x1 and 2x3 images keep their colour (bug #30)', () async {
    for (final (w, h) in [(1, 1), (2, 3)]) {
      final src = p.join(tmp.path, 'tiny_${w}x$h.png');
      File(src).writeAsBytesSync(img.encodePng(img.Image(width: w, height: h)..clear(img.ColorRgb8(200, 50, 50))));
      final r = await run(src);
      final size = sizeOf(r.outputPath);
      expect(size, w == 1 ? (w: 3840, h: 3840) : (w: 2560, h: 3840));
      final px = img.decodeImage(File(r.outputPath).readAsBytesSync())!.getPixel(size.w ~/ 2, size.h ~/ 2);
      final (red, green, blue) = (px.r.toInt(), px.g.toInt(), px.b.toInt());
      expect((red - 200).abs() + (green - 50).abs() + (blue - 50).abs(), lessThan(30), reason: '${w}x$h: $px');
    }
  }, skip: skip, timeout: t);

  test('strips too thin for the engine get a plain resize (bug #40)', () async {
    final src = p.join(tmp.path, 'strip.png');
    File(src).writeAsBytesSync(img.encodePng(img.Image(width: 3000, height: 1)..clear(img.ColorRgb8(200, 50, 50))));
    final r = await run(src);
    expect(r.aiPasses, 0);
    expect(sizeOf(r.outputPath), (w: 3840, h: 1));
    expect(img.decodeImage(File(r.outputPath).readAsBytesSync())!.getPixel(1920, 0), img.ColorRgb8(200, 50, 50));
  }, skip: skip, timeout: t);

  // Needs no GPU: the image is above 4K, so it would skip the AI.
  test('a file deleted before its turn is reported as missing, not as a save error (bug #31)', () async {
    final src = makeImage('vanish.jpg', 4000, 3000);
    final q = QueueController();
    await q.addPaths([src]);
    File(src).deleteSync();
    await q.start(pipeline, model: UpscaleModel.photo, gpuId: 0);
    expect(q.items.single.state, QueueItemState.failed);
    expect(q.items.single.error, startsWith("Can't open the file"));
  }, timeout: t);
}
