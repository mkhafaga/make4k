// Puts the photo's own fine detail back after the AI step (bug #9). The AI
// models smooth real texture, and photos over 1920 px are shrunk before they
// reach the engine, so what the original shows and the result doesn't is
// added back: the result is shrunk to the original's size, compared with it,
// and the difference is enlarged and added.
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'resample.dart';

/// How much of the original's detail goes back. Tuned on real photos with a
/// known original, compressed ones included.
class KeepDetail {
  const KeepDetail({
    this.strength = 1,
    this.colour = 1,
    this.threshold = 2,
    this.textureThreshold = 0.5,
    this.softness = 0,
  });

  /// For an original shown [scale] times as large in the result. [drawing] is
  /// for the Art model: clean lines matter more there than texture, and faint
  /// marks around them are compression noise.
  factory KeepDetail.forScale(double scale, {bool drawing = false}) {
    final far = (scale - 2).clamp(0.0, 1.0); // 0 up to 2x (1920 px), 1 from 3x (1280 px)
    return drawing
        ? KeepDetail(strength: 0.5 * (1 - far), colour: 1 - 0.5 * far, textureThreshold: 2)
        : KeepDetail(colour: 1 - 0.5 * far, softness: (scale - 3).clamp(0.0, 1.0));
  }

  /// Share of the missing detail that is added back (0-1).
  final double strength;

  /// The same for its colour part, on top of [strength]: JPEG stores colour
  /// coarsely, so small images would get blotches back.
  final double colour;

  /// Differences up to this many levels are left out where the original is
  /// smooth: in skies they are compression blocks, not detail.
  final double threshold;

  /// The same where the original has texture. Lower, because skin and fabric
  /// are made of differences that small (bug #14).
  final double textureThreshold;

  /// How softly the detail is enlarged (0-1). Enlarged sharply, every pixel of
  /// a small original shows up as a dot, and together they form a grid (bug
  /// #24). Up to 3x they are too small to see.
  final double softness;
}

/// Adds the detail of [original] that [result] lacks to [result], in place.
/// Both are 8-bit RGB and show the same picture; [result] is at least as
/// large. [keepOut] marks pixels of [original] to leave alone (0 = as usual,
/// 255 = untouched), see [changedAreas].
void keepDetail(img.Image result, img.Image original, KeepDetail keep, {Uint8List? keepOut}) {
  assert(result.numChannels == 3 && original.numChannels == 3);
  if (keep.strength <= 0) return;
  final w = original.width, h = original.height;
  final src = original.toUint8List(), out = result.toUint8List();
  final texture = keep.textureThreshold < keep.threshold ? _texture(src, w, h) : null;
  // What is missing, in 1/64 levels.
  final missing = Int16List(w * h * 3);
  resampleRows(
    width: result.width,
    height: result.height,
    toWidth: w,
    toHeight: h,
    channels: 3,
    readRow: (y, row) => _readBytes(out, y, row),
    writeRow: (y, row) {
      for (var x = 0, i = 0, o = y * w * 3; x < w; x++, i += 3, o += 3) {
        final r = src[o] - row[i], g = src[o + 1] - row[i + 1], b = src[o + 2] - row[i + 2];
        final light = 0.299 * r + 0.587 * g + 0.114 * b;
        final weight = 64 * keep.strength * (keepOut == null ? 1 : 1 - keepOut[y * w + x] / 255);
        final threshold = texture == null
            ? keep.threshold
            : keep.threshold + (keep.textureThreshold - keep.threshold) * texture[y * w + x] / 255;
        double part(double d) {
          final v = light + keep.colour * (d - light);
          final size = v.abs() - threshold;
          return size <= 0 ? 0 : (v < 0 ? -size : size) * weight;
        }

        missing[o] = part(r).round();
        missing[o + 1] = part(g).round();
        missing[o + 2] = part(b).round();
      }
    },
  );
  resampleRows(
    width: w,
    height: h,
    toWidth: result.width,
    toHeight: result.height,
    channels: 3,
    soft: keep.softness,
    readRow: (y, row) {
      for (var i = 0, s = y * row.length; i < row.length; i++, s++) {
        row[i] = missing[s] / 64;
      }
    },
    writeRow: (y, row) {
      for (var i = 0, o = y * row.length; i < row.length; i++, o++) {
        out[o] = toByte(out[o] + row[i]);
      }
    },
  );
}

/// Where an RGB image has texture: 0 = smooth (at most the traces JPEG leaves
/// in a sky), 255 = textured. Goes by how much the brightness varies around
/// each pixel, in levels.
Uint8List _texture(Uint8List rgb, int w, int h) {
  const smooth = 0.7, textured = 1.4;
  final n = w * h;
  final light = Float32List(n);
  for (var i = 0, o = 0; i < n; i++, o += 3) {
    light[i] = 0.299 * rgb[o] + 0.587 * rgb[o + 1] + 0.114 * rgb[o + 2];
  }
  final fine = _boxBlur(light, w, h, 2);
  for (var i = 0; i < n; i++) {
    final d = light[i] - fine[i];
    fine[i] = d * d;
  }
  final energy = _boxBlur(fine, w, h, 7);
  final out = Uint8List(n);
  for (var i = 0; i < n; i++) {
    final t = (math.sqrt(math.max(0, energy[i])) - smooth) / (textured - smooth);
    out[i] = (255 * t.clamp(0.0, 1.0)).round();
  }
  return out;
}

/// Average of the square of side 2 [r] + 1 around each pixel, edges clamped.
Float32List _boxBlur(Float32List src, int w, int h, int r) {
  final size = 2 * r + 1;
  final rows = Float32List(w * h), out = Float32List(w * h);
  for (var y = 0; y < h; y++) {
    final row = y * w;
    var sum = 0.0;
    for (var i = -r; i <= r; i++) {
      sum += src[row + i.clamp(0, w - 1)];
    }
    for (var x = 0; x < w; x++) {
      rows[row + x] = sum / size;
      sum += src[row + math.min(x + r + 1, w - 1)] - src[row + math.max(x - r, 0)];
    }
  }
  final sums = Float64List(w);
  for (var i = -r; i <= r; i++) {
    final row = i.clamp(0, h - 1) * w;
    for (var x = 0; x < w; x++) {
      sums[x] += rows[row + x];
    }
  }
  for (var y = 0; y < h; y++) {
    final row = y * w, enter = math.min(y + r + 1, h - 1) * w, leave = math.max(y - r, 0) * w;
    for (var x = 0; x < w; x++) {
      out[row + x] = sums[x] / size;
      sums[x] += rows[enter + x] - rows[leave + x];
    }
  }
  return out;
}

void _readBytes(Uint8List bytes, int y, Float32List row) {
  for (var i = 0, s = y * row.length; i < row.length; i++, s++) {
    row[i] = bytes[s].toDouble();
  }
}

/// Where [after] differs from [before] (same size, 8-bit RGB), as a soft mask
/// of [width] x [height] for [keepDetail]: restored faces were redrawn on
/// purpose, so the original's version of them must not come back.
Uint8List changedAreas(img.Image before, img.Image after, int width, int height) {
  final a = before.toUint8List(), b = after.toUint8List();
  final w = before.width, h = before.height;
  // Coarse cells hide the odd pixel that happens to be equal inside a face.
  const cell = 16;
  final cw = (w + cell - 1) ~/ cell, ch = (h + cell - 1) ~/ cell;
  final cells = Uint8List(cw * ch);
  for (var y = 0, i = 0; y < h; y++) {
    final row = (y ~/ cell) * cw;
    for (var x = 0; x < w; x++, i += 3) {
      if (a[i] != b[i] || a[i + 1] != b[i + 1] || a[i + 2] != b[i + 2]) cells[row + x ~/ cell] = 255;
    }
  }
  // One cell wider all round, so enlarging the mask smoothly leaves the
  // changed cells themselves fully covered.
  final wide = Uint8List(cw * ch);
  for (var y = 0; y < ch; y++) {
    for (var x = 0; x < cw; x++) {
      for (var yy = math.max(0, y - 1); yy <= math.min(ch - 1, y + 1); yy++) {
        for (var xx = math.max(0, x - 1); xx <= math.min(cw - 1, x + 1); xx++) {
          if (cells[yy * cw + xx] != 0) wide[y * cw + x] = 255;
        }
      }
    }
  }
  final mask = Uint8List(width * height);
  for (var y = 0; y < height; y++) {
    final v = ((y + 0.5) * h / height / cell - 0.5).clamp(0.0, ch - 1.0);
    final y0 = v.floor(), y1 = math.min(y0 + 1, ch - 1), fy = v - y0;
    for (var x = 0; x < width; x++) {
      final u = ((x + 0.5) * w / width / cell - 0.5).clamp(0.0, cw - 1.0);
      final x0 = u.floor(), x1 = math.min(x0 + 1, cw - 1), fx = u - x0;
      final top = wide[y0 * cw + x0] * (1 - fx) + wide[y0 * cw + x1] * fx;
      final bottom = wide[y1 * cw + x0] * (1 - fx) + wide[y1 * cw + x1] * fx;
      mask[y * width + x] = toByte(top * (1 - fy) + bottom * fy);
    }
  }
  return mask;
}
