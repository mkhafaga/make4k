// Runs the face restoration helper (make4k_faces.exe) on the CPU, so it also
// runs on CI. Needs the app built first (flutter build windows), which puts
// the helper and its models in build/windows/x64/runner/Release/engine/faces.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:make4k/engine/engine_service.dart';
import 'package:path/path.dart' as p;

void main() {
  final engine = EngineService(engineDir: p.join('build', 'windows', 'x64', 'runner', 'Release', 'engine'));
  final skip = engine.facesInstalled ? false : 'app not built (flutter build windows --release)';

  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('make4k_faces_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  /// Writes [image] as PNG and returns its path.
  String png(String name, img.Image image) {
    final f = p.join(tmp.path, name);
    File(f).writeAsBytesSync(img.encodePng(image));
    return f;
  }

  /// Fine detail (Laplacian variance of brightness) inside a box.
  double detail(img.Image i, int x0, int y0, int w, int h) {
    double y(int x, int yy) => img.getLuminance(i.getPixel(x, yy)).toDouble();
    final v = <double>[];
    for (var yy = y0 + 1; yy < y0 + h - 1; yy++) {
      for (var x = x0 + 1; x < x0 + w - 1; x++) {
        v.add(4 * y(x, yy) - y(x - 1, yy) - y(x + 1, yy) - y(x, yy - 1) - y(x, yy + 1));
      }
    }
    final m = v.reduce((a, b) => a + b) / v.length;
    return v.map((e) => (e - m) * (e - m)).reduce((a, b) => a + b) / v.length;
  }

  // Public-domain NASA portrait (S69-31741), shrunk to 200 px wide.
  final portrait = img.decodeJpg(File('test/fixtures/portrait_small.jpg').readAsBytesSync())!;

  test('restores the face in a small portrait and leaves the rest alone', () async {
    final original = png('original.png', portrait);
    final stretched = img.copyResize(portrait, width: 800, interpolation: img.Interpolation.cubic);
    final upscaled = png('upscaled.png', stretched);
    final out = p.join(tmp.path, 'out.png');

    final restored = await engine.restoreFaces(original: original, upscaled: upscaled, output: out, cpu: true);

    expect(restored, 1);
    final result = img.decodePng(File(out).readAsBytesSync())!;
    expect((result.width, result.height), (stretched.width, stretched.height));
    // The face (around 107,48 33×43 in the original) gains real detail; the
    // corners are untouched.
    expect(detail(result, 430, 195, 130, 170), greaterThan(detail(stretched, 430, 195, 130, 170) * 2));
    for (final (x, y) in [(5, 5), (790, 990), (5, 990)]) {
      expect(result.getPixel(x, y), stretched.getPixel(x, y), reason: 'pixel $x,$y');
    }
  }, skip: skip, timeout: const Timeout(Duration(minutes: 3)));

  test('an image without faces comes back unchanged', () async {
    final plain = img.Image(width: 120, height: 90);
    for (final px in plain) {
      px
        ..r = px.x * 2
        ..g = px.y * 2
        ..b = 90;
    }
    final up = img.copyResize(plain, width: 480);
    final out = p.join(tmp.path, 'out.png');

    final restored =
        await engine.restoreFaces(original: png('o.png', plain), upscaled: png('u.png', up), output: out, cpu: true);

    expect(restored, 0);
    final result = img.decodePng(File(out).readAsBytesSync())!;
    for (final (x, y) in [(0, 0), (240, 180), (479, 359)]) {
      expect(result.getPixel(x, y), up.getPixel(x, y));
    }
  }, skip: skip, timeout: const Timeout(Duration(minutes: 3)));

  // Bug #69: landmarks that coincide or aren't numbers skip the face instead
  // of reading outside the image.
  test('the geometry guards pass their self-test', () {
    final exe = p.join(engine.engineDir, 'faces', 'make4k_faces.exe');
    final result = Process.runSync(exe, ['--self-test']);
    expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
    expect(result.stdout, contains('self-test ok'));
  }, skip: skip);

  test('a broken input is reported, not ignored', () async {
    final bad = File(p.join(tmp.path, 'bad.png'))..writeAsStringSync('not an image');
    await expectLater(
      engine.restoreFaces(original: bad.path, upscaled: bad.path, output: p.join(tmp.path, 'x.png'), cpu: true),
      throwsA(isA<EngineException>()),
    );
  }, skip: skip);
}
