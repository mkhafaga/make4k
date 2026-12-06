// Odd and broken inputs (S2.4): every one gets a clear reason or a correct
// result, never a crash. All images are generated here or are tiny
// self-made fixtures (test/fixtures/cmyk.jpg, animated.webp).
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:make4k/pipeline/image_ops.dart';
import 'package:make4k/pipeline/upscale_pipeline.dart';
import 'package:make4k/queue/failure_log.dart';
import 'package:make4k/queue/image_header.dart';
import 'package:path/path.dart' as p;

/// The start of an iPhone HEIC file: an ISO "ftyp" box with brand heic.
Uint8List heicBytes([String brand = 'heic']) => Uint8List.fromList([
  0,
  0,
  0,
  24,
  ...'ftyp'.codeUnits,
  ...brand.codeUnits,
  0,
  0,
  0,
  0,
  ...'mif1'.codeUnits,
  ...'heic'.codeUnits,
  ...List.filled(100, 0),
]);

/// A PNG whose header claims [w] x [h] (the pixel data is that of a 1x1 image),
/// RGBA with 16 bits per channel when [deep].
Uint8List pngClaiming(int w, int h, {bool deep = false}) {
  final png = img.encodePng(
    deep
        ? img.Image(width: 1, height: 1, format: img.Format.uint16, numChannels: 4)
        : img.Image(width: 1, height: 1, numChannels: 4),
  );
  final b = ByteData.sublistView(png);
  b.setUint32(16, w);
  b.setUint32(20, h);
  // A valid IHDR checksum, so the decoder reads the header it claims.
  b.setUint32(29, _crc32(png.sublist(12, 29)));
  return png;
}

int _crc32(List<int> bytes) {
  var crc = 0xFFFFFFFF;
  for (final byte in bytes) {
    crc ^= byte;
    for (var k = 0; k < 8; k++) {
      crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1;
    }
  }
  return crc ^ 0xFFFFFFFF;
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('make4k_robust_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  String path(String name) => p.join(tmp.path, name);
  String write(String name, List<int> bytes) {
    File(path(name)).writeAsBytesSync(bytes);
    return path(name);
  }

  img.Image readPng(String name) => img.decodePng(File(path(name)).readAsBytesSync())!;

  Matcher decodeError(Object message) =>
      throwsA(isA<ImageDecodeException>().having((e) => e.message, 'message', message));

  img.Image gradient(int w, int h) {
    final image = img.Image(width: w, height: h);
    for (final px in image) {
      px
        ..r = 255 * px.x ~/ w
        ..g = 255 * px.y ~/ h
        ..b = 100;
    }
    return image;
  }

  group('unreadable files get a clear reason', () {
    test('zero-byte file', () {
      write('empty.jpg', []);
      expect(() => decodeUpright(path('empty.jpg'), path('o.png')), decodeError('The file is empty (0 bytes)'));
      expect(() => readImageSize(path('empty.jpg')), decodeError('The file is empty (0 bytes)'));
    });

    test('truncated JPEG: decodes as grey without complaint, so it is caught separately', () {
      final jpg = img.encodeJpg(gradient(200, 150));
      write('cut.jpg', jpg.sublist(0, jpg.length ~/ 2));
      expect(() => decodeUpright(path('cut.jpg'), path('o.png')), decodeError(contains('incomplete (cut off')));
    });

    test('truncated PNG', () {
      final png = img.encodePng(gradient(200, 150));
      write('cut.png', png.sublist(0, png.length ~/ 2));
      expect(() => decodeUpright(path('cut.png'), path('o.png')), decodeError(damagedMessage));
    });

    test('a text file renamed to .jpg', () {
      write('notes.jpg', 'hello world, this is not a picture at all'.codeUnits);
      final reason = contains('Not an image Make4K can read');
      expect(() => decodeUpright(path('notes.jpg'), path('o.png')), decodeError(reason));
      expect(() => readImageSize(path('notes.jpg')), decodeError(reason));
    });

    test('HEIC and AVIF are reported as not supported, also when renamed to .jpg', () {
      write('IMG_0001.heic', heicBytes());
      write('IMG_0002.jpg', heicBytes('mif1'));
      write('pic.avif', heicBytes('avif'));
      expect(() => readImageSize(path('IMG_0001.heic')), decodeError(contains("HEIC photos aren't supported")));
      expect(() => decodeUpright(path('IMG_0002.jpg'), path('o.png')), decodeError(contains('HEIC')));
      expect(() => readImageSize(path('pic.avif')), decodeError(contains("AVIF images aren't supported")));
    });

    test('a missing file', () {
      expect(() => decodeUpright(path('gone.jpg'), path('o.png')), decodeError(startsWith("Can't open the file")));
      expect(() => readImageSize(path('gone.jpg')), decodeError(startsWith("Can't open the file")));
    });

    test('an image over the pixel limit is refused before decoding', () {
      write('huge.png', pngClaiming(20000, 20000));
      expect(() => readImageSize(path('huge.png')), decodeError(startsWith('Too large')));
      expect(() => decodeUpright(path('huge.png'), path('o.png')), decodeError(startsWith('Too large')));
    });

    // Bug #68: under the pixel limit, but 16 bits per channel would need 2 GB.
    test('a 16-bit image that would need too much memory is refused before decoding', () {
      write('deep.png', pngClaiming(16000, 16000, deep: true));
      expect(
        () => decodeUpright(path('deep.png'), path('o.png')),
        decodeError(allOf(startsWith('Too large'), contains('memory'))),
      );
    });

    test('decoded size counts channels and bytes per sample', () {
      img.DecodeInfo info(Uint8List png) => img.PngDecoder().startDecode(png)!;
      expect(decodedBytes(info(pngClaiming(16000, 16000))), 16000 * 16000 * 4);
      expect(decodedBytes(info(pngClaiming(16000, 16000, deep: true))), 16000 * 16000 * 8);
      expect(decodedBytes(info(pngClaiming(16384, 16384))), lessThanOrEqualTo(maxDecodedBytes));
      expect(decodedBytes(info(pngClaiming(16000, 16000, deep: true))), greaterThan(maxDecodedBytes));
    });
  });

  group('jpegIsTruncated', () {
    final jpg = img.encodeJpg(gradient(64, 48));
    test('complete file', () => expect(jpegIsTruncated(jpg), isFalse));
    test('cut anywhere', () {
      for (final n in [4, 100, jpg.length ~/ 2, jpg.length - 2]) {
        expect(jpegIsTruncated(jpg.sublist(0, n)), isTrue, reason: 'cut at $n');
      }
    });
    test('data appended after the end marker (motion photos) is fine', () {
      final withVideo = Uint8List.fromList([...jpg, 0xFF, 0xDA, 0, 8, 1, 2, 3, 0xFF, 0xD8, 9, 9, 9]);
      expect(jpegIsTruncated(withVideo), isFalse);
    });
  });

  group('odd but valid images decode correctly', () {
    test('PNG renamed to .jpg', () {
      write('really_png.jpg', img.encodePng(gradient(40, 30)));
      final info = decodeUpright(path('really_png.jpg'), path('o.png'));
      expect((info.width, info.height), (40, 30));
    });

    test('CMYK JPEG keeps its colours', () {
      final info = decodeUpright('test/fixtures/cmyk.jpg', path('o.png'));
      expect((info.width, info.height, info.hasAlpha), (48, 32, false));
      final out = readPng('o.png');
      final left = out.getPixel(5, 16), right = out.getPixel(40, 16);
      expect((left.r > 200, left.g < 50, left.b < 50), (true, true, true), reason: 'left half is red: $left');
      expect((right.r < 50, right.g < 50, right.b > 200), (true, true, true), reason: 'right half is blue: $right');
    });

    test('16-bit PNG becomes 8-bit RGB', () {
      final deep = img.Image(width: 8, height: 8, format: img.Format.uint16);
      for (final px in deep) {
        px
          ..r = 65535
          ..g = 32896
          ..b = 0;
      }
      write('deep.png', img.encodePng(deep));
      decodeUpright(path('deep.png'), path('o.png'));
      final out = readPng('o.png');
      expect((out.format, out.numChannels), (img.Format.uint8, 3));
      expect(out.getPixel(3, 3), img.ColorRgb8(255, 128, 0));
    });

    test('16-bit PNG with transparency keeps it', () {
      final deep = img.Image(width: 8, height: 8, format: img.Format.uint16, numChannels: 4);
      for (final px in deep) {
        px
          ..r = 65535
          ..a = px.x < 4 ? 65535 : 0;
      }
      write('deep_a.png', img.encodePng(deep));
      final info = decodeUpright(path('deep_a.png'), path('o.png'), alphaPng: path('a.png'));
      expect(info.hasAlpha, isTrue);
      final a = readPng('a.png');
      expect((a.getPixel(1, 1).r, a.getPixel(6, 1).r), (255, 0));
    });

    test('greyscale PNG becomes RGB', () {
      final grey = img.Image(width: 8, height: 8, numChannels: 1);
      for (final px in grey) {
        px.r = 77;
      }
      write('grey.png', img.encodePng(grey));
      decodeUpright(path('grey.png'), path('o.png'));
      final out = readPng('o.png');
      expect(out.numChannels, 3);
      expect(out.getPixel(2, 2), img.ColorRgb8(77, 77, 77));
    });

    test('greyscale PNG with alpha keeps its transparency', () {
      final grey = img.Image(width: 8, height: 8, numChannels: 2);
      for (final px in grey) {
        px
          ..r = 77
          ..a = px.y < 4 ? 255 : 0;
      }
      write('grey_a.png', img.encodePng(grey));
      final info = decodeUpright(path('grey_a.png'), path('o.png'), alphaPng: path('a.png'));
      expect(info.hasAlpha, isTrue);
      expect(readPng('o.png').getPixel(2, 2), img.ColorRgb8(77, 77, 77));
      expect((readPng('a.png').getPixel(2, 1).r, readPng('a.png').getPixel(2, 6).r), (255, 0));
    });

    test('palette PNG (also with a transparent colour) and 1-bit PNG', () {
      final pal = img.Image(width: 8, height: 8, withPalette: true, numChannels: 4);
      pal.palette!
        ..setRgba(0, 0, 200, 0, 255)
        ..setRgba(1, 0, 0, 0, 0);
      for (final px in pal) {
        px.index = px.x < 4 ? 0 : 1;
      }
      write('pal.png', img.encodePng(pal));
      final info = decodeUpright(path('pal.png'), path('o.png'), alphaPng: path('a.png'));
      expect(info.hasAlpha, isTrue);
      expect(readPng('o.png').getPixel(1, 1), img.ColorRgb8(0, 200, 0));
      expect(readPng('a.png').getPixel(6, 1).r, 0);

      final bits = img.Image(width: 8, height: 8, format: img.Format.uint1, numChannels: 1);
      for (final px in bits) {
        px.r = 1;
      }
      write('bits.png', img.encodePng(bits));
      decodeUpright(path('bits.png'), path('o.png'));
      expect(readPng('o.png').getPixel(1, 1), img.ColorRgb8(255, 255, 255));
    });

    test('32-bit BMP whose fourth byte is always 0 is opaque, not invisible', () {
      final bmp = img.Image(width: 8, height: 8, numChannels: 4)..clear(img.ColorRgba8(10, 20, 30, 0));
      write('zero_alpha.bmp', img.encodeBmp(bmp));
      final info = decodeUpright(path('zero_alpha.bmp'), path('o.png'), alphaPng: path('a.png'));
      expect(info.hasAlpha, isFalse);
      expect(readPng('o.png').getPixel(1, 1), img.ColorRgb8(10, 20, 30));
    });

    test('animated GIF: first frame, and the note says so', () {
      final first = img.Image(width: 10, height: 10)..clear(img.ColorRgb8(255, 0, 0));
      first.addFrame(img.Image(width: 10, height: 10)..clear(img.ColorRgb8(0, 0, 255)));
      first.addFrame(img.Image(width: 10, height: 10)..clear(img.ColorRgb8(0, 255, 0)));
      write('anim.gif', img.encodeGif(first));
      final info = decodeUpright(path('anim.gif'), path('o.png'));
      expect(info.note, 'first frame only (animated image, 3 frames)');
      final px = readPng('o.png').getPixel(5, 5);
      expect((px.r > 200, px.b < 50), (true, true), reason: '$px');
    });

    test('animated WebP: first frame, and the note says so', () {
      final info = decodeUpright('test/fixtures/animated.webp', path('o.png'));
      expect((info.width, info.height), (32, 24));
      expect(info.note, 'first frame only (animated image, 3 frames)');
      expect(readPng('o.png').getPixel(5, 5), img.ColorRgb8(255, 0, 0));
    });

    test('still images have no note', () {
      write('still.png', img.encodePng(gradient(8, 8)));
      expect(decodeUpright(path('still.png'), path('o.png')).note, isNull);
    });

    test('tiny 1x1 and 2x3 images', () {
      write('dot.png', img.encodePng(img.Image(width: 1, height: 1)..clear(img.ColorRgb8(9, 8, 7))));
      expect(decodeUpright(path('dot.png'), path('o.png')).width, 1);
      expect(readPng('o.png').getPixel(0, 0), img.ColorRgb8(9, 8, 7));
      write('two.jpg', img.encodeJpg(img.Image(width: 2, height: 3)));
      final info = decodeUpright(path('two.jpg'), path('o.png'));
      expect((info.width, info.height), (2, 3));
    });
  });

  group('very large images', () {
    // One 108-megapixel photo is shared by these tests (encoding takes a while).
    late Uint8List bigJpg;
    setUpAll(() => bigJpg = img.encodeJpg(gradient(12000, 9000), quality: 80));

    test('12000x9000 JPEG is decoded at reduced scale and written at 4K', () {
      write('big.jpg', bigJpg);
      final before = ProcessInfo.currentRss;
      final info = decodeUpright(path('big.jpg'), path('o.png'));
      expect((info.width, info.height), (12000, 9000), reason: 'the original size is reported');
      final out = readPng('o.png');
      expect((out.width, out.height), (3840, 2880), reason: 'the work file is already 4K');
      // Decoding at full size alone would take 324 MB for the pixels.
      expect(ProcessInfo.maxRss - before, lessThan(600 * 1000 * 1000));
      final px = out.getPixel(1920, 1440);
      expect((px.r - 127).abs() < 6 && (px.g - 127).abs() < 6, isTrue, reason: '$px');
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('EXIF-rotated large JPEG reports its upright size', () {
      final rotated = img.decodeJpg(bigJpg)!..exif.imageIfd.orientation = 6;
      write('big_rot.jpg', img.encodeJpg(rotated, quality: 80));
      final info = decodeUpright(path('big_rot.jpg'), path('o.png'));
      expect((info.width, info.height), (9000, 12000));
      final out = readPng('o.png');
      expect((out.width, out.height), (2880, 3840));
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('large PNG is scaled to 4K in the work file too', () {
      write('wide.png', img.encodePng(gradient(8000, 2000), level: 1));
      final info = decodeUpright(path('wide.png'), path('o.png'));
      expect((info.width, info.height), (8000, 2000));
      expect((readPng('o.png').width, readPng('o.png').height), (3840, 960));
    }, timeout: const Timeout(Duration(minutes: 2)));
  });

  group('saving', () {
    String src() => write('in.png', img.encodePng(gradient(400, 300)));

    test('into a folder that no longer exists', () {
      final dst = p.join(tmp.path, 'gone', 'in_4K.png');
      expect(
        () => saveFinal4K(src(), dst, jpeg: false),
        throwsA(isA<SaveException>().having((e) => e.message, 'message', contains('the folder no longer exists'))),
      );
    });

    test('into a read-only folder: clear reason and no .part file left', () async {
      final locked = Directory(path('locked'))..createSync();
      final user = Platform.environment['USERNAME']!;
      final deny = await Process.run('icacls', [locked.path, '/deny', '$user:(OI)(CI)(W)']);
      expect(deny.exitCode, 0, reason: '${deny.stdout}');
      addTearDown(() => Process.runSync('icacls', [locked.path, '/remove:d', user]));

      final dst = p.join(locked.path, 'in_4K.jpg');
      expect(
        () => saveFinal4K(src(), dst, jpeg: true),
        throwsA(isA<SaveException>().having((e) => e.message, 'message', contains('read-only or protected'))),
      );
      Process.runSync('icacls', [locked.path, '/remove:d', user]); // to list it
      expect(locked.listSync(), isEmpty, reason: 'no temporary file left');
    });
  });

  group('reserveOutputPath', () {
    test('reserves the first free name with an empty file', () {
      final input = write('photo.jpg', []);
      write('photo_4K.jpg', [1]);
      final r = reserveOutputPath(input, jpeg: true);
      expect((p.basename(r.path), r.reserved), ('photo_4K (2).jpg', true));
      expect(File(r.path).lengthSync(), 0);
      final again = reserveOutputPath(input, jpeg: true);
      expect(p.basename(again.path), 'photo_4K (3).jpg', reason: 'now taken');
      r.file!.close();
      again.file!.close();
    });

    // Bug #97: while the result name is reserved, the folder can't be swapped
    // for a junction to somewhere else (the handle doesn't share delete), and
    // saving or discarding goes through that handle only.
    for (final fail in [false, true]) {
      test('a reserved result keeps its folder in place (${fail ? 'failed save' : 'save'})', () {
        final pics = Directory(path('pics'))..createSync();
        final input = write('pics/cat.png', img.encodePng(gradient(400, 300)));
        final r = reserveOutputPath(input, jpeg: false);
        expect(r.reserved, isTrue);

        expect(() => pics.renameSync(path('moved')), throwsA(isA<FileSystemException>()));
        expect(() => File(r.path).deleteSync(), throwsA(isA<FileSystemException>()));
        expect(() => File(r.path).renameSync(path('elsewhere.png')), throwsA(isA<FileSystemException>()));

        if (fail) {
          discardReserved(r.file!);
          expect(File(r.path).existsSync(), isFalse, reason: 'the reserved file was removed');
        } else {
          saveFinal4K(input, r.path, jpeg: false, into: r.file);
          r.file!.close();
          expect(img.decodePng(File(r.path).readAsBytesSync())!.width, 3840);
        }
        pics.renameSync(path('moved')); // free again once closed
      });
    }

    test('a folder that no longer exists is not reserved', () {
      final r = reserveOutputPath(p.join(tmp.path, 'gone', 'a.png'), jpeg: false);
      expect((p.basename(r.path), r.reserved), ('a_4K.png', false));
      expect(r.error?.osError?.errorCode, anyOf(2, 3), reason: 'the reason travels with it');
    });
  });

  // Bugs #90, #97: the write test uses an unguessable name, creates it new and deletes it through its handle.
  test('checkOutputFolder never touches an existing file and leaves nothing behind', () {
    final victim = File(path('.make4k_write_test_$pid'))..writeAsStringSync('keep me');
    checkOutputFolder(tmp.path);
    expect(victim.readAsStringSync(), 'keep me');
    expect(tmp.listSync().map((f) => p.basename(f.path)), ['.make4k_write_test_$pid']);
  });

  group('FailureLog', () {
    test('appends one line per failure: time | file | reason | details', () {
      final log = FailureLog(p.join(tmp.path, 'logs', 'make4k.log'));
      expect(log.exists, isFalse);
      log.add(r'C:\pics\a.jpg', 'The file is empty (0 bytes)');
      log.add(r'C:\pics\b.png', 'AI engine failed (exit code 1)', 'line one\nline two');
      final lines = File(log.path).readAsLinesSync();
      expect(lines, hasLength(2));
      expect(lines[0], matches(RegExp(r'^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d \| C:\\pics\\a\.jpg \| The file is empty')));
      expect(lines[1], endsWith(r'C:\pics\b.png | AI engine failed (exit code 1) | line one / line two'));
    });

    test('rotates at the size limit, keeping one old file', () {
      final log = FailureLog(path('make4k.log'), maxBytes: 300);
      for (var i = 0; i < 20; i++) {
        log.add('file$i.jpg', 'reason $i', 'x' * 40);
      }
      expect(File(log.path).lengthSync(), lessThan(300 + 120));
      expect(File('${log.path}.1').existsSync(), isTrue);
      expect(File(log.path).readAsStringSync(), contains('file19.jpg'));
      expect(tmp.listSync().where((e) => p.basename(e.path).startsWith('make4k.log')), hasLength(2));
    });

    test('never throws when the log cannot be written', () {
      write('blocker', [1]);
      final log = FailureLog(p.join(tmp.path, 'blocker', 'make4k.log'));
      expect(() => log.add('a.jpg', 'reason'), returnsNormally);
    });

    test('standard location is under LOCALAPPDATA', () {
      expect(FailureLog.standard().path, endsWith(p.join('Make4K', 'logs', 'make4k.log')));
    });
  });

  test('queue accepts HEIC files (to explain them) but not other files', () {
    expect(isQueueableImage('IMG_1.HEIC'), isTrue);
    expect(isQueueableImage('a.avif'), isTrue);
    expect(isQueueableImage('notes.txt'), isFalse);
    expect(isSupportedImage('IMG_1.heic'), isFalse);
  });
}
