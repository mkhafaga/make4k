import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:make4k/pipeline/image_ops.dart';
import 'package:make4k/pipeline/upscale_plan.dart';
import 'package:make4k/queue/failure_log.dart';
import 'package:make4k/queue/image_header.dart';
import 'package:make4k/queue/queue_controller.dart';
import 'package:make4k/queue/queue_view.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('make4k_queue_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  String write(String rel, List<int> bytes) {
    final file = File(p.join(tmp.path, rel))..createSync(recursive: true);
    file.writeAsBytesSync(bytes);
    return file.path;
  }

  group('readImageSize', () {
    test('PNG, JPEG, BMP, GIF, TIFF', () {
      final image = img.Image(width: 120, height: 80);
      final files = {
        'a.png': img.encodePng(image),
        'a.jpg': img.encodeJpg(image),
        'a.bmp': img.encodeBmp(image),
        'a.gif': img.encodeGif(image),
        'a.tif': img.encodeTiff(image),
      };
      files.forEach((name, bytes) {
        expect(readImageSize(write(name, bytes)), (width: 120, height: 80), reason: name);
      });
    });

    test('JPEG rotated by EXIF reports the upright size', () {
      final photo = img.Image(width: 40, height: 20)..exif.imageIfd.orientation = 6;
      expect(readImageSize(write('rot.jpg', img.encodeJpg(photo))), (width: 20, height: 40));
    });

    test('large JPEG with the size beyond the first 512 KB still works', () {
      // Noise doesn't compress, so this JPEG is several MB.
      final big = img.Image(width: 1600, height: 1200);
      var seed = 7;
      for (final px in big) {
        seed = (seed * 1103515245 + 12345) & 0x7fffffff;
        px.setRgb(seed & 255, (seed >> 8) & 255, (seed >> 16) & 255);
      }
      final path = write('big.jpg', img.encodeJpg(big, quality: 100));
      expect(File(path).lengthSync(), greaterThan(512 * 1024));
      expect(readImageSize(path), (width: 1600, height: 1200));
    });

    test('a non-image with an image extension is rejected', () {
      expect(() => readImageSize(write('fake.png', 'nope'.codeUnits)), throwsA(isA<ImageDecodeException>()));
    });
  });

  test('isSupportedImage', () {
    expect(isSupportedImage(r'C:\x\Photo.JPG'), isTrue);
    expect(isSupportedImage('a.webp'), isTrue);
    expect(isSupportedImage('a.txt'), isFalse);
    expect(isSupportedImage('a.heic'), isFalse);
  });

  test('planned work follows the output shape', () async {
    final q = QueueController();
    var notified = 0;
    q.addListener(() => notified++);
    await q.addPaths([write('wide.png', img.encodePng(img.Image(width: 800, height: 600)))]);
    final wide = q.items.single;
    expect(describeItem(wide), '800 × 600 → 3840 × 2880 · 2 × 4× AI');

    final before = notified;
    q.output = const OutputOptions(shape: OutputShape.fit);
    expect(notified, before + 1);
    expect(describeItem(wide), '800 × 600 → 3840 × 2160 (fit) · 4× AI');
    q.output = const OutputOptions(shape: OutputShape.fit);
    expect(notified, before + 1, reason: 'no change, no notification');

    // Images added later follow the current shape too.
    await q.addPaths([write('tall.png', img.encodePng(img.Image(width: 600, height: 800)))]);
    final tall = q.items.last;
    expect(tall.outputDims, (width: 2160, height: 3840));
    q.output = const OutputOptions(shape: OutputShape.fill, swapPortrait: false);
    expect(tall.outputDims, (width: 3840, height: 2160));
    expect(describeItem(wide), '800 × 600 → 3840 × 2160 (fill) · 2 × 4× AI');
    expect(wide.aiPasses, 2);
  });

  group('QueueController.addPaths', () {
    final png = img.encodePng(img.Image(width: 10, height: 10));

    test('adds files and the images inside folders, sorted', () async {
      final single = write('single.png', png);
      write('album/b.png', png);
      write('album/A.png', png);
      write('album/deeper/c.png', png);
      write('album/readme.txt', 'x'.codeUnits);

      final q = QueueController();
      final r = await q.addPaths([single, p.join(tmp.path, 'album')]);

      expect(r, (added: 4, notImages: 0, duplicates: 0));
      expect(q.items.map((i) => i.name), ['single.png', 'A.png', 'b.png', 'c.png']);
      expect(q.items.every((i) => i.state == QueueItemState.ready), isTrue);
      expect(q.items.first.aiPasses, 2);
    });

    test('skips duplicates (any letter case) and non-images', () async {
      final a = write('a.png', png);
      final q = QueueController();
      await q.addPaths([a]);
      final r = await q.addPaths([a.toUpperCase(), write('n.txt', 'x'.codeUnits)]);
      expect(r, (added: 0, notImages: 1, duplicates: 1));
      expect(q.items, hasLength(1));
    });

    // S4.3: files from Explorer's right-click arrive while an earlier add is
    // still listing a folder in the background; nothing may be listed twice.
    test('an add that finishes while a folder is still being listed is not repeated', () async {
      final inFolder = write('album/a.png', png);
      final listing = Completer<void>();
      var calls = 0;
      final q = QueueController(
        background: <R>(work) async {
          // Hold back only the first job: listing the folder.
          if (calls++ == 0) await listing.future;
          return work();
        },
      );
      final slow = q.addPaths([p.join(tmp.path, 'album')]);
      final quick = await q.addPaths([inFolder]);
      expect(quick.added, 1);
      listing.complete();
      expect(await slow, (added: 0, notImages: 0, duplicates: 1));
      expect(q.items, hasLength(1));
    });

    test('damaged images are listed as unreadable', () async {
      final q = QueueController();
      await q.addPaths([write('broken.jpg', 'not really'.codeUnits)]);
      expect(q.items.single.state, QueueItemState.unreadable);
      expect(q.items.single.error, isNotNull);
    });

    test('odd files are listed with their reason, and logged', () async {
      final log = FailureLog(p.join(tmp.path, 'logs', 'make4k.log'));
      final q = QueueController(log: log);
      final heic = [0, 0, 0, 24, ...'ftypheic'.codeUnits, 0, 0, 0, 0, ...'mif1heic'.codeUnits];
      write('photos/IMG_1.HEIC', heic);
      write('photos/empty.jpg', []);
      write('photos/ok.png', png);
      final r = await q.addPaths([p.join(tmp.path, 'photos')]);
      expect(r.added, 3, reason: 'HEIC files are listed, to explain why they are skipped');
      final byName = {for (final i in q.items) i.name: i};
      expect(byName['IMG_1.HEIC']!.state, QueueItemState.unreadable);
      expect(byName['IMG_1.HEIC']!.error, contains("HEIC photos aren't supported"));
      expect(byName['empty.jpg']!.error, 'The file is empty (0 bytes)');
      expect(byName['ok.png']!.state, QueueItemState.ready);
      final lines = File(log.path).readAsLinesSync();
      expect(lines, hasLength(2));
      expect(lines.any((l) => l.contains('IMG_1.HEIC') && l.contains('HEIC photos')), isTrue);
      expect(lines.any((l) => l.contains('empty.jpg') && l.contains('The file is empty')), isTrue);
    });

    test('remove and clear notify listeners', () async {
      final q = QueueController();
      await q.addPaths([write('a.png', png), write('b.png', png)]);
      var notified = 0;
      q.addListener(() => notified++);
      q.remove(q.items.first);
      q.clear();
      expect(q.isEmpty, isTrue);
      expect(notified, 2);
    });
  });
}
