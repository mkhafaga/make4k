// "Detail boost": a light unsharp mask on brightness only, run on the final
// 4K image. The AI models smooth textures while removing compression noise;
// this brings back crispness without colour fringes or halos:
//  - only brightness is sharpened, so colours don't fringe;
//  - tiny differences (below [threshold]) are left alone, so flat areas and
//    leftover noise aren't made grainy;
//  - each pixel moves by at most [limit] levels, so strong edges don't get
//    bright or dark halos.
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

class DetailBoost {
  const DetailBoost({this.sigma = 1.2, this.amount = 0.5, this.threshold = 1.5, this.limit = 18});

  /// For an original shown [scale] times as large in the result. Tuned on
  /// real photos with a known original, after their own detail was put back
  /// (keep_detail.dart): the closer the original is to 4K, the less is
  /// missing. More than this only adds crispness the photo never had (bug #9).
  factory DetailBoost.forScale(double scale) => DetailBoost(amount: ((scale - 1) / 4).clamp(0.0, 0.5));

  /// Blur radius (Gaussian sigma, in output pixels) the detail is measured against.
  final double sigma;

  /// How much of the measured detail is added back.
  final double amount;

  /// Brightness differences up to this many levels are treated as noise.
  final double threshold;

  /// The most any pixel's brightness may change, in levels (0–255).
  final double limit;

  static const standard = DetailBoost();
}

/// Returns a sharpened copy of [image] (8-bit, RGB or RGBA; alpha is kept).
img.Image applyDetailBoost(img.Image image, [DetailBoost boost = DetailBoost.standard]) {
  if (boost.amount <= 0) return image;
  var src = image;
  if (src.hasPalette || src.format != img.Format.uint8 || src.numChannels < 3) {
    src = src.convert(format: img.Format.uint8, numChannels: src.hasAlpha ? 4 : 3);
  }
  final out = src.clone();
  final w = out.width, h = out.height, ch = out.numChannels;
  final px = out.toUint8List();
  final n = w * h;

  // Brightness (Rec. 601 weights) as floats.
  final luma = Float32List(n);
  for (var i = 0, o = 0; i < n; i++, o += ch) {
    luma[i] = 0.299 * px[o] + 0.587 * px[o + 1] + 0.114 * px[o + 2];
  }
  final blurred = _gaussianBlur(luma, w, h, boost.sigma);

  for (var i = 0, o = 0; i < n; i++, o += ch) {
    final d = luma[i] - blurred[i];
    final mag = d.abs() - boost.threshold;
    if (mag <= 0) continue;
    var delta = boost.amount * (d > 0 ? mag : -mag);
    if (delta > boost.limit) delta = boost.limit;
    if (delta < -boost.limit) delta = -boost.limit;
    for (var c = 0; c < 3; c++) {
      final v = (px[o + c] + delta).round();
      px[o + c] = v < 0 ? 0 : (v > 255 ? 255 : v);
    }
  }
  return out;
}

/// Separable Gaussian blur of a single-channel float image, edges clamped.
Float32List _gaussianBlur(Float32List src, int w, int h, double sigma) {
  final r = math.max(1, (sigma * 3).ceil());
  final k = Float32List(2 * r + 1);
  var sum = 0.0;
  for (var i = -r; i <= r; i++) {
    sum += k[i + r] = math.exp(-(i * i) / (2 * sigma * sigma));
  }
  for (var i = 0; i < k.length; i++) {
    k[i] /= sum;
  }

  final tmp = Float32List(w * h);
  for (var y = 0; y < h; y++) {
    final row = y * w;
    for (var x = 0; x < w; x++) {
      var acc = 0.0;
      for (var i = -r; i <= r; i++) {
        final xx = x + i < 0 ? 0 : (x + i >= w ? w - 1 : x + i);
        acc += k[i + r] * src[row + xx];
      }
      tmp[row + x] = acc;
    }
  }
  final dst = Float32List(w * h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      var acc = 0.0;
      for (var i = -r; i <= r; i++) {
        final yy = y + i < 0 ? 0 : (y + i >= h ? h - 1 : y + i);
        acc += k[i + r] * tmp[yy * w + x];
      }
      dst[y * w + x] = acc;
    }
  }
  return dst;
}
