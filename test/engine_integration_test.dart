// Runs the real engine from ./engine. Skipped when the engine isn't downloaded
// or this machine has no Vulkan GPU (for example on CI runners).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:make4k/engine/engine_service.dart';
import 'package:path/path.dart' as p;

Future<void> main() async {
  final engine = EngineService(engineDir: p.join(Directory.current.path, 'engine'));
  final status = await engine.probe();
  final skip = !engine.isInstalled
      ? 'engine not downloaded (run tools/fetch_engine.ps1)'
      : !status.ready
          ? 'no Vulkan GPU on this machine'
          : false;

  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('make4k_test_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('probe finds a GPU', () {
    expect(status.devices, isNotEmpty);
    expect(status.selected, isNotNull);
  }, skip: skip);

  // #28: the engine runs inside its own folder, so a relative path must still work.
  test('a relative engine folder works', () async {
    final relative = EngineService(engineDir: 'engine');
    expect(p.isAbsolute(relative.engineDir), isTrue);
    final out = p.join(tmp.path, 'rel.png');
    await relative.upscale(
      input: 'test/fixtures/small.png',
      output: out,
      model: UpscaleModel.photo,
      gpuId: status.selected!.id,
    );
    expect(File(out).existsSync(), isTrue);
  }, skip: skip);

  for (final model in UpscaleModel.values) {
    test('upscales 4x with the ${model.name} model and reports progress', () async {
      final out = p.join(tmp.path, 'out_${model.name}.png');
      final progress = <double>[];
      // The pipeline only ever gives the engine RGB (see decodeUpright).
      final rgbInput = p.join(tmp.path, 'small_rgb.png');
      File(rgbInput).writeAsBytesSync(img.encodePng(
        img.decodePng(File('test/fixtures/small.png').readAsBytesSync())!.convert(numChannels: 3),
      ));
      await engine.upscale(
        input: rgbInput,
        output: out,
        model: model,
        gpuId: status.selected!.id,
        onProgress: progress.add,
      );
      expect(File(out).existsSync(), isTrue);
      expect(progress.last, 1.0);
      // PNG header holds width/height at bytes 16..23: 64x48 -> 256x192.
      final b = File(out).readAsBytesSync();
      int u32(int o) => (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];
      expect([u32(16), u32(20)], [256, 192]);

      // Broken weights still give a 4x file, but not a picture of the input:
      // shrunk back down, the result must look like the original.
      final src = img.decodePng(File('test/fixtures/small.png').readAsBytesSync())!;
      final back = img.copyResize(img.decodePng(b)!, width: 64, height: 48, interpolation: img.Interpolation.average);
      var diff = 0.0;
      for (final px in src) {
        final q = back.getPixel(px.x, px.y);
        diff += (px.r - q.r).abs() + (px.g - q.g).abs() + (px.b - q.b).abs();
      }
      expect(diff / (64 * 48 * 3), lessThan(12), reason: 'mean difference in levels');
    }, skip: skip, timeout: const Timeout(Duration(minutes: 2)));
  }

  test('cancel stops the engine and leaves no output', () async {
    final out = p.join(tmp.path, 'cancelled.png');
    final token = CancelToken();
    final run = engine.upscale(
      input: 'test/fixtures/medium.png',
      output: out,
      model: UpscaleModel.photo,
      gpuId: status.selected!.id,
      cancel: token,
    );
    token.cancel();
    await expectLater(run, throwsA(isA<UpscaleCancelled>()));
    expect(File(out).existsSync(), isFalse);
  }, skip: skip, timeout: const Timeout(Duration(minutes: 2)));

  test('a broken input reports an engine error', () async {
    final bad = File(p.join(tmp.path, 'not_an_image.png'))..writeAsStringSync('nope');
    await expectLater(
      engine.upscale(
        input: bad.path,
        output: p.join(tmp.path, 'x.png'),
        model: UpscaleModel.photo,
        gpuId: status.selected!.id,
      ),
      throwsA(isA<EngineException>()),
    );
  }, skip: skip, timeout: const Timeout(Duration(minutes: 2)));
}
