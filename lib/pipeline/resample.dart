// Smooth resizing (bicubic with a filter as wide as the shrink factor), so
// every source pixel counts. The image package's cubic interpolation looks at
// a few source pixels only: at 7680 to 3840 it kept every second pixel and
// dropped the rest, which aliased fine texture (bug #10).
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// For each target pixel, the source pixels it is made of and their weights.
class _Filter {
  _Filter(this.start, this.count, this.weights, this.taps);

  /// Bicubic (a = -0.5), centred on pixel middles, for [from] to [to] pixels.
  factory _Filter.bicubic(int from, int to) {
    final scale = from / to;
    final stretch = math.max(scale, 1.0); // when shrinking, cover all source pixels
    final support = 2 * stretch;
    final taps = (support * 2).ceil() + 1;
    final start = Int32List(to), count = Int32List(to);
    final weights = Float64List(to * taps);
    for (var i = 0; i < to; i++) {
      final centre = (i + 0.5) * scale;
      final lo = math.max(0, (centre - support + 0.5).floor());
      final hi = math.min(from, (centre + support + 0.5).floor());
      var sum = 0.0;
      for (var s = lo; s < hi; s++) {
        sum += weights[i * taps + s - lo] = _cubic((s + 0.5 - centre) / stretch);
      }
      for (var k = 0; k < hi - lo; k++) {
        weights[i * taps + k] /= sum;
      }
      start[i] = lo;
      count[i] = hi - lo;
    }
    return _Filter(start, count, weights, taps);
  }

  final Int32List start;
  final Int32List count;
  final Float64List weights;
  final int taps;

  static double _cubic(double x) {
    x = x.abs();
    if (x < 1) return (1.5 * x - 2.5) * x * x + 1;
    if (x < 2) return ((-0.5 * x + 2.5) * x - 4) * x + 2;
    return 0;
  }
}

/// Resizes rows of [channels] interleaved values. [readRow] fills a row of the
/// source (called once per row, from the top); [writeRow] gets each finished
/// row. Only the rows the filter needs are kept, never the whole image.
void resampleRows({
  required int width,
  required int height,
  required int toWidth,
  required int toHeight,
  required int channels,
  required void Function(int y, Float32List row) readRow,
  required void Function(int y, Float32List row) writeRow,
}) {
  final fx = _Filter.bicubic(width, toWidth), fy = _Filter.bicubic(height, toHeight);
  final source = Float32List(width * channels);
  final kept = List.generate(fy.taps, (_) => Float32List(toWidth * channels));
  final out = Float32List(toWidth * channels);
  var next = 0; // the first source row not read yet
  for (var y = 0; y < toHeight; y++) {
    final first = fy.start[y], rows = fy.count[y];
    for (; next < first + rows; next++) {
      readRow(next, source);
      _resampleRow(source, kept[next % fy.taps], fx, channels);
    }
    out.fillRange(0, out.length, 0);
    for (var k = 0; k < rows; k++) {
      final w = fy.weights[y * fy.taps + k];
      if (w == 0) continue;
      final row = kept[(first + k) % fy.taps];
      for (var i = 0; i < out.length; i++) {
        out[i] += w * row[i];
      }
    }
    writeRow(y, out);
  }
}

void _resampleRow(Float32List source, Float32List out, _Filter f, int channels) {
  for (var x = 0, o = 0; x < f.start.length; x++) {
    final from = f.start[x] * channels, at = x * f.taps, n = f.count[x];
    for (var c = 0; c < channels; c++, o++) {
      var sum = 0.0;
      for (var k = 0, s = from + c; k < n; k++, s += channels) {
        sum += f.weights[at + k] * source[s];
      }
      out[o] = sum;
    }
  }
}

/// [value] as an 8-bit sample.
int toByte(double value) => value <= 0 ? 0 : (value >= 255 ? 255 : (value + 0.5).toInt());

/// Returns [image] (8-bit, no palette) at [width] x [height].
img.Image resampleImage(img.Image image, int width, int height) {
  assert(image.format == img.Format.uint8 && !image.hasPalette);
  final ch = image.numChannels;
  final src = image.toUint8List(), srcRow = image.width * ch;
  final dst = Uint8List(width * height * ch), dstRow = width * ch;
  resampleRows(
    width: image.width,
    height: image.height,
    toWidth: width,
    toHeight: height,
    channels: ch,
    readRow: (y, row) {
      for (var i = 0, s = y * srcRow; i < srcRow; i++, s++) {
        row[i] = src[s].toDouble();
      }
    },
    writeRow: (y, row) {
      for (var i = 0, d = y * dstRow; i < dstRow; i++, d++) {
        dst[d] = toByte(row[i]);
      }
    },
  );
  return img.Image.fromBytes(width: width, height: height, bytes: dst.buffer, numChannels: ch);
}
