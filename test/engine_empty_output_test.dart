// The real engine exits with 0 when it can't write its result ("encode image
// failed"), leaving an empty file. A tiny compiled stand-in does the same, so
// this runs without a GPU.
@TestOn('windows')
@Timeout(Duration(minutes: 3)) // compiling the stand-in takes a while
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:make4k/engine/engine_service.dart';
import 'package:make4k/pipeline/upscale_pipeline.dart';
import 'package:path/path.dart' as p;

// Writes an empty file where the output should go (-o for the engine, third
// argument for the face helper), complains on stderr and exits with 0.
const _fakeSource = r'''
import 'dart:io';

void main(List<String> args) {
  final o = args.indexOf('-o');
  final output = o >= 0 ? args[o + 1] : args[2];
  File(output).writeAsBytesSync(const []);
  // Each call is recorded, for the retry test.
  File('${File(Platform.resolvedExecutable).parent.path}/calls.txt')
      .writeAsStringSync('${args.join(' ')}\n', mode: FileMode.append);
  stderr.writeln('[0 Fake GPU]  queueC=1[1]  queueG=0[1]  queueT=2[1]');
  stderr.writeln('encode image failed');
  exitCode = 0;
}
''';

void main() {
  late Directory dir;
  late EngineService engine;

  setUpAll(() async {
    dir = Directory.systemTemp.createTempSync('make4k_fake_engine_');
    final src = p.join(dir.path, 'fake.dart');
    File(src).writeAsStringSync(_fakeSource);
    final exe = p.join(dir.path, 'realesrgan-ncnn-vulkan.exe');
    final r = await Process.run('dart', ['compile', 'exe', src, '-o', exe], runInShell: true);
    expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');

    Directory(p.join(dir.path, 'models')).createSync();
    for (final m in UpscaleModel.values) {
      File(p.join(dir.path, 'models', '${m.engineName}.param')).writeAsStringSync('');
      File(p.join(dir.path, 'models', '${m.engineName}.bin')).writeAsStringSync('');
    }
    final faces = Directory(p.join(dir.path, 'faces'))..createSync();
    File(exe).copySync(p.join(faces.path, 'make4k_faces.exe'));
    for (final f in ['gfpgan_v1.4.onnx', 'yunet_2023mar.onnx', 'onnxruntime.dll', 'DirectML.dll']) {
      File(p.join(faces.path, f)).writeAsStringSync('');
    }
    engine = EngineService(engineDir: dir.path);
  });

  tearDownAll(() => dir.deleteSync(recursive: true));

  test('an empty result from the engine is a failure', () async {
    final output = p.join(dir.path, 'out.png');
    await expectLater(
      engine.upscale(input: p.join(dir.path, 'in.png'), output: output, model: UpscaleModel.photo, gpuId: 0),
      throwsA(isA<EngineException>().having((e) => e.message, 'message', contains('encode image failed'))),
    );
    expect(File(output).existsSync(), isFalse, reason: 'the empty file is removed');
  });

  test('an empty result from the face helper is a failure', () async {
    final output = p.join(dir.path, 'faces_out.png');
    await expectLater(
      engine.restoreFaces(original: 'a.png', upscaled: 'b.png', output: output, cpu: true),
      throwsA(isA<EngineException>().having((e) => e.message, 'message', contains('encode image failed'))),
    );
    expect(File(output).existsSync(), isFalse, reason: 'the empty file is removed');
  });

  test('the pipeline retries an empty result once with small tiles, then reports it', () async {
    final calls = File(p.join(dir.path, 'calls.txt'));
    if (calls.existsSync()) calls.deleteSync();
    final src = p.join(dir.path, 'small.png');
    File(src).writeAsBytesSync(img.encodePng(img.Image(width: 64, height: 48)));
    await expectLater(
      UpscalePipeline(engine).run(src, model: UpscaleModel.photo, gpuId: 0),
      throwsA(isA<EngineException>().having((e) => e.message, 'message', contains('produced no image'))),
    );
    final lines = calls.readAsLinesSync();
    expect(lines, hasLength(2));
    expect(lines.last, contains('-t $safeTileSize'));
    expect(File(p.join(dir.path, 'small_4K.png')).existsSync(), isFalse);
  });
}
