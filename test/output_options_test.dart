// Output format, JPEG quality and output folder (S3.4). These runs need no
// engine or GPU: images already 4K wide skip the AI and are only resized.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:make4k/engine/engine_service.dart';
import 'package:make4k/pipeline/image_ops.dart';
import 'package:make4k/pipeline/upscale_pipeline.dart';
import 'package:make4k/pipeline/upscale_plan.dart';
import 'package:make4k/queue/queue_controller.dart';
import 'package:path/path.dart' as p;

void main() {
  final pipeline = UpscalePipeline(EngineService(engineDir: 'unused'));

  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('make4k_out_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  /// A 4000x40 noisy picture (fast to resize, no AI pass), optionally with
  /// transparent pixels.
  String makeImage(String name, {bool alpha = false}) {
    final image = img.Image(width: 4000, height: 40, numChannels: alpha ? 4 : 3);
    for (final px in image) {
      px
        ..r = (px.x * 37 + px.y * 91) % 256
        ..g = (px.x * 13) % 256
        ..b = (px.y * 53) % 256;
      if (alpha) px.a = px.x < 2000 ? 255 : 0;
    }
    final file = p.join(tmp.path, name);
    File(file).writeAsBytesSync(name.endsWith('.png') ? img.encodePng(image) : img.encodeJpg(image));
    return file;
  }

  Future<UpscaleResult> run(String file, OutputOptions output) =>
      pipeline.run(file, model: UpscaleModel.photo, gpuId: 0, output: output);

  bool isJpeg(String file) {
    final b = File(file).readAsBytesSync();
    return b[0] == 0xFF && b[1] == 0xD8;
  }

  group('saveAsJpeg with a format setting', () {
    test('Same as original keeps the old rule', () {
      expect(saveAsJpeg('a.jpg', hasAlpha: false), isTrue);
      expect(saveAsJpeg('a.png', hasAlpha: false), isFalse);
    });
    test('JPEG and PNG are forced', () {
      expect(saveAsJpeg('a.png', hasAlpha: false, format: OutputFormat.jpeg), isTrue);
      expect(saveAsJpeg('a.bmp', hasAlpha: false, format: OutputFormat.jpeg), isTrue);
      expect(saveAsJpeg('a.jpg', hasAlpha: false, format: OutputFormat.png), isFalse);
    });
    test('transparent images are PNG whatever the setting', () {
      for (final f in OutputFormat.values) {
        expect(saveAsJpeg('a.webp', hasAlpha: true, format: f), isFalse, reason: f.name);
      }
    });
  });

  group('uniqueOutputPath with an output folder', () {
    final input = p.join('C:', 'pics', 'beach.jpg');
    final out = p.join('D:', '4K out');

    test('uses the folder instead of the original one', () {
      expect(uniqueOutputPath(input, jpeg: false, folder: out), p.join(out, 'beach_4K.png'));
    });
    test('never reuses an existing name in that folder', () {
      expect(
        uniqueOutputPath(input, jpeg: true, folder: out, exists: {p.join(out, 'beach_4K.jpg')}.contains),
        p.join(out, 'beach_4K (2).jpg'),
      );
    });
  });

  test('saveFinal4K honours the JPEG quality', () {
    final src = makeImage('q.png');
    saveFinal4K(src, p.join(tmp.path, 'q95.jpg'), jpeg: true);
    saveFinal4K(src, p.join(tmp.path, 'q60.jpg'), jpeg: true, jpegQuality: 60);
    expect(File(p.join(tmp.path, 'q60.jpg')).lengthSync(), lessThan(File(p.join(tmp.path, 'q95.jpg')).lengthSync()));
  });

  test('Same as original (default): PNG stays PNG, JPEG stays JPEG', () async {
    final a = await run(makeImage('a.png'), const OutputOptions());
    final b = await run(makeImage('b.jpg'), const OutputOptions());
    expect(p.basename(a.outputPath), 'a_4K.png');
    expect(p.basename(b.outputPath), 'b_4K.jpg');
    expect(isJpeg(b.outputPath), isTrue);
  });

  test('JPEG setting turns a PNG into a JPEG at the chosen quality', () async {
    final src = makeImage('a.png');
    final q95 = await run(src, const OutputOptions(format: OutputFormat.jpeg));
    final q60 = await run(src, const OutputOptions(format: OutputFormat.jpeg, jpegQuality: 60));
    expect(p.basename(q95.outputPath), 'a_4K.jpg');
    expect(p.basename(q60.outputPath), 'a_4K (2).jpg');
    expect(isJpeg(q95.outputPath), isTrue);
    expect(File(q60.outputPath).lengthSync(), lessThan(File(q95.outputPath).lengthSync()));
  });

  test('PNG setting turns a JPEG into a PNG', () async {
    final r = await run(makeImage('b.jpg'), const OutputOptions(format: OutputFormat.png));
    expect(p.basename(r.outputPath), 'b_4K.png');
    expect(img.decodePng(File(r.outputPath).readAsBytesSync())!.width, 3840);
  });

  test('a transparent image is saved as PNG with alpha even with the JPEG setting', () async {
    final r = await run(makeImage('clear.png', alpha: true), const OutputOptions(format: OutputFormat.jpeg));
    expect(p.basename(r.outputPath), 'clear_4K.png');
    final out = img.decodePng(File(r.outputPath).readAsBytesSync())!;
    expect(out.numChannels, 4);
    expect(out.getPixel(3800, 5).a, 0);
  });

  test('results go to the chosen output folder, not next to the original', () async {
    final folder = Directory(p.join(tmp.path, 'results'))..createSync();
    final src = makeImage('c.jpg');
    final r = await run(src, OutputOptions(folder: folder.path));
    expect(r.outputPath, p.join(folder.path, 'c_4K.jpg'));
    expect(File(r.outputPath).existsSync(), isTrue);
    expect(File(p.join(tmp.path, 'c_4K.jpg')).existsSync(), isFalse);
    expect(folder.listSync().map((e) => p.basename(e.path)), ['c_4K.jpg'], reason: 'no probe file left');
  });

  test('a missing output folder fails the image with a clear reason', () async {
    final gone = p.join(tmp.path, 'gone');
    final src = makeImage('d.jpg');
    await expectLater(
      run(src, OutputOptions(folder: gone)),
      throwsA(isA<OutputFolderException>().having((e) => e.message, 'message', contains('no longer exists'))),
    );
    expect(Directory(gone).existsSync(), isFalse, reason: 'never created');
    expect(File(p.join(tmp.path, 'd_4K.jpg')).existsSync(), isFalse, reason: 'never saved elsewhere');

    // In the list, the image fails with that reason.
    final q = QueueController(background: <R>(work) async => work());
    await q.addPaths([src]);
    final summary = await q.start(
      pipeline,
      model: UpscaleModel.photo,
      gpuId: 0,
      output: OutputOptions(folder: gone),
    );
    expect(summary.failed, 1);
    expect(q.items.single.error, 'The output folder no longer exists: $gone');
  });

  test('an output folder removed during the run fails the image; nothing is saved elsewhere', () async {
    final folder = Directory(p.join(tmp.path, 'results'))..createSync();
    final src = makeImage('g.jpg');
    await expectLater(
      pipeline.run(
        src,
        model: UpscaleModel.photo,
        gpuId: 0,
        output: OutputOptions(folder: folder.path),
        // The result's name is picked right after this, in the same step.
        onProgress: (stage, _) {
          if (stage == UpscaleStage.saving) folder.deleteSync(recursive: true);
        },
      ),
      throwsA(
        isA<SaveException>().having(
          (e) => e.message,
          'message',
          "Can't save the 4K image in the output folder: the folder no longer exists",
        ),
      ),
    );
    expect(folder.existsSync(), isFalse, reason: 'never created again');
    expect(File(p.join(tmp.path, 'g_4K.jpg')).existsSync(), isFalse, reason: 'never saved elsewhere');
  });

  test('a read-only output folder fails the image with a clear reason', () async {
    final folder = Directory(p.join(tmp.path, 'locked'))..createSync();
    // Windows ignores the read-only flag on folders: deny everyone (S-1-1-0)
    // creating files in it instead.
    final deny = await Process.run('icacls', [folder.path, '/deny', '*S-1-1-0:(OI)(CI)(W,AD)']);
    if (deny.exitCode != 0) {
      markTestSkipped("can't change folder permissions here");
      return;
    }
    try {
      final src = makeImage('e.jpg');
      await expectLater(
        run(src, OutputOptions(folder: folder.path)),
        throwsA(isA<OutputFolderException>().having((e) => e.message, 'message', contains('no permission'))),
      );
      expect(File(p.join(tmp.path, 'e_4K.jpg')).existsSync(), isFalse, reason: 'never saved elsewhere');
    } finally {
      Process.runSync('icacls', [folder.path, '/remove:d', '*S-1-1-0']);
    }
  });
}
