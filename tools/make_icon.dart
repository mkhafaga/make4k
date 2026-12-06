// Draws the Make4K app icon from code and writes it out:
//
//   windows/runner/resources/app_icon.ico  every size Windows asks for
//                                          (exe, window, taskbar, installer)
//   assets/icon/make4k.png                 256 px, shown inside the app
//
// Run from the project folder:  dart run tools/make_icon.dart
//
// The design is original and uses no fonts or third-party artwork: a rounded
// indigo-to-violet square with a bold white "4K" built from straight strokes,
// and, from 48 px up, four corner marks like a camera frame. Small sizes get a
// bigger "4K" and a tighter square so it still reads at 16 px.
// test/app_icon_test.dart checks that the committed files match this script.
import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Sizes in the .ico, as Windows uses them at 100-200 % display scaling.
const iconSizes = [16, 20, 24, 32, 40, 48, 64, 256];

const icoPath = 'windows/runner/resources/app_icon.ico';
const pngPath = 'assets/icon/make4k.png';

void main() {
  File(icoPath).writeAsBytesSync(buildIco());
  Directory('assets/icon').createSync(recursive: true);
  File(pngPath).writeAsBytesSync(img.encodePng(drawIcon(256)));
  stdout.writeln('Wrote $icoPath and $pngPath');
}

/// The .ico file: PNG for 256 px, classic 32-bit bitmaps for the rest (the
/// form every Windows tool, including the resource compiler and Inno Setup,
/// reads).
Uint8List buildIco() {
  final entries = [for (final s in iconSizes) s == 256 ? img.encodePng(drawIcon(s)) : _dib(drawIcon(s))];
  final out = BytesBuilder();
  final header = ByteData(6 + 16 * entries.length);
  header.setUint16(2, 1, Endian.little); // type: icon
  header.setUint16(4, entries.length, Endian.little);
  var offset = header.lengthInBytes;
  for (var i = 0; i < entries.length; i++) {
    final s = iconSizes[i];
    final e = 6 + 16 * i;
    header.setUint8(e, s >= 256 ? 0 : s); // 0 means 256
    header.setUint8(e + 1, s >= 256 ? 0 : s);
    header.setUint16(e + 4, 1, Endian.little); // planes
    header.setUint16(e + 6, 32, Endian.little); // bits per pixel
    header.setUint32(e + 8, entries[i].length, Endian.little);
    header.setUint32(e + 12, offset, Endian.little);
    offset += entries[i].length;
  }
  out.add(header.buffer.asUint8List());
  for (final e in entries) {
    out.add(e);
  }
  return out.toBytes();
}

/// One icon image as a BITMAPINFOHEADER + BGRA rows (bottom-up) + AND mask.
Uint8List _dib(img.Image image) {
  final w = image.width, h = image.height;
  final maskRow = ((w + 31) ~/ 32) * 4;
  final data = ByteData(40 + w * h * 4 + maskRow * h);
  data.setUint32(0, 40, Endian.little);
  data.setInt32(4, w, Endian.little);
  data.setInt32(8, h * 2, Endian.little); // colour + mask
  data.setUint16(12, 1, Endian.little);
  data.setUint16(14, 32, Endian.little);
  data.setUint32(20, w * h * 4 + maskRow * h, Endian.little);
  var o = 40;
  for (var y = h - 1; y >= 0; y--) {
    for (var x = 0; x < w; x++) {
      final p = image.getPixel(x, y);
      data.setUint8(o++, p.b.toInt());
      data.setUint8(o++, p.g.toInt());
      data.setUint8(o++, p.r.toInt());
      data.setUint8(o++, p.a.toInt());
    }
  }
  // AND mask: 1 where fully transparent.
  for (var y = h - 1; y >= 0; y--) {
    for (var x = 0; x < w; x++) {
      if (image.getPixel(x, y).a == 0) {
        final i = o + x ~/ 8;
        data.setUint8(i, data.getUint8(i) | (0x80 >> (x % 8)));
      }
    }
    o += maskRow;
  }
  return data.buffer.asUint8List();
}

// --- Drawing -----------------------------------------------------------------
// Shapes are described on a 256 x 256 canvas and sampled 8 x 8 times per
// pixel, so every size is drawn directly (no blurry downscaling).

const _from = (0x43, 0x38, 0xCA); // indigo
const _to = (0x7C, 0x3A, 0xED); // violet

img.Image drawIcon(int size) {
  final small = size <= 32;
  // Small sizes: the square fills the icon and the letters grow.
  final margin = small ? 0.0 : 10.0;
  final radius = small ? 40.0 : 52.0;
  final glyphScale = small ? 1.18 : 1.0;
  final frame = size >= 48;

  const n = 8;
  final out = img.Image(width: size, height: size, numChannels: 4);
  final unit = 256 / size;
  for (var py = 0; py < size; py++) {
    for (var px = 0; px < size; px++) {
      var a = 0.0, r = 0.0, g = 0.0, b = 0.0;
      for (var sy = 0; sy < n; sy++) {
        for (var sx = 0; sx < n; sx++) {
          final x = (px + (sx + 0.5) / n) * unit;
          final y = (py + (sy + 0.5) / n) * unit;
          if (!_inRoundedSquare(x, y, margin, radius)) continue;
          // Letters are drawn around the centre, scaled for small sizes.
          final gx = 128 + (x - 128) / glyphScale, gy = 128 + (y - 128) / glyphScale;
          final white = _inGlyphs(gx, gy) || (frame && _inFrame(x, y));
          final t = ((x + y) / 512).clamp(0.0, 1.0);
          a += 1;
          r += white ? 255 : _lerp(_from.$1, _to.$1, t);
          g += white ? 255 : _lerp(_from.$2, _to.$2, t);
          b += white ? 255 : _lerp(_from.$3, _to.$3, t);
        }
      }
      if (a == 0) continue;
      out.setPixelRgba(px, py, (r / a).round(), (g / a).round(), (b / a).round(), (a / (n * n) * 255).round());
    }
  }
  return out;
}

double _lerp(int a, int b, double t) => a + (b - a) * t;

bool _inRoundedSquare(double x, double y, double margin, double radius) {
  final lo = margin, hi = 256 - margin;
  if (x < lo || x > hi || y < lo || y > hi) return false;
  final cx = x.clamp(lo + radius, hi - radius), cy = y.clamp(lo + radius, hi - radius);
  final dx = x - cx, dy = y - cy;
  return dx * dx + dy * dy <= radius * radius;
}

bool _rect(double x, double y, double l, double t, double r, double b) => x >= l && x <= r && y >= t && y <= b;

/// Inside a stroke of half-width [w] from (ax, ay) to (bx, by), flat ends.
bool _stroke(double x, double y, double ax, double ay, double bx, double by, double w) {
  final vx = bx - ax, vy = by - ay;
  final len2 = vx * vx + vy * vy;
  final t = ((x - ax) * vx + (y - ay) * vy) / len2;
  if (t < 0 || t > 1) return false;
  final dx = x - (ax + t * vx), dy = y - (ay + t * vy);
  return dx * dx + dy * dy <= w * w;
}

// Letters: cap height from y 70 to 186, strokes 30 wide.
const _top = 70.0, _bottom = 186.0, _w = 15.0;

bool _inGlyphs(double x, double y) {
  if (y < _top || y > _bottom) return false;
  // "4": upright, crossbar, and a diagonal from the top of the upright.
  final four =
      _rect(x, y, 98, _top, 128, _bottom) ||
      _rect(x, y, 36, 136, 144, 164) ||
      (_stroke(x, y, 118, _top - 6, 44, 152, _w) && x >= 36 && y <= 164);
  // "K": upright and two arms meeting at its middle.
  final k =
      _rect(x, y, 156, _top, 186, _bottom) ||
      (_stroke(x, y, 168, 138, 230, _top - 10, _w) && x <= 226) ||
      (_stroke(x, y, 180, 118, 236, _bottom + 12, _w) && x <= 228);
  return four || k;
}

/// Four corner marks, like a camera frame around the picture.
bool _inFrame(double x, double y) {
  const lo = 34.0, hi = 222.0, len = 30.0, t = 10.0;
  bool corner(double cx, double cy, double sx, double sy) {
    final dx = (x - cx) * sx, dy = (y - cy) * sy; // distance into the icon
    return (dx >= 0 && dx <= len && dy >= 0 && dy <= t) || (dx >= 0 && dx <= t && dy >= 0 && dy <= len);
  }

  return corner(lo, lo, 1, 1) || corner(hi, lo, -1, 1) || corner(lo, hi, 1, -1) || corner(hi, hi, -1, -1);
}
