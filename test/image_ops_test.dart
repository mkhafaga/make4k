import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:make4k/pipeline/image_ops.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('make4k_ops_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  String path(String name) => p.join(tmp.path, name);

  test('decodeUpright applies EXIF rotation', () {
    // A 40x20 camera image tagged "rotate 90° clockwise" is upright 20x40.
    final photo = img.Image(width: 40, height: 20)..exif.imageIfd.orientation = 6;
    File(path('rotated.jpg')).writeAsBytesSync(img.encodeJpg(photo));

    final dims = decodeUpright(path('rotated.jpg'), path('upright.png'));

    expect((dims.width, dims.height), (20, 40));
    final written = img.decodePng(File(path('upright.png')).readAsBytesSync())!;
    expect((written.width, written.height), (20, 40));
  });

  test('decodeUpright rejects files that are not images', () {
    File(path('fake.jpg')).writeAsStringSync('not an image');
    expect(() => decodeUpright(path('fake.jpg'), path('x.png')), throwsA(isA<ImageDecodeException>()));
  });

  test('decodeUpright reports a missing original as an image error, not a save error (bug #31)', () {
    expect(
      () => decodeUpright(path('gone.jpg'), path('x.png')),
      throwsA(isA<ImageDecodeException>().having((e) => e.message, 'message', startsWith("Can't open the file: "))),
    );
  });

  test('saveFinal4K reports a save error with its cause, and leaves no .part file', () {
    File(path('in.png')).writeAsBytesSync(img.encodePng(img.Image(width: 40, height: 30)));
    final folder = path('missing_folder');
    expect(
      () => saveFinal4K(path('in.png'), p.join(folder, 'out_4K.jpg'), jpeg: true),
      throwsA(
        isA<SaveException>()
            .having(
              (e) => e.message,
              'message',
              "Can't save the 4K image next to the original: the folder no longer exists",
            )
            .having((e) => e.path, 'path', p.join(folder, 'out_4K.jpg')),
      ),
    );
    expect(Directory(folder).existsSync(), isFalse, reason: 'nothing was created');
  });

  // Bug #90: the temporary file has an unguessable name and is created new,
  // so a file already at the old fixed name "<result>.part" is never written
  // to or deleted.
  test('saveFinal4K never touches a file at <result>.part', () {
    File(path('in.png')).writeAsBytesSync(img.encodePng(img.Image(width: 40, height: 30)));
    final victim = File(path('out_4K.jpg.part'))..writeAsStringSync('keep me');
    saveFinal4K(path('in.png'), path('out_4K.jpg'), jpeg: true);
    expect(victim.readAsStringSync(), 'keep me');
    expect(File(path('out_4K.jpg')).lengthSync(), greaterThan(0));
    final parts = Directory(tmp.path).listSync().where((f) => f.path.endsWith('.part') && f.path != victim.path);
    expect(parts, isEmpty, reason: 'no temporary file left');
  });

  test('saveFinal4K saves a result whose name is at the 255-character limit', () {
    File(path('in.png')).writeAsBytesSync(img.encodePng(img.Image(width: 40, height: 30)));
    final dst = path('${'n' * 248}_4K.png'); // 255 characters
    saveFinal4K(path('in.png'), dst, jpeg: false);
    expect(File(dst).lengthSync(), greaterThan(0));
  });

  test('unpredictablePath gives a different name every time', () {
    final names = {for (var i = 0; i < 50; i++) unpredictablePath(r'C:\x\a_4K.png', '.part')};
    expect(names, hasLength(50));
    expect(names.first, matches(RegExp(r'^C:\\x\\a_4K\.png\.[0-9a-f]{16}\.part$')));
  });

  test('decodeUpright reports transparency', () {
    final png = img.Image(width: 8, height: 8, numChannels: 4);
    File(path('alpha.png')).writeAsBytesSync(img.encodePng(png));
    expect(decodeUpright(path('alpha.png'), path('out.png')).hasAlpha, isTrue);
  });

  test('transparency is split off for the engine and put back at 4K', () {
    final png = img.Image(width: 40, height: 30, numChannels: 4);
    for (final px in png) {
      px
        ..r = 10
        ..g = 20
        ..b = 30
        ..a = px.x < 20 ? 255 : 0;
    }
    File(path('clear.png')).writeAsBytesSync(img.encodePng(png));

    final dims = decodeUpright(path('clear.png'), path('rgb.png'), alphaPng: path('a.png'));
    expect(dims.hasAlpha, isTrue);
    final rgb = img.decodePng(File(path('rgb.png')).readAsBytesSync())!;
    expect(rgb.numChannels, 3, reason: 'the engine gets colours only');
    expect(rgb.getPixel(30, 10).b, 30, reason: 'colours under transparent pixels are kept');
    expect(img.decodePng(File(path('a.png')).readAsBytesSync())!.numChannels, 1);

    saveFinal4K(path('rgb.png'), path('final.png'), jpeg: false, alphaPng: path('a.png'));
    final out = img.decodePng(File(path('final.png')).readAsBytesSync())!;
    expect((out.width, out.height, out.numChannels), (3840, 2880, 4));
    expect(out.getPixel(500, 1000).a, 255);
    expect(out.getPixel(3500, 1000).a, 0);
    expect(out.getPixel(500, 1000).g, 20);
  });

  test('images without transparency get no alpha file', () {
    File(path('solid.png')).writeAsBytesSync(img.encodePng(img.Image(width: 8, height: 8)));
    final dims = decodeUpright(path('solid.png'), path('rgb.png'), alphaPng: path('a.png'));
    expect(dims.hasAlpha, isFalse);
    expect(File(path('a.png')).existsSync(), isFalse);
  });

  test('resizeTo scales down', () {
    File(path('big.png')).writeAsBytesSync(img.encodePng(img.Image(width: 3000, height: 1500)));
    final dims = resizeTo(path('big.png'), path('small.png'), 1920, 960);
    expect((dims.width, dims.height), (1920, 960));
  });

  test('resizeTo enlarges tiny images with exact colours', () {
    final tiny = img.Image(width: 2, height: 1)
      ..setPixelRgb(0, 0, 255, 0, 0)
      ..setPixelRgb(1, 0, 0, 0, 255);
    File(path('tiny.png')).writeAsBytesSync(img.encodePng(tiny));
    resizeTo(path('tiny.png'), path('big.png'), 32, 16);
    final out = img.decodePng(File(path('big.png')).readAsBytesSync())!;
    expect((out.width, out.height), (32, 16));
    expect(out.getPixel(15, 15), img.ColorRgb8(255, 0, 0));
    expect(out.getPixel(16, 0), img.ColorRgb8(0, 0, 255));
  });

  test('saveFinal4K writes a 3840 px JPEG and leaves no .part file', () {
    File(path('in.png')).writeAsBytesSync(img.encodePng(img.Image(width: 400, height: 300)));
    final dims = saveFinal4K(path('in.png'), path('out_4K.jpg'), jpeg: true);

    expect((dims.width, dims.height), (3840, 2880));
    final bytes = File(path('out_4K.jpg')).readAsBytesSync();
    expect(bytes.sublist(0, 2), [0xFF, 0xD8]); // JPEG signature
    expect(File(path('out_4K.jpg.part')).existsSync(), isFalse);
  });

  test('saveFinal4K writes PNG for portrait images', () {
    File(path('in.png')).writeAsBytesSync(img.encodePng(img.Image(width: 300, height: 600)));
    final dims = saveFinal4K(path('in.png'), path('out_4K.png'), jpeg: false);
    expect((dims.width, dims.height), (1920, 3840));
    expect(img.decodePng(File(path('out_4K.png')).readAsBytesSync())!.height, 3840);
  });

  group('decodeUprightRgba (compare view)', () {
    test('a rotated photo larger than 4K comes out upright, no larger than asked, with its full size', () {
      // 7680 px long: decoded at half scale, as in decodeUpright.
      final photo = img.Image(width: 7680, height: 200)..exif.imageIfd.orientation = 6;
      File(path('big.jpg')).writeAsBytesSync(img.encodeJpg(photo, quality: 50));

      final px = decodeUprightRgba(path('big.jpg'), maxWidth: 120, maxHeight: 3840);
      expect((px.sourceWidth, px.sourceHeight), (200, 7680));
      expect((px.width, px.height), (100, 3840));
      expect(px.rgba.length, 100 * 3840 * 4);
    });

    test('a photo over the pixel limit is refused before its pixels are decoded', () {
      // A real JPEG whose frame header claims 20000 x 20000 pixels.
      final bytes = img.encodeJpg(img.Image(width: 16, height: 16)..exif.imageIfd.orientation = 6);
      var sof = 2;
      while (!(bytes[sof] == 0xFF && bytes[sof + 1] == 0xC0)) {
        sof++;
      }
      bytes[sof + 5] = 20000 >> 8;
      bytes[sof + 6] = 20000 & 0xFF;
      bytes[sof + 7] = 20000 >> 8;
      bytes[sof + 8] = 20000 & 0xFF;
      File(path('huge.jpg')).writeAsBytesSync(bytes);

      expect(
        () => decodeUprightRgba(path('huge.jpg'), maxWidth: 3840, maxHeight: 3840),
        throwsA(isA<ImageDecodeException>().having((e) => e.message, 'message', startsWith('Too large'))),
      );
    });
  });
}
