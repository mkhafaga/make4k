import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:make4k/pipeline/detail_boost.dart';
import 'package:make4k/pipeline/image_ops.dart';
import 'package:path/path.dart' as p;

/// Fine detail: variance of the Laplacian of brightness.
double detail(img.Image i) {
  double y(int x, int yy) => img.getLuminance(i.getPixel(x, yy)).toDouble();
  final values = <double>[];
  for (var yy = 1; yy < i.height - 1; yy++) {
    for (var x = 1; x < i.width - 1; x++) {
      values.add(4 * y(x, yy) - y(x - 1, yy) - y(x + 1, yy) - y(x, yy - 1) - y(x, yy + 1));
    }
  }
  final mean = values.reduce((a, b) => a + b) / values.length;
  return values.map((v) => (v - mean) * (v - mean)).reduce((a, b) => a + b) / values.length;
}

/// A soft texture, like an AI-upscaled photo: blurred random blobs.
img.Image softTexture(int w, int h, {int blur = 2}) {
  final r = math.Random(7);
  final i = img.Image(width: w, height: h);
  for (final px in i) {
    final v = 90 + r.nextInt(80);
    px
      ..r = v
      ..g = v - 10
      ..b = v - 30;
  }
  return blur == 0 ? i : img.gaussianBlur(i, radius: blur);
}

void main() {
  test('adds fine detail to a soft texture', () {
    final soft = softTexture(200, 150);
    final boosted = applyDetailBoost(soft);
    expect(detail(boosted), greaterThan(detail(soft) * 1.5));
  });

  test('leaves flat areas and faint noise alone', () {
    final r = math.Random(3);
    final flat = img.Image(width: 80, height: 60);
    for (final px in flat) {
      final v = 128 + r.nextInt(2); // ±1 level of noise
      px
        ..r = v
        ..g = v
        ..b = v;
    }
    final boosted = applyDetailBoost(flat);
    for (var y = 0; y < 60; y++) {
      for (var x = 0; x < 80; x++) {
        expect(boosted.getPixel(x, y).r, flat.getPixel(x, y).r, reason: 'pixel $x,$y');
      }
    }
  });

  test('a hard edge gets no strong halo', () {
    final edge = img.Image(width: 60, height: 20);
    for (final px in edge) {
      final v = px.x < 30 ? 40 : 220;
      px
        ..r = v
        ..g = v
        ..b = v;
    }
    final boosted = applyDetailBoost(edge);
    var lo = 255, hi = 0;
    for (var x = 0; x < 60; x++) {
      final v = boosted.getPixel(x, 10).r.toInt();
      lo = math.min(lo, v);
      hi = math.max(hi, v);
    }
    // Overshoot is capped by DetailBoost.limit (18 levels).
    expect(lo, greaterThanOrEqualTo(40 - 18));
    expect(hi, lessThanOrEqualTo(220 + 18));
  });

  test('keeps colours neutral and alpha unchanged', () {
    final soft = softTexture(60, 40);
    final rgba = img.Image(width: 60, height: 40, numChannels: 4);
    for (final px in rgba) {
      final v = soft.getPixel(px.x, px.y).r;
      px
        ..r = v
        ..g = v
        ..b = v
        ..a = (px.x * 4) % 256;
    }
    final boosted = applyDetailBoost(rgba);
    expect(boosted.numChannels, 4);
    for (final px in boosted) {
      expect(px.g, px.r, reason: 'grey stays grey');
      expect(px.b, px.r, reason: 'grey stays grey');
      expect(px.a, (px.x * 4) % 256);
    }
  });

  test('works on palette and 16-bit images', () {
    final pal = img.quantize(softTexture(40, 30), numberOfColors: 32);
    expect(applyDetailBoost(pal).width, 40);
    final deep = softTexture(40, 30).convert(format: img.Format.uint16);
    expect(applyDetailBoost(deep).width, 40);
  });

  test('saveFinal4K applies the boost only when asked', () {
    final tmp = Directory.systemTemp.createTempSync('make4k_boost_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final src = p.join(tmp.path, 'src.png');
    // Stretching 4× makes this texture soft, like a small photo.
    File(src).writeAsBytesSync(img.encodePng(softTexture(960, 540, blur: 0)));

    saveFinal4K(src, p.join(tmp.path, 'plain.png'), jpeg: false);
    final sw = Stopwatch()..start();
    saveFinal4K(src, p.join(tmp.path, 'boost.png'), jpeg: false, detailBoost: true);
    // ignore: avoid_print
    print('4K save with detail boost: ${sw.elapsedMilliseconds} ms');

    img.Image crop(String f) =>
        img.copyCrop(img.decodePng(File(p.join(tmp.path, f)).readAsBytesSync())!, x: 1000, y: 800, width: 300, height: 200);
    expect(detail(crop('boost.png')), greaterThan(detail(crop('plain.png')) * 1.5));
  }, timeout: const Timeout(Duration(minutes: 2)));
}
