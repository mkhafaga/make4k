import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:make4k/pipeline/resample.dart';

img.Image draw(int w, int h, int Function(int x, int y, int c) value, {int channels = 3}) {
  final b = Uint8List(w * h * channels);
  for (var y = 0, i = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      for (var c = 0; c < channels; c++, i++) {
        b[i] = value(x, y, c);
      }
    }
  }
  return img.Image.fromBytes(width: w, height: h, bytes: b.buffer, numChannels: channels);
}

void main() {
  for (final (name, value) in [
    ('checkerboard', (int x, int y, int c) => (x + y).isEven ? 255 : 0),
    ('columns', (int x, int y, int c) => x.isEven ? 255 : 0),
    ('rows', (int x, int y, int c) => y.isEven ? 255 : 0),
  ]) {
    for (final size in [32, 24, 13]) {
      test('a 64 px black and white $name turns grey at $size px (bug #10)', () {
        final out = resampleImage(draw(64, 64, value), size, size).toUint8List();
        // Away from the borders, where the pattern is cut off.
        for (var y = 3; y < size - 3; y++) {
          for (var x = 3; x < size - 3; x++) {
            expect(out[(y * size + x) * 3], closeTo(127.5, 12), reason: '$x,$y');
          }
        }
      });
    }
  }

  test('flat colours stay exact at any size, with 1, 3 and 4 channels', () {
    for (final channels in [1, 3, 4]) {
      final flat = draw(37, 23, (x, y, c) => 40 + 60 * c, channels: channels);
      for (final (w, h) in [(74, 46), (19, 11), (5, 60), (1, 1), (37, 5)]) {
        final out = resampleImage(flat, w, h);
        expect((out.width, out.height, out.numChannels), (w, h, channels));
        final b = out.toUint8List();
        for (var i = 0; i < b.length; i++) {
          expect(b[i], 40 + 60 * (i % channels));
        }
      }
    }
  });

  test('the picture does not shift', () {
    // A bright square in the middle stays centred when shrunk and enlarged.
    final square = draw(64, 64, (x, y, c) => x >= 24 && x < 40 && y >= 24 && y < 40 ? 255 : 0);
    for (final size in [32, 40, 128]) {
      final b = resampleImage(square, size, size).toUint8List();
      var sum = 0.0, sx = 0.0, sy = 0.0;
      for (var y = 0; y < size; y++) {
        for (var x = 0; x < size; x++) {
          final v = b[(y * size + x) * 3];
          sum += v;
          sx += v * (x + 0.5);
          sy += v * (y + 0.5);
        }
      }
      expect(sx / sum, closeTo(size / 2, 0.01));
      expect(sy / sum, closeTo(size / 2, 0.01));
    }
  });

  test('overshoot is clamped, never wrapped', () {
    final edge = draw(64, 8, (x, y, c) => x < 32 ? 0 : 255);
    final b = resampleImage(edge, 100, 8).toUint8List();
    expect(b.first, 0);
    expect(b.last, 255);
    for (var x = 1; x < 100; x++) {
      expect((b[x * 3] - b[(x - 1) * 3]).abs(), lessThan(200));
    }
  });
}
