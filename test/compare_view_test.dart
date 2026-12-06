import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:make4k/compare/compare_images.dart';
import 'package:make4k/compare/compare_transform.dart';
import 'package:make4k/compare/compare_view.dart';
import 'package:make4k/pipeline/upscale_plan.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;
  late String originalPath, resultPath;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('make4k_compare_');
    originalPath = p.join(tmp.path, 'photo.png');
    resultPath = p.join(tmp.path, 'photo_4K.png');
    File(originalPath).writeAsBytesSync(img.encodePng(img.Image(width: 96, height: 54)));
    File(resultPath).writeAsBytesSync(img.encodePng(img.Image(width: 3840, height: 2160)));
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  /// Fake loader: test images of the given sizes, without reading the files.
  Future<CompareLoader> fakeLoader(WidgetTester tester, {int width = 3840, int height = 2160}) async {
    final images = (await tester.runAsync(() async {
      final o = await createTestImage(width: 96, height: 54, cache: false);
      final r = await createTestImage(width: width, height: height, cache: false);
      return (o, r);
    }))!;
    return (_, _) async => (
      original: (image: images.$1, sourceWidth: 96, sourceHeight: 54),
      result: (image: images.$2, sourceWidth: width, sourceHeight: height),
    );
  }

  /// A home screen with a button that opens the compare view.
  Future<void> pumpHost(
    WidgetTester tester, {
    CompareLoader? loader,
    Size size = const Size(1100, 800),
    double dpr = 1,
    Brightness brightness = Brightness.light,
    String? result,
  }) async {
    tester.view
      ..physicalSize = size * dpr
      ..devicePixelRatio = dpr;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(colorSchemeSeed: Colors.indigo, brightness: brightness),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) =>
                        CompareView(originalPath: originalPath, resultPath: result ?? resultPath, loader: loader),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  ComparePainter painter(WidgetTester tester) =>
      tester
              .widget<CustomPaint>(find.byWidgetPredicate((w) => w is CustomPaint && w.painter is ComparePainter))
              .painter!
          as ComparePainter;

  String zoomText(WidgetTester tester) => tester.widget<Text>(find.byKey(const ValueKey('zoom-level'))).data!;

  /// The image area: below the app bar.
  Rect viewArea(WidgetTester tester) =>
      tester.getRect(find.byWidgetPredicate((w) => w is CustomPaint && w.painter is ComparePainter));

  testWidgets('opens fitted with both labels, and Esc closes it', (tester) async {
    await pumpHost(tester, loader: await fakeLoader(tester));

    expect(find.text('Compare · photo.png'), findsOneWidget);
    expect(find.textContaining('Original'), findsOneWidget);
    expect(find.textContaining('96 × 54'), findsOneWidget);
    expect(find.textContaining('3840 × 2160'), findsOneWidget);
    final area = viewArea(tester);
    final fit = CompareTransform.fitScale(const Size(3840, 2160), area.size);
    expect(painter(tester).transform.scale, closeTo(fit, 1e-9));
    expect(zoomText(tester), '${(fit * 100).round()}%');
    expect(painter(tester).dividerX, closeTo(area.width / 2, 1e-9));

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(CompareView), findsNothing);
    expect(find.text('open'), findsOneWidget);
  });

  testWidgets('the close button closes it', (tester) async {
    await pumpHost(tester, loader: await fakeLoader(tester));
    await tester.tap(find.byTooltip('Close (Esc)'));
    await tester.pumpAndSettle();
    expect(find.byType(CompareView), findsNothing);
  });

  testWidgets("the main window's snack bar doesn't cover the view", (tester) async {
    await pumpHost(tester, loader: await fakeLoader(tester));
    final area = viewArea(tester);
    // As after a run: a message with an action, which stays until dismissed.
    tester
        .state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger).first)
        .showSnackBar(
          SnackBar(
            content: const Text('1 image saved as 4K'),
            action: SnackBarAction(label: 'Show', onPressed: () {}),
          ),
        );
    await tester.pumpAndSettle();
    expect(find.text('1 image saved as 4K'), findsNothing);
    expect(viewArea(tester), area);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('1 image saved as 4K'), findsOneWidget, reason: 'still there on the main window');
  });

  testWidgets('dragging near the divider moves it; elsewhere it pans', (tester) async {
    await pumpHost(tester, loader: await fakeLoader(tester));
    final area = viewArea(tester);
    final handle = Offset(area.left + area.width / 2, area.center.dy);

    await tester.dragFrom(handle + const Offset(6, 0), const Offset(-200, 0));
    await tester.pump();
    expect(painter(tester).dividerX, closeTo(area.width / 2 + 6 - 200, 1));
    final fitted = painter(tester).transform;
    expect(fitted.scale, closeTo(CompareTransform.fitScale(const Size(3840, 2160), area.size), 1e-9));

    // Dragging the divider past the edge stops at the edge.
    await tester.dragFrom(Offset(area.left + area.width / 2 - 194, area.center.dy), const Offset(-2000, 0));
    await tester.pump();
    expect(painter(tester).dividerX, 0);

    // At 100% a drag away from the divider pans the image, not the divider.
    await tester.tap(find.text('100%'));
    await tester.pump();
    final before = painter(tester).transform;
    await tester.dragFrom(area.center + const Offset(100, 0), const Offset(-120, -80));
    await tester.pump();
    final after = painter(tester).transform;
    expect(painter(tester).dividerX, 0);
    expect(after.scale, before.scale);
    expect(after.offset.dx, closeTo(before.offset.dx - 120, 1));
    expect(after.offset.dy, closeTo(before.offset.dy - 80, 1));
    await tester.pump(const Duration(seconds: 1)); // let the double-click timer expire
  });

  testWidgets('Fit and 100% buttons and keys, with a high-DPI screen', (tester) async {
    await pumpHost(tester, loader: await fakeLoader(tester), dpr: 1.5);
    final area = viewArea(tester);
    final fit = CompareTransform.fitScale(const Size(3840, 2160), area.size);

    await tester.tap(find.text('100%'));
    await tester.pump();
    expect(painter(tester).transform.scale, closeTo(1 / 1.5, 1e-9));
    expect(zoomText(tester), '100%');
    // The image centre stays in the centre.
    final centre = painter(tester).transform.toImage(area.size.center(Offset.zero));
    expect(centre.dx, closeTo(1920, 1));
    expect(centre.dy, closeTo(1080, 1));

    await tester.tap(find.text('Fit'));
    await tester.pump();
    expect(painter(tester).transform.scale, closeTo(fit, 1e-9));

    await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
    await tester.pump();
    expect(zoomText(tester), '100%');
    await tester.sendKeyEvent(LogicalKeyboardKey.equal); // "+" without shift
    await tester.pump();
    expect(zoomText(tester), '150%');
    await tester.sendKeyEvent(LogicalKeyboardKey.minus);
    await tester.sendKeyEvent(LogicalKeyboardKey.minus);
    await tester.pump();
    expect(painter(tester).transform.scale, closeTo(1 / 1.5 / 1.5, 1e-9));
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.pump();
    expect(painter(tester).transform.scale, closeTo(fit, 1e-9));
  });

  testWidgets('double-click toggles 100% at the clicked point and back to Fit', (tester) async {
    await pumpHost(tester, loader: await fakeLoader(tester));
    final area = viewArea(tester);
    final spot = area.topLeft + const Offset(200, 150);
    final imagePoint = painter(tester).transform.toImage(spot - area.topLeft);

    await tester.tapAt(spot);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(spot);
    await tester.pumpAndSettle();
    expect(zoomText(tester), '100%');
    final under = painter(tester).transform.toImage(spot - area.topLeft);
    expect(under.dx, closeTo(imagePoint.dx, 1));
    expect(under.dy, closeTo(imagePoint.dy, 1));

    await tester.tapAt(spot);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(spot);
    await tester.pumpAndSettle();
    expect(
      painter(tester).transform.scale,
      closeTo(CompareTransform.fitScale(const Size(3840, 2160), area.size), 1e-9),
    );
  });

  testWidgets('the mouse wheel zooms around the cursor', (tester) async {
    await pumpHost(tester, loader: await fakeLoader(tester));
    final area = viewArea(tester);
    final cursor = area.topLeft + const Offset(300, 200);
    final before = painter(tester).transform;
    final spot = before.toImage(cursor - area.topLeft);

    final mouse = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(mouse.hover(cursor));
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, -300))); // 3 notches up
    await tester.pump();

    final after = painter(tester).transform;
    expect(after.scale, closeTo(before.scale * 1.25 * 1.25 * 1.25, 1e-9));
    final still = after.toImage(cursor - area.topLeft);
    expect(still.dx, closeTo(spot.dx, 1e-6));
    expect(still.dy, closeTo(spot.dy, 1e-6));
  });

  testWidgets('a missing 4K file shows a message instead of crashing', (tester) async {
    var loads = 0;
    await pumpHost(
      tester,
      result: p.join(tmp.path, 'gone_4K.png'),
      loader: (_, _) {
        loads++;
        throw StateError('should not load');
      },
    );
    expect(loads, 0);
    expect(find.text("Can't compare this image"), findsOneWidget);
    expect(find.textContaining('may have been moved or deleted'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(find.byType(CompareView), findsNothing);
  });

  testWidgets('an unreadable image shows a message', (tester) async {
    await pumpHost(tester, loader: (_, _) async => throw const FormatException('bad'));
    expect(find.text("Couldn't open the images to compare them."), findsOneWidget);
  });

  for (final brightness in Brightness.values) {
    for (final size in const [Size(1100, 800), Size(800, 600)]) {
      testWidgets('lays out at ${size.width.toInt()}x${size.height.toInt()} (${brightness.name})', (tester) async {
        await pumpHost(tester, loader: await fakeLoader(tester), size: size, brightness: brightness);
        await tester.tap(find.text('100%'));
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byKey(const ValueKey('divider-handle')), findsOneWidget);
      });
    }
  }

  group('loadCompareImages (real decoding)', () {
    test('decodes both; an EXIF-rotated photo comes out upright', () async {
      final photo = img.Image(width: 40, height: 20)..exif.imageIfd.orientation = 6;
      final rotated = p.join(tmp.path, 'rotated.jpg');
      File(rotated).writeAsBytesSync(img.encodeJpg(photo));

      final images = await loadCompareImages(rotated, resultPath);
      expect((images.result.image.width, images.result.image.height), (3840, 2160));
      expect((images.original.image.width, images.original.image.height), (20, 40));
      expect((images.original.sourceWidth, images.original.sourceHeight), (20, 40));
      images.original.image.dispose();
      images.result.image.dispose();
    });

    test('an original larger than the result is decoded at the result size', () async {
      final big = p.join(tmp.path, 'big.png');
      File(big).writeAsBytesSync(img.encodePng(img.Image(width: 400, height: 300)));
      final small = p.join(tmp.path, 'small_4K.png');
      File(small).writeAsBytesSync(img.encodePng(img.Image(width: 200, height: 150)));

      final images = await loadCompareImages(big, small);
      expect((images.original.image.width, images.original.image.height), (200, 150));
      expect((images.original.sourceWidth, images.original.sourceHeight), (400, 300));
      images.original.image.dispose();
      images.result.image.dispose();
    });

    test('with Fill, a large original keeps the pixels its kept part is shown with', () async {
      // An 800 x 800 original filled into 16:9: its middle 800 x 450 covers
      // the whole 384 x 216 result, so it is decoded at 384 x 384 (not
      // squeezed into 216 x 216 and then enlarged, which looked soft).
      final big = p.join(tmp.path, 'square.png');
      File(big).writeAsBytesSync(img.encodePng(img.Image(width: 800, height: 800)));
      final small = p.join(tmp.path, 'square_4K.png');
      File(small).writeAsBytesSync(img.encodePng(img.Image(width: 384, height: 216)));

      final shape = planShape(800, 800, OutputShape.fill);
      final images = await loadCompareImages(big, small, shape: shape);
      expect((images.original.image.width, images.original.image.height), (384, 384));
      images.original.image.dispose();
      images.result.image.dispose();

      // Without a shape (older results), as before: no larger than the result.
      final plain = await loadCompareImages(big, small);
      expect((plain.original.image.width, plain.original.image.height), (216, 216));
      plain.original.image.dispose();
      plain.result.image.dispose();
    });

    test('a 32-bit BMP whose fourth byte is always 0 shows opaque, as the pipeline treats it', () async {
      final bmp = p.join(tmp.path, 'zero_alpha.bmp');
      final image = img.Image(width: 8, height: 8, numChannels: 4)..clear(img.ColorRgba8(200, 20, 30, 0));
      File(bmp).writeAsBytesSync(img.encodeBmp(image));

      final images = await loadCompareImages(bmp, resultPath);
      final pixels = (await images.original.image.toByteData())!;
      expect([for (var i = 0; i < 4; i++) pixels.getUint8(i)], [200, 20, 30, 255]);
      images.original.image.dispose();
      images.result.image.dispose();
    });

    test('a half-transparent BMP keeps its colours', () async {
      final bmp = p.join(tmp.path, 'half.bmp');
      final image = img.Image(width: 8, height: 8, numChannels: 4)..clear(img.ColorRgba8(200, 20, 30, 128));
      File(bmp).writeAsBytesSync(img.encodeBmp(image));

      final images = await loadCompareImages(bmp, resultPath);
      final pixels = (await images.original.image.toByteData(format: ui.ImageByteFormat.rawStraightRgba))!;
      final got = [for (var i = 0; i < 4; i++) pixels.getUint8(i)];
      for (final (i, want) in [200, 20, 30, 128].indexed) {
        expect(got[i], closeTo(want, 2), reason: 'channel $i of $got');
      }
      images.original.image.dispose();
      images.result.image.dispose();
    });

    test('a damaged file throws', () async {
      final bad = p.join(tmp.path, 'bad.png');
      File(bad).writeAsStringSync('not an image');
      await expectLater(loadCompareImages(originalPath, bad), throwsA(anything));
    });
  });
  group('output shapes (S2.2): the original is drawn where it lies in the result', () {
    /// A [w] x [h] image: [top] colour above the middle, [bottom] below.
    Future<ui.Image> solid(int w, int h, Color top, Color bottom) {
      final recorder = ui.PictureRecorder();
      Canvas(recorder)
        ..drawRect(Rect.fromLTWH(0, 0, w.toDouble(), h / 2), Paint()..color = top)
        ..drawRect(Rect.fromLTWH(0, h / 2, w.toDouble(), h / 2), Paint()..color = bottom);
      return recorder.endRecording().toImage(w, h);
    }

    /// Paints [painter] at 384 x 216 and returns the colour at each point.
    Future<List<Color>> colours(ComparePainter painter, List<Offset> points) async {
      final recorder = ui.PictureRecorder();
      painter.paint(Canvas(recorder), const Size(384, 216));
      final shot = await recorder.endRecording().toImage(384, 216);
      final bytes = (await shot.toByteData())!;
      shot.dispose();
      return [
        for (final pt in points)
          () {
            final i = (pt.dy.toInt() * 384 + pt.dx.toInt()) * 4;
            return Color.fromARGB(255, bytes.getUint8(i), bytes.getUint8(i + 1), bytes.getUint8(i + 2));
          }(),
      ];
    }

    const red = Color(0xFFFF0000), green = Color(0xFF00FF00), blue = Color(0xFF0000FF);

    testWidgets("Fit: the original in the middle, the result's bars around it", (tester) async {
      await tester.runAsync(() async {
        final original = await solid(40, 30, red, red);
        final result = await solid(384, 216, blue, blue);
        // 4:3 in 3840 x 2160: the image is at 480..3360, here 48..336.
        final painter = ComparePainter(
          original: original,
          result: result,
          transform: const CompareTransform(scale: 1, offset: Offset.zero),
          dividerX: 384, // all original
          devicePixelRatio: 1,
          shape: planShape(40, 30, OutputShape.fit),
        );
        final c = await colours(painter, const [Offset(20, 100), Offset(60, 100), Offset(192, 10), Offset(360, 200)]);
        expect(c, [blue, red, red, blue]);
      });
    });

    testWidgets('Fill: only the kept part of the original, stretched to the frame', (tester) async {
      await tester.runAsync(() async {
        // 40x40, red top half, green bottom half. Fill keeps rows 9..31, so
        // the edge stays in the middle and both colours reach the frame's edges.
        final original = await solid(40, 40, red, green);
        final result = await solid(384, 216, blue, blue);
        final painter = ComparePainter(
          original: original,
          result: result,
          transform: const CompareTransform(scale: 1, offset: Offset.zero),
          dividerX: 384,
          devicePixelRatio: 1,
          shape: planShape(40, 40, OutputShape.fill),
        );
        final c = await colours(painter, const [
          Offset(5, 2),
          Offset(380, 2),
          Offset(192, 90),
          Offset(192, 126),
          Offset(5, 213),
        ]);
        expect(c, [red, red, red, green, green]);
      });
    });
  });
}
