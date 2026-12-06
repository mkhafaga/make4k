// Output shapes (S2.2) end to end on the real engine: sizes, where the image
// lands, the blurred bars, transparency and face restoration. Skipped without
// the engine or a Vulkan GPU (for example on CI runners).
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:make4k/engine/engine_service.dart';
import 'package:make4k/pipeline/upscale_pipeline.dart';
import 'package:make4k/pipeline/upscale_plan.dart';
import 'package:path/path.dart' as p;

Future<void> main() async {
  final engine = EngineService(engineDir: p.join(Directory.current.path, 'engine'));
  final status = await engine.probe();
  final skip = !engine.isInstalled
      ? 'engine not downloaded (run tools/fetch_engine.ps1)'
      : !status.ready
      ? 'no Vulkan GPU on this machine'
      : false;
  final pipeline = UpscalePipeline(engine);

  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('make4k_shape_run_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  /// A test picture: smooth colour gradients with a few large shapes, so the
  /// AI result can be compared with it after scaling back down.
  img.Image picture(int w, int h, {bool alpha = false}) {
    final image = img.Image(width: w, height: h, numChannels: alpha ? 4 : 3);
    for (final px in image) {
      px
        ..r = 40 + 200 * px.x ~/ w
        ..g = 40 + 200 * px.y ~/ h
        ..b = 120
        ..a = 255;
    }
    img.fillCircle(image, x: w ~/ 2, y: h ~/ 2, radius: math.min(w, h) ~/ 5, color: img.ColorRgba8(250, 250, 250, 255));
    img.fillRect(image, x1: w ~/ 8, y1: h ~/ 8, x2: w ~/ 4, y2: h ~/ 4, color: img.ColorRgba8(20, 20, 20, 255));
    return image;
  }

  String save(String name, img.Image image) {
    final file = p.join(tmp.path, name);
    File(file).writeAsBytesSync(name.endsWith('.png') ? img.encodePng(image) : img.encodeJpg(image, quality: 95));
    return file;
  }

  img.Image load(String file) => img.decodeImage(File(file).readAsBytesSync())!;

  /// Mean difference per channel (0-255) between [a] and [b], same size.
  double meanDiff(img.Image a, img.Image b) {
    var sum = 0.0;
    for (var y = 0; y < a.height; y++) {
      for (var x = 0; x < a.width; x++) {
        final pa = a.getPixel(x, y), pb = b.getPixel(x, y);
        sum += (pa.r - pb.r).abs() + (pa.g - pb.g).abs() + (pa.b - pb.b).abs();
      }
    }
    return sum / (a.width * a.height * 3);
  }

  /// [region] of [out], scaled down to [w] x [h].
  img.Image shrink(img.Image out, PixelRect region, int w, int h) => img.copyResize(
    img.copyCrop(out, x: region.left, y: region.top, width: region.width, height: region.height),
    width: w,
    height: h,
    interpolation: img.Interpolation.average,
  );

  Future<UpscaleResult> run(String file, OutputOptions output, {bool detailBoost = false}) => pipeline.run(
    file,
    model: UpscaleModel.photo,
    gpuId: status.selected!.id,
    detailBoost: detailBoost,
    output: output,
  );

  const t = Timeout(Duration(minutes: 3));

  test(
    'Fit: the image in the middle matches the original, the bars are blurred and darker',
    () async {
      final source = picture(800, 600);
      final r = await run(save('fit.png', source), const OutputOptions(shape: OutputShape.fit), detailBoost: true);
      // Shown 2880 px wide, so one pass is enough (Long side would use two).
      expect(r.aiPasses, 1);
      expect((r.width, r.height), (3840, 2160));
      final out = load(r.outputPath);
      expect((out.width, out.height), (3840, 2160));

      final placed = planShapeFor(800, 600, const OutputOptions(shape: OutputShape.fit)).image;
      expect(placed, (left: 480, top: 0, width: 2880, height: 2160));
      expect(r.shape?.image, placed, reason: 'for the compare view');
      expect(meanDiff(shrink(out, placed, 800, 600), source), lessThan(6));

      // The bars: smooth (no edges from the shapes) and darker than the
      // image next to them.
      for (final x in [60, 240, 3600, 3780]) {
        var biggestStep = 0.0;
        for (var y = 1; y < 2160; y++) {
          final step = (img.getLuminance(out.getPixel(x, y)) - img.getLuminance(out.getPixel(x, y - 1))).abs();
          biggestStep = math.max(biggestStep, step.toDouble());
        }
        expect(biggestStep, lessThan(8), reason: 'column $x');
      }
      for (final y in [300, 1080, 1800]) {
        expect(
          img.getLuminance(out.getPixel(470, y)),
          lessThan(img.getLuminance(out.getPixel(490, y)) * 0.85),
          reason: 'row $y',
        );
      }
    },
    skip: skip,
    timeout: t,
  );

  test(
    'Fill: the centre slice at 3840x2160, saved as asked (JPEG, chosen folder, never overwriting)',
    () async {
      final source = picture(1200, 900);
      final folder = Directory(p.join(tmp.path, 'out'))..createSync();
      final options = OutputOptions(shape: OutputShape.fill, format: OutputFormat.jpeg, folder: folder.path);
      final src = save('fill.png', source);
      final r = await run(src, options);
      // Only 1200x675 is kept, shown 3840 wide: one pass.
      expect(r.aiPasses, 1);
      expect(r.outputPath, p.join(folder.path, 'fill_4K.jpg'));
      final out = load(r.outputPath);
      expect((out.width, out.height), (3840, 2160));
      final slice = img.copyCrop(source, x: 0, y: 112, width: 1200, height: 675);
      expect(meanDiff(shrink(out, (left: 0, top: 0, width: 3840, height: 2160), 1200, 675), slice), lessThan(6));

      final again = await run(src, options);
      expect(again.outputPath, p.join(folder.path, 'fill_4K (2).jpg'));
    },
    skip: skip,
    timeout: t,
  );

  test(
    'portrait images: upright 2160x3840 with swapping, a landscape slice without',
    () async {
      final source = picture(540, 960);
      final src = save('tall.jpg', source);
      final upright = await run(src, const OutputOptions(shape: OutputShape.fit));
      expect((upright.width, upright.height, upright.aiPasses), (2160, 3840, 1));
      expect(
        meanDiff(shrink(load(upright.outputPath), (left: 0, top: 0, width: 2160, height: 3840), 540, 960), source),
        lessThan(8),
      );

      final slice = await run(src, const OutputOptions(shape: OutputShape.fill, swapPortrait: false));
      expect((slice.width, slice.height, slice.aiPasses), (3840, 2160, 2));
      final out = load(slice.outputPath);
      expect((out.width, out.height), (3840, 2160));
      final middle = img.copyCrop(source, x: 0, y: 328, width: 540, height: 304);
      expect(meanDiff(shrink(out, (left: 0, top: 0, width: 3840, height: 2160), 540, 304), middle), lessThan(8));
    },
    skip: skip,
    timeout: t,
  );

  test(
    'Fit with transparency: transparent bars instead of a blurred copy',
    () async {
      final source = picture(600, 600, alpha: true);
      for (final px in source) {
        if (px.y < 60) px.a = 0;
      }
      final r = await run(
        save('logo.png', source),
        const OutputOptions(shape: OutputShape.fit, format: OutputFormat.jpeg),
      );
      expect(p.extension(r.outputPath), '.png', reason: 'transparency is always saved as PNG');
      final out = load(r.outputPath);
      expect((out.width, out.height, out.numChannels), (3840, 2160, 4));
      expect(out.getPixel(100, 1080).a, 0);
      expect(out.getPixel(3700, 1080).a, 0);
      expect(out.getPixel(1920, 100).a, 0); // the image's own transparent top
      expect(out.getPixel(1920, 1080).a, 255);
      expect(out.getPixel(1920, 1080).r, greaterThan(230)); // the white circle, centred
    },
    skip: skip,
    timeout: t,
  );

  test(
    'Restore faces with Fill: the restored face lands on the face',
    () async {
      final built = EngineService(engineDir: p.join('build', 'windows', 'x64', 'runner', 'Release', 'engine'));
      if (!built.facesInstalled) {
        markTestSkipped('app not built');
        return;
      }
      // Public-domain NASA portrait, 200x250; the face is at about 107,48
      // (33x43). Fill with swapping keeps x 29..169 and shows it 2160 wide.
      final src = p.join(tmp.path, 'portrait.jpg');
      File('test/fixtures/portrait_small.jpg').copySync(src);
      final faces = UpscalePipeline(built);
      const options = OutputOptions(shape: OutputShape.fill);
      Future<UpscaleResult> go(bool restore) => faces.run(
        src,
        model: UpscaleModel.photo,
        gpuId: status.selected!.id,
        detailBoost: false,
        restoreFaces: restore,
        output: options,
      );
      final plain = await go(false);
      final restored = await go(true);
      expect(restored.faceError, isNull);
      expect(restored.facesRestored, 1);
      expect((restored.width, restored.height), (2160, 3840));

      final a = load(plain.outputPath), b = load(restored.outputPath);
      final scale = 2160 / 141;
      final box = (
        left: ((107 - 29) * scale).round(),
        top: (48 * scale).round(),
        width: (33 * scale).round(),
        height: (43 * scale).round(),
      );
      // Where the two results differ: centred on the face box, and much more
      // inside it than elsewhere.
      var inside = 0.0, outside = 0.0, nIn = 0, nOut = 0, total = 0.0, cx = 0.0, cy = 0.0;
      for (var y = 0; y < 3840; y += 4) {
        for (var x = 0; x < 2160; x += 4) {
          final d = (img.getLuminance(a.getPixel(x, y)) - img.getLuminance(b.getPixel(x, y))).abs().toDouble();
          total += d;
          cx += d * x;
          cy += d * y;
          final inBox = x >= box.left && x < box.left + box.width && y >= box.top && y < box.top + box.height;
          if (inBox) {
            inside += d;
            nIn++;
          } else {
            outside += d;
            nOut++;
          }
        }
      }
      expect(inside / nIn, greaterThan(2), reason: 'the face changed');
      expect(inside / nIn, greaterThan(4 * outside / nOut), reason: 'and little else did');
      final centre = (x: cx / total, y: cy / total);
      expect(
        centre.x,
        inInclusiveRange(box.left, box.left + box.width),
        reason: 'changes centred on the face: $centre',
      );
      expect(centre.y, inInclusiveRange(box.top, box.top + box.height), reason: 'changes centred on the face: $centre');
    },
    skip: skip,
    timeout: t,
  );
}
