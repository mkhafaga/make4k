// The original's fine detail comes back after the AI step (bug #9).
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:make4k/pipeline/detail_boost.dart';
import 'package:make4k/pipeline/image_ops.dart';
import 'package:make4k/pipeline/keep_detail.dart';
import 'package:make4k/pipeline/resample.dart';
import 'package:make4k/pipeline/upscale_plan.dart';
import 'package:path/path.dart' as p;

/// Gravel: random blobs of a few pixels.
img.Image gravel(int w, int h) {
  final r = math.Random(5);
  final i = img.Image(width: w, height: h);
  for (final px in i) {
    px
      ..r = 60 + r.nextInt(130)
      ..g = 50 + r.nextInt(130)
      ..b = 40 + r.nextInt(130);
  }
  return img.gaussianBlur(i, radius: 1);
}

/// What an AI pass does to texture: larger, but smooth.
img.Image smoothed(img.Image i, int w, int h) => img.gaussianBlur(resampleImage(i, w, h), radius: 4);

/// Average difference in levels.
double difference(img.Image a, img.Image b) {
  final x = a.toUint8List(), y = b.toUint8List();
  var sum = 0;
  for (var i = 0; i < x.length; i++) {
    sum += (x[i] - y[i]).abs();
  }
  return sum / x.length;
}

void main() {
  group('keepDetail', () {
    test('brings back the texture the AI step smoothed away', () {
      final original = gravel(300, 200);
      final result = smoothed(original, 384, 256);
      double lost() => difference(resampleImage(result, 300, 200), original);
      final before = lost();
      keepDetail(result, original, KeepDetail.forScale(1.28));
      expect(before, greaterThan(8));
      expect(lost(), lessThan(before * 0.45));
    });

    test('leaves out faint differences (compression blocks in a sky)', () {
      final sky = img.Image(width: 64, height: 40)..clear(img.ColorRgb8(120, 170, 230));
      final blocks = sky.clone();
      for (final px in blocks) {
        if ((px.x ~/ 8 + px.y ~/ 8).isEven) {
          px
            ..r -= 2
            ..g -= 2
            ..b -= 2;
        }
      }
      final result = resampleImage(sky, 128, 80);
      keepDetail(result, blocks, KeepDetail.forScale(2));
      expect(difference(result, resampleImage(sky, 128, 80)), 0);
    });

    test('brings back faint texture such as skin and fabric (bug #14)', () {
      // Differences of a few levels, mostly below the threshold for skies.
      final random = math.Random(14);
      final skin = img.Image(width: 300, height: 200);
      for (final px in skin) {
        final d = random.nextInt(13) - 6;
        px
          ..r = 205 + d
          ..g = 160 + d
          ..b = 135 + d;
      }
      final original = img.gaussianBlur(skin, radius: 1);
      for (final scale in [2, 3, 4]) {
        final result = smoothed(original, 300 * scale, 200 * scale);
        double lost() => difference(resampleImage(result, 300, 200), original);
        final before = lost();
        keepDetail(result, original, KeepDetail.forScale(scale.toDouble()));
        expect(before, inInclusiveRange(0.7, 2), reason: '${scale}x');
        expect(lost(), lessThan(before * 0.65), reason: '${scale}x');
      }
    });

    test('small originals: single pixels do not show as a grid (bug #24)', () {
      // The finest texture there is: every other pixel lighter.
      final original = img.Image(width: 60, height: 40);
      for (final px in original) {
        final v = (px.x + px.y).isEven ? 140 : 100;
        px
          ..r = v
          ..g = v
          ..b = v;
      }
      double contrast(double scale) {
        final result = img.Image(width: (60 * scale).round(), height: (40 * scale).round())
          ..clear(img.ColorRgb8(120, 120, 120));
        keepDetail(result, original, KeepDetail.forScale(scale));
        final inside = img.copyCrop(result, x: 40, y: 40, width: 60, height: 40).toUint8List();
        return (inside.reduce(math.max) - inside.reduce(math.min)) / 40;
      }

      expect(contrast(3), greaterThan(0.8));
      expect(contrast(3.5), inInclusiveRange(0.3, 0.8));
      expect(contrast(4), lessThan(0.2));
      expect(contrast(8), lessThan(0.2));
    });

    test('keeps the compression traces of a sky out', () {
      final sky = img.Image(width: 640, height: 360);
      for (final px in sky) {
        px
          ..r = 90 + 70 * px.y ~/ 360
          ..g = 140 + 60 * px.y ~/ 360
          ..b = 215 + 25 * px.y ~/ 360;
      }
      final jpeg = img.decodeJpg(img.encodeJpg(sky, quality: 50))!;
      final result = resampleImage(sky, 1920, 1080), before = result.clone();
      keepDetail(result, jpeg, KeepDetail.forScale(3));
      expect(difference(jpeg, sky), greaterThan(0.3));
      expect(difference(result, before), lessThan(0.05));
    });

    test('leaves the marked area alone', () {
      final original = gravel(200, 100);
      final result = smoothed(original, 400, 200), before = result.clone();
      final after = result.clone();
      img.fillRect(after, x1: 100, y1: 50, x2: 180, y2: 130, color: img.ColorRgb8(200, 150, 120));
      final face = after.clone();
      keepDetail(after, original, KeepDetail.forScale(2), keepOut: changedAreas(before, face, 200, 100));
      img.Image part(img.Image i, int x) => img.copyCrop(i, x: x, y: 50, width: 81, height: 81);
      expect(difference(part(after, 100), part(face, 100)), 0);
      expect(difference(part(after, 280), part(face, 280)), greaterThan(4));
    });

    test('nothing changed: nothing is marked', () {
      final i = gravel(70, 50);
      expect(changedAreas(i, i.clone(), 35, 25).every((v) => v == 0), isTrue);
    });

    test('small images get less colour back, drawings less of everything', () {
      final photos = [
        for (final scale in [1.28, 2.0, 3.0, 6.0]) KeepDetail.forScale(scale),
      ];
      expect(photos.map((k) => k.strength), [1, 1, 1, 1]);
      expect(photos.map((k) => k.colour), [1, 1, 0.5, 0.5]);
      expect(photos.map((k) => k.softness), [0, 0, 0, 1]);
      final drawings = [
        for (final scale in [1.28, 3.0]) KeepDetail.forScale(scale, drawing: true),
      ];
      expect(drawings.map((k) => k.strength), [0.5, 0]);
      expect(drawings.map((k) => k.textureThreshold), [2, 2]);
    });
  });

  test('Detail boost sharpens less the closer the original is to 4K', () {
    double amount(double scale) => DetailBoost.forScale(scale).amount;
    expect([amount(1), amount(2), amount(3), amount(6)], [0, 0.25, 0.5, 0.5]);
  });

  group('saveFinal4K', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('make4k_keep_'));
    tearDown(() => tmp.deleteSync(recursive: true));
    String path(String name) => p.join(tmp.path, name);
    String write(String name, img.Image i) {
      File(path(name)).writeAsBytesSync(img.encodePng(i, level: 1));
      return path(name);
    }

    img.Image read(String name) => img.decodePng(File(path(name)).readAsBytesSync())!;

    for (final shape in OutputShape.values) {
      test('puts the detail back in the right place (${shape.name})', () {
        // A 3:2 photo; for Fill, decodeUpright cuts it to the frame's shape.
        write('photo.png', gravel(3000, 2000));
        final info = decodeUpright(path('photo.png'), path('source.png'), shape: shape);
        final original = read('source.png');
        final ai = write('ai.png', smoothed(original, info.workWidth * 2, info.workHeight * 2));
        saveFinal4K(ai, path('without.png'), jpeg: false, shape: shape);
        saveFinal4K(ai, path('with.png'), jpeg: false, shape: shape, originalPng: path('source.png'));
        final placed = planShape(original.width, original.height, shape).image;
        double lost(String name) {
          final result = img.copyCrop(
            read(name),
            x: placed.left,
            y: placed.top,
            width: placed.width,
            height: placed.height,
          );
          return difference(resampleImage(result, original.width, original.height), original);
        }

        expect(lost('with.png'), lessThan(lost('without.png') * 0.5));
      }, timeout: const Timeout(Duration(minutes: 2)));
    }

    test('restored faces stay as they are', () {
      final original = gravel(1920, 1080);
      write('source.png', original);
      final before = smoothed(original, 3840, 2160);
      write('ai.png', before);
      final after = before.clone();
      img.fillCircle(after, x: 1000, y: 1000, radius: 300, color: img.ColorRgb8(210, 160, 130));
      write('faces.png', after);
      saveFinal4K(
        path('faces.png'),
        path('out.png'),
        jpeg: false,
        originalPng: path('source.png'),
        beforeFacesPng: path('ai.png'),
      );
      img.Image part(img.Image i, int x) => img.copyCrop(i, x: x, y: 850, width: 300, height: 300);
      final out = read('out.png');
      expect(difference(part(out, 850), part(after, 850)), 0);
      expect(difference(part(out, 2500), part(after, 2500)), greaterThan(4));
    });

    test('Detail boost leaves an image that is already 4K as it was', () {
      write('in.png', gravel(3840, 400));
      saveFinal4K(path('in.png'), path('out.png'), jpeg: false, detailBoost: true);
      expect(difference(read('out.png'), read('in.png')), 0);
    });
  });
}
