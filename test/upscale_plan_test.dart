import 'package:flutter_test/flutter_test.dart';
import 'package:make4k/pipeline/upscale_plan.dart';
import 'package:path/path.dart' as p;

void main() {
  group('planAiPasses', () {
    final cases = {
      6000: 0, // bigger than 4K: resize only
      3840: 0, // exactly 4K
      3000: 1, // scaled to 1920 first, then one pass
      1920: 1,
      1280: 1,
      960: 1, // 960 * 4 = 3840
      959: 2,
      640: 2,
      64: 2, // tiny: two passes, then a plain resize for the rest
    };
    cases.forEach((longSide, passes) {
      test('$longSide px -> $passes', () => expect(planAiPasses(longSide), passes));
    });
  });

  group('aiInputSize', () {
    test('normal sizes go to the engine as they are', () {
      expect(aiInputSize(640, 480), isNull);
      expect(aiInputSize(1920, 1080), isNull);
      expect(aiInputSize(16, 16), isNull);
    });
    test('big inputs are scaled to 1920 on the long side', () {
      expect(aiInputSize(3000, 1500), (width: 1920, height: 960));
      expect(aiInputSize(1440, 2560), (width: 1080, height: 1920));
    });
    test('tiny inputs are enlarged by a whole factor to at least 16 px (bug #30)', () {
      expect(aiInputSize(1, 1), (width: 16, height: 16));
      expect(aiInputSize(2, 3), (width: 16, height: 24));
      expect(aiInputSize(200, 4), (width: 800, height: 16));
      expect(aiInputSize(12, 40), (width: 24, height: 80));
    });
    test('very thin strips are shrunk, then enlarged', () {
      expect(aiInputSize(3000, 10), (width: 5760, height: 18));
    });
  });

  group('planAiPassesFor', () {
    test('normal and tiny images get the usual passes', () {
      expect(planAiPassesFor(640, 480), 2);
      expect(planAiPassesFor(3000, 1500), 1);
      expect(planAiPassesFor(1, 1), 2);
      expect(planAiPassesFor(200, 4), 2);
      expect(planAiPassesFor(500, 1), 2);
    });
    test('strips too thin for the engine get a plain resize', () {
      // 3000x1 would go to the engine as 30720x16, too wide for its PNG writer.
      expect(planAiPassesFor(3000, 1), 0);
      expect(planAiPassesFor(1, 3000), 0);
      expect(planAiPassesFor(1100, 1), 0);
    });
    test('no planned engine input is ever above the limit', () {
      for (final (w, h) in [(3000, 2), (1500, 1), (1024, 1), (5000, 9), (200, 1), (959, 1), (1, 900)]) {
        var (cw, ch) = (w, h);
        for (var i = 0; i < planAiPassesFor(w, h); i++) {
          final s = aiInputSize(cw, ch) ?? (width: cw, height: ch);
          expect(s.width <= maxEngineInput && s.height <= maxEngineInput, isTrue, reason: '${w}x$h pass $i: $s');
          (cw, ch) = (s.width * 4, s.height * 4);
        }
      }
    });
  });

  test('describePlan', () {
    expect(describePlan(0), 'resize only');
    expect(describePlan(1), '4× AI');
    expect(describePlan(2), '2 × 4× AI');
  });

  group('outputSize', () {
    test('landscape 16:9 becomes 3840x2160', () {
      expect(outputSize(1920, 1080), (width: 3840, height: 2160));
    });
    test('portrait keeps its shape with a 3840 tall side', () {
      expect(outputSize(1080, 1920), (width: 2160, height: 3840));
    });
    test('4:3 and square', () {
      expect(outputSize(640, 480), (width: 3840, height: 2880));
      expect(outputSize(500, 500), (width: 3840, height: 3840));
    });
    test('very wide panorama keeps at least 1 px', () {
      expect(outputSize(100000, 10).height, greaterThanOrEqualTo(1));
    });
  });

  group('saveAsJpeg', () {
    test('photos stay JPEG', () {
      expect(saveAsJpeg('a.JPG', hasAlpha: false), isTrue);
      expect(saveAsJpeg('a.jpeg', hasAlpha: false), isTrue);
      expect(saveAsJpeg('a.webp', hasAlpha: false), isTrue);
    });
    test('lossless or transparent images become PNG', () {
      expect(saveAsJpeg('a.png', hasAlpha: false), isFalse);
      expect(saveAsJpeg('a.bmp', hasAlpha: false), isFalse);
      expect(saveAsJpeg('a.webp', hasAlpha: true), isFalse);
    });
  });

  group('uniqueOutputPath', () {
    final input = p.join('C:', 'pics', 'beach.jpg');

    test('adds _4K next to the original', () {
      expect(uniqueOutputPath(input, jpeg: true), p.join('C:', 'pics', 'beach_4K.jpg'));
      expect(uniqueOutputPath(input, jpeg: false), p.join('C:', 'pics', 'beach_4K.png'));
    });

    test('never reuses an existing name', () {
      final existing = {
        p.join('C:', 'pics', 'beach_4K.jpg'),
        p.join('C:', 'pics', 'beach_4K (2).jpg'),
      };
      expect(
        uniqueOutputPath(input, jpeg: true, exists: existing.contains),
        p.join('C:', 'pics', 'beach_4K (3).jpg'),
      );
    });
  });
}
