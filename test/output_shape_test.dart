// Output shape options (S2.2): the geometry of Long side / Fit / Fill, the AI
// passes each needs, and the framing done when decoding and saving (no engine).
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:make4k/pipeline/image_ops.dart';
import 'package:make4k/pipeline/upscale_plan.dart';
import 'package:path/path.dart' as p;

void main() {
  const longSide = OutputShape.longSide, fit = OutputShape.fit, fill = OutputShape.fill;

  ShapePlan plan(int w, int h, OutputShape shape, {bool swap = true}) =>
      planShapeFor(w, h, OutputOptions(shape: shape, swapPortrait: swap));

  group('Long side 3840', () {
    test('is exactly the old behaviour: outputSize and planAiPassesFor', () {
      for (final (w, h) in [(640, 480), (1920, 1080), (1080, 1920), (500, 500), (3000, 1), (1, 3000), (12000, 9000)]) {
        final s = plan(w, h, longSide);
        final size = outputSize(w, h);
        expect((s.width, s.height), (size.width, size.height), reason: '${w}x$h');
        expect(s.crop, (left: 0, top: 0, width: w, height: h));
        expect(s.image, (left: 0, top: 0, width: size.width, height: size.height));
        expect(s.hasBackground, isFalse);
        expect(s.aiPasses, planAiPassesFor(w, h), reason: '${w}x$h');
      }
    });

    test('never swaps for portrait images', () {
      expect(usesPortraitFrame(1080, 1920, longSide), isFalse);
      expect((plan(1080, 1920, longSide, swap: false).width), 2160);
    });

    test('is the default', () {
      expect(const OutputOptions().shape, longSide);
      expect(const OutputOptions().swapPortrait, isTrue);
    });
  });

  group('Fit 3840x2160', () {
    test('a 4:3 image is centred with bars left and right', () {
      final s = plan(640, 480, fit);
      expect((s.width, s.height), (3840, 2160));
      expect(s.crop, (left: 0, top: 0, width: 640, height: 480));
      expect(s.image, (left: 480, top: 0, width: 2880, height: 2160));
      expect(s.hasBackground, isTrue);
    });

    test('a wide panorama gets bars above and below', () {
      final s = plan(4000, 1000, fit);
      expect(s.image, (left: 0, top: 600, width: 3840, height: 960));
    });

    test('images 16:9 but for rounding fill the frame: no 1-2 px strip of background', () {
      // 1366 x 768 scaled to 3840 wide is 2158.9 tall: it used to leave a
      // 1 px dark line along the bottom.
      for (final (w, h) in [(1366, 768), (1921, 1080), (1080, 1921), (3839, 2160), (7676, 4320), (768, 1366)]) {
        final s = plan(w, h, fit);
        expect(s.image, (left: 0, top: 0, width: s.width, height: s.height), reason: '${w}x$h');
        expect(s.hasBackground, isFalse, reason: '${w}x$h');
      }
      // Real bars stay: 3 px is a choice, not rounding.
      expect(plan(3837, 2160, fit).image, (left: 1, top: 0, width: 3837, height: 2160));
    });

    test('portrait images use 2160x3840 when swapping is on', () {
      expect(usesPortraitFrame(1080, 1920, fit), isTrue);
      final s = plan(1080, 1920, fit);
      expect((s.width, s.height), (2160, 3840));
      expect(s.image, (left: 0, top: 0, width: 2160, height: 3840));
      expect(s.hasBackground, isFalse);
    });

    test('portrait images stay in a landscape frame when swapping is off', () {
      final s = plan(1080, 1920, fit, swap: false);
      expect((s.width, s.height), (3840, 2160));
      expect(s.image, (left: 1312, top: 0, width: 1215, height: 2160));
    });

    test('square images are not portrait', () {
      expect(usesPortraitFrame(500, 500, fit), isFalse);
      expect(plan(500, 500, fit).image, (left: 840, top: 0, width: 2160, height: 2160));
    });

    test('needs fewer AI passes when the image is shown smaller than 3840', () {
      // 800x600: Long side needs 3840 px (two passes), Fit only 2880 (one).
      expect(plan(800, 600, longSide).aiPasses, 2);
      expect(plan(800, 600, fit).aiPasses, 1);
      expect(plan(800, 600, fit).aiTarget, 2880);
      // Big enough for its 2880 px: resize only, where Long side needs AI.
      expect(plan(3000, 2250, longSide).aiPasses, 1);
      expect(plan(3000, 2250, fit).aiPasses, 0);
    });
  });

  group('Fill 3840x2160', () {
    test('a 4:3 image loses its top and bottom, evenly', () {
      final s = plan(640, 480, fill);
      expect((s.width, s.height), (3840, 2160));
      expect(s.crop, (left: 0, top: 60, width: 640, height: 360));
      expect(s.image, (left: 0, top: 0, width: 3840, height: 2160));
      expect(s.hasBackground, isFalse);
    });

    test('a panorama loses its sides', () {
      expect(plan(4000, 1000, fill).crop, (left: 1111, top: 0, width: 1778, height: 1000));
    });

    test('portrait with swapping: 2160x3840, cut to 9:16', () {
      final s = plan(1000, 1000 * 2, fill);
      expect((s.width, s.height), (2160, 3840));
      expect(s.crop, (left: 0, top: 111, width: 1000, height: 1778));
    });

    test('portrait without swapping: a landscape slice from the middle', () {
      final s = plan(1080, 1920, fill, swap: false);
      expect((s.width, s.height), (3840, 2160));
      expect(s.crop, (left: 0, top: 656, width: 1080, height: 608));
    });

    test('AI passes are planned for the part that is kept', () {
      // 1000x400: the whole image needs one pass to 3840 wide, but Fill keeps
      // only 711x400 and shows it 3840 wide: two passes.
      expect(plan(1000, 400, longSide).aiPasses, 1);
      expect(plan(1000, 400, fill).crop.width, 711);
      expect(plan(1000, 400, fill).aiPasses, 2);
    });
  });

  test('exact 16:9 and 9:16 images are the same in every shape', () {
    for (final (w, h) in [(1920, 1080), (3840, 2160), (16, 9), (1080, 1920)]) {
      final reference = plan(w, h, longSide);
      for (final shape in [fit, fill]) {
        final s = plan(w, h, shape);
        expect(
          (s.width, s.height, s.crop, s.image),
          (reference.width, reference.height, reference.crop, reference.image),
          reason: '${w}x$h $shape',
        );
        expect(s.hasBackground, isFalse);
        expect(s.aiPasses, reference.aiPasses);
      }
    }
  });

  test('tiny images', () {
    expect(plan(1, 1, fit).image, (left: 840, top: 0, width: 2160, height: 2160));
    expect(plan(1, 1, fill).crop, (left: 0, top: 0, width: 1, height: 1));
    expect(plan(3, 1, fill).crop, (left: 0, top: 0, width: 2, height: 1));
    expect(plan(1, 1, fit).aiPasses, 2);
    expect(plan(1, 1, fill).aiPasses, 2);
  });

  test('huge images need no AI pass in any shape', () {
    for (final shape in OutputShape.values) {
      expect(plan(16000, 12000, shape).aiPasses, 0, reason: '$shape');
      expect(plan(9000, 16000, shape).aiPasses, 0, reason: '$shape');
    }
    expect(plan(16000, 12000, fill).crop, (left: 0, top: 1500, width: 16000, height: 9000));
  });

  test('thin strips', () {
    // Fit: a 1000:1 strip becomes a 4 px line in the middle; no AI pass (too
    // thin for the engine, #40).
    final line = plan(10000, 10, fit);
    expect(line.image, (left: 0, top: 1078, width: 3840, height: 4));
    expect(line.aiPasses, 0);
    // Fill keeps a small piece from the middle, which gets the AI passes the
    // whole strip couldn't.
    final piece = plan(10, 10000, fill, swap: false);
    expect(piece.crop, (left: 0, top: 4997, width: 10, height: 6));
    expect(piece.aiPasses, 2);
    expect(plan(10, 10000, fill).crop, (left: 0, top: 4991, width: 10, height: 18));
    expect(plan(1, 5000, fill, swap: false).crop.height, 1);
  });

  test('every plan stays inside the source and the frame, and keeps the shape', () {
    final rnd = math.Random(7);
    for (var n = 0; n < 3000; n++) {
      final w = 1 + rnd.nextInt(n.isEven ? 5000 : 40), h = 1 + rnd.nextInt(n % 3 == 0 ? 40 : 5000);
      for (final shape in OutputShape.values) {
        for (final swap in [true, false]) {
          final s = plan(w, h, shape, swap: swap);
          final c = s.crop, i = s.image;
          final why = '${w}x$h $shape swap $swap: $s';
          expect(c.left >= 0 && c.top >= 0 && c.width >= 1 && c.height >= 1, isTrue, reason: why);
          expect(c.left + c.width <= w && c.top + c.height <= h, isTrue, reason: why);
          expect(i.left >= 0 && i.top >= 0 && i.width >= 1 && i.height >= 1, isTrue, reason: why);
          expect(i.left + i.width <= s.width && i.top + i.height <= s.height, isTrue, reason: why);
          expect(math.max(s.width, s.height), target4K, reason: why);
          if (shape != longSide) {
            expect({s.width, s.height}, {3840, 2160}, reason: why);
            // Centred (to the pixel).
            expect((s.width - i.width - 2 * i.left).abs() <= 1, isTrue, reason: why);
            expect((s.height - i.height - 2 * i.top).abs() <= 1, isTrue, reason: why);
            expect((w - c.width - 2 * c.left).abs() <= 1, isTrue, reason: why);
            expect((h - c.height - 2 * c.top).abs() <= 1, isTrue, reason: why);
          }
          // Not stretched: the kept part and its place agree in shape, up to
          // rounding to whole pixels.
          final stretch = (c.width / c.height) / (i.width / i.height);
          // (Fit may stretch by up to fitSnap px to close a rounding strip.)
          final slack = 1 + 1 / math.min(c.width, c.height) + (1 + fitSnap) / math.min(i.width, i.height);
          expect(stretch <= slack && 1 / stretch <= slack, isTrue, reason: '$why stretch $stretch');
        }
      }
    }
  });

  test('OutputOptions compare the shape too', () {
    expect(const OutputOptions(shape: fit), isNot(const OutputOptions()));
    expect(const OutputOptions(shape: fit, swapPortrait: false), isNot(const OutputOptions(shape: fit)));
    expect(const OutputOptions(shape: fill), const OutputOptions(shape: fill));
  });

  test('describeShape', () {
    expect(describeShape(longSide), isNull);
    expect(describeShape(fit), 'fit');
    expect(describeShape(fill), 'fill');
  });

  group('framing (decode and save, no engine)', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('make4k_shape_'));
    tearDown(() => tmp.deleteSync(recursive: true));
    String path(String name) => p.join(tmp.path, name);

    /// Three horizontal bands: red on top, green in the middle, blue below,
    /// with a white square in the centre.
    img.Image bands(int w, int h, {int channels = 3}) {
      final image = img.Image(width: w, height: h, numChannels: channels);
      for (final px in image) {
        final band = px.y * 3 ~/ h;
        px
          ..r = band == 0 ? 220 : 20
          ..g = band == 1 ? 220 : 20
          ..b = band == 2 ? 220 : 20
          ..a = 255;
      }
      img.fillRect(
        image,
        x1: w ~/ 2 - 10,
        y1: h ~/ 2 - 10,
        x2: w ~/ 2 + 10,
        y2: h ~/ 2 + 10,
        color: img.ColorRgb8(255, 255, 255),
      );
      return image;
    }

    String write(String name, img.Image image) {
      File(path(name)).writeAsBytesSync(img.encodePng(image));
      return path(name);
    }

    img.Image readBack(String file) => img.decodeImage(File(file).readAsBytesSync())!;

    num luma(img.Pixel px) => img.getLuminance(px);

    test('Fit: the image in the middle, a blurred, darker copy around it', () {
      final src = write('in.png', bands(400, 300));
      final info = decodeUpright(src, path('work.png'), shape: fit);
      expect((info.width, info.height, info.workWidth, info.workHeight), (400, 300, 400, 300));
      final dims = saveFinal4K(path('work.png'), path('out.png'), jpeg: false, shape: fit);
      expect((dims.width, dims.height, dims.hasAlpha), (3840, 2160, false));
      final out = readBack(path('out.png'));

      // The image sits at 480..3359: its centre is the white square, its
      // bands are where they were.
      expect(out.getPixel(1920, 1080).r, greaterThan(240));
      expect(out.getPixel(1920, 200).r, greaterThan(200));
      expect(out.getPixel(1920, 1960).b, greaterThan(200));
      // The bars: no hard band edges (blurred), darker than the image, and
      // still showing its colours (red at the top, blue at the bottom).
      for (final x in [100, 3740]) {
        var biggestStep = 0;
        for (var y = 1; y < 2160; y++) {
          biggestStep = math.max(biggestStep, (luma(out.getPixel(x, y)) - luma(out.getPixel(x, y - 1))).abs().toInt());
        }
        expect(biggestStep, lessThan(12), reason: 'column $x is blurred');
        expect(out.getPixel(x, 50).r, greaterThan(out.getPixel(x, 50).b));
        expect(out.getPixel(x, 2110).b, greaterThan(out.getPixel(x, 2110).r));
        expect(out.getPixel(x, 50).r, lessThan(220 * fitBackgroundBrightness + 10));
      }
      // The image's edge is sharp: a clear step from the darker bar.
      expect(luma(out.getPixel(480, 200)) - luma(out.getPixel(479, 200)), greaterThan(10));
    });

    test('Fit: detail boost sharpens the image but not the background', () {
      // Fine noise (Long side's detail boost tests use real textures; noise
      // is enough to see where it acts).
      final noisy = bands(1440, 1080);
      final rnd = math.Random(1);
      for (final px in noisy) {
        px.g = (px.g + rnd.nextInt(60)).clamp(0, 255);
      }
      final src = write('in.png', noisy);
      decodeUpright(src, path('work.png'), shape: fit);
      saveFinal4K(path('work.png'), path('plain.png'), jpeg: false, shape: fit);
      saveFinal4K(path('work.png'), path('boost.png'), jpeg: false, shape: fit, detailBoost: true);
      final plain = readBack(path('plain.png')), boost = readBack(path('boost.png'));
      for (final (x, y) in [(10, 10), (470, 1080), (3370, 700), (3830, 2150)]) {
        expect(boost.getPixel(x, y), plain.getPixel(x, y), reason: 'background $x,$y');
      }
      // Inside the image, the boost changes pixels.
      var changed = 0;
      for (var y = 100; y < 2000; y += 7) {
        if (boost.getPixel(1500, y) != plain.getPixel(1500, y)) changed++;
      }
      expect(changed, greaterThan(50));
    });

    test('Fit with transparency: the empty area stays transparent', () {
      final image = bands(300, 300, channels: 4);
      for (final px in image) {
        if (px.x < 30) px.a = 0; // a transparent stripe on the left
      }
      final src = write('clear.png', image);
      final info = decodeUpright(src, path('work.png'), alphaPng: path('a.png'), shape: fit);
      expect(info.hasAlpha, isTrue);
      final dims = saveFinal4K(path('work.png'), path('out.png'), jpeg: false, shape: fit, alphaPng: path('a.png'));
      expect((dims.width, dims.height, dims.hasAlpha), (3840, 2160, true));
      final out = readBack(path('out.png'));
      expect(out.getPixel(100, 1080).a, 0); // left bar
      expect(out.getPixel(3740, 1080).a, 0); // right bar
      expect(out.getPixel(900, 1080).a, 0); // the image's own transparent stripe (840..1055)
      expect(out.getPixel(1920, 1080).a, 255);
      expect(out.getPixel(1920, 1080).r, greaterThan(240));
    });

    test('Fill: only the middle is decoded, then scaled to the frame', () {
      final src = write('in.png', bands(400, 300));
      final info = decodeUpright(src, path('work.png'), shape: fill);
      expect((info.width, info.height), (400, 300));
      expect((info.workWidth, info.workHeight), (400, 225));
      final work = readBack(path('work.png'));
      expect((work.width, work.height), (400, 225));
      final dims = saveFinal4K(path('work.png'), path('out.jpg'), jpeg: true, shape: fill);
      expect((dims.width, dims.height), (3840, 2160));
      final out = readBack(path('out.jpg'));
      expect((out.width, out.height), (3840, 2160));
      expect(out.getPixel(1920, 1080).r, greaterThan(230)); // the white square, still centred
      // Cut off evenly: red at the top, blue at the bottom, each 1/6 shorter.
      expect(out.getPixel(1920, 20).r, greaterThan(180));
      expect(out.getPixel(1920, 2140).b, greaterThan(180));
      final redRows = [for (var y = 0; y < 2160; y += 4) out.getPixel(400, y).r > 128].where((r) => r).length * 4;
      // Red is rows 0..99 of 300; rows 37..261 are kept: 63 of 225 -> 605 px.
      expect(redRows, closeTo(605, 16));
    });

    test('Fill with transparency keeps the alpha lined up with the crop', () {
      final image = bands(400, 300, channels: 4);
      for (final px in image) {
        if (px.y >= 150) px.a = 0; // bottom half transparent
      }
      final src = write('clear.png', image);
      decodeUpright(src, path('work.png'), alphaPng: path('a.png'), shape: fill);
      final dims = saveFinal4K(path('work.png'), path('out.png'), jpeg: false, shape: fill, alphaPng: path('a.png'));
      expect((dims.width, dims.height, dims.hasAlpha), (3840, 2160, true));
      final out = readBack(path('out.png'));
      // The edge is at row 150 of 300, the middle of the crop as well.
      expect(out.getPixel(1920, 1060).a, 255);
      expect(out.getPixel(1920, 1100).a, 0);
    });

    test('Fill and Fit follow the EXIF rotation', () {
      // Stored 300x200 (landscape) but marked "rotate 90°": upright it is
      // 200x300 portrait, so the frame swaps to 2160x3840.
      final stored = bands(300, 200);
      stored.exif.imageIfd.orientation = 6;
      File(path('rot.jpg')).writeAsBytesSync(img.encodeJpg(stored));
      final info = decodeUpright(path('rot.jpg'), path('work.png'), shape: fill);
      expect((info.width, info.height), (200, 300));
      expect((info.workWidth, info.workHeight), (169, 300));
      final portrait = usesPortraitFrame(info.width, info.height, fill);
      expect(portrait, isTrue);
      final dims = saveFinal4K(path('work.png'), path('out.png'), jpeg: false, shape: fill, portraitFrame: portrait);
      expect((dims.width, dims.height), (2160, 3840));
    });

    test('big images are shrunk while decoding, but never below what the shape needs', () {
      final src = path('big.png');
      File(src).writeAsBytesSync(img.encodePng(bands(4000, 3000), level: 1));
      final fitInfo = decodeUpright(src, path('fit.png'), shape: fit);
      expect((fitInfo.workWidth, fitInfo.workHeight), (2880, 2160));
      final fillInfo = decodeUpright(src, path('fill.png'), shape: fill);
      expect((fillInfo.workWidth, fillInfo.workHeight), (3840, 2160));
      final longInfo = decodeUpright(src, path('long.png'));
      expect((longInfo.workWidth, longInfo.workHeight), (3840, 2880));
    });

    test('a big JPEG keeps enough pixels for Fill when decoded at reduced scale', () {
      // 2000x7680 portrait, Fill without swapping: the kept slice is
      // 2000x1125 shown 3840 wide, so the JPEG must not be decoded at 1/2
      // (as Long side does: 7680 / 2 >= 3840), which would leave 1000x563.
      final src = path('tall.jpg');
      File(src).writeAsBytesSync(img.encodeJpg(bands(2000, 7680), quality: 70));
      final slice = decodeUpright(src, path('slice.png'), shape: fill, swapPortrait: false);
      expect((slice.width, slice.height), (2000, 7680));
      expect((slice.workWidth, slice.workHeight), (2000, 1125));
      expect(planShape(2000, 7680, fill).aiPasses, 1);
      final long = decodeUpright(src, path('long.png'));
      expect((long.workWidth, long.workHeight), (1000, 3840));
    });
  });
}
