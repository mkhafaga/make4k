import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:make4k/compare/compare_transform.dart';

void main() {
  const image = Size(3840, 2160);
  const view = Size(1100, 700);

  test('fit shows the whole image, centred', () {
    final t = CompareTransform.fit(image, view);
    expect(t.scale, closeTo(1100 / 3840, 1e-12)); // width is the tighter side
    final r = t.imageRect(image);
    expect(r.left, closeTo(0, 1e-9));
    expect(r.right, closeTo(1100, 1e-9));
    expect(r.center.dy, closeTo(350, 1e-9));
  });

  test('fit uses the tighter side for tall images', () {
    expect(CompareTransform.fitScale(const Size(2160, 3840), view), closeTo(700 / 3840, 1e-12));
  });

  test('100% means one image pixel per physical pixel', () {
    expect(CompareTransform.actualPixelsScale(1), 1);
    expect(CompareTransform.actualPixelsScale(1.5), closeTo(2 / 3, 1e-12));
    expect(const CompareTransform(scale: 2 / 3, offset: Offset.zero).zoom(1.5), closeTo(1, 1e-12));
    expect(const CompareTransform(scale: 0.25, offset: Offset.zero).zoom(2), 0.5);
  });

  test('zoomAround keeps the image point under the focal point', () {
    const t = CompareTransform(scale: 0.3, offset: Offset(10, 20));
    const focal = Offset(400, 300);
    final before = t.toImage(focal);
    final z = t.zoomAround(focal, 1.7);
    expect(z.scale, 1.7);
    expect(z.toImage(focal).dx, closeTo(before.dx, 1e-9));
    expect(z.toImage(focal).dy, closeTo(before.dy, 1e-9));
  });

  test('clamped centres a small image and stops a large one at its edges', () {
    // Smaller than the view on both axes: centred whatever the offset.
    final small = const CompareTransform(scale: 0.1, offset: Offset(-500, 900)).clamped(image, view);
    expect(small.offset, Offset((1100 - 384) / 2, (700 - 216) / 2));

    // Larger: can't pull the left/top edge inside the view...
    final big = const CompareTransform(scale: 1, offset: Offset(50, 40)).clamped(image, view);
    expect(big.offset, Offset.zero);
    // ...nor the right/bottom edge.
    final far = const CompareTransform(scale: 1, offset: Offset(-9000, -9000)).clamped(image, view);
    expect(far.offset, const Offset(1100 - 3840, 700 - 2160));
  });

  test('clampScale allows Fit down to 100% for small images, up to 1600%', () {
    final fit = CompareTransform.fitScale(image, view);
    expect(CompareTransform.clampScale(0.01, image, view, 1), fit);
    expect(CompareTransform.clampScale(100, image, view, 1), 16);
    expect(CompareTransform.clampScale(100, image, view, 2), 8);
    // An image smaller than the view: can't shrink below 100%.
    const tiny = Size(200, 100);
    expect(CompareTransform.clampScale(0.01, tiny, view, 1), 1);
  });

  test('zoomBy zooms around the focal point and stays on screen', () {
    final fit = CompareTransform.fit(image, view);
    const focal = Offset(800, 350);
    final before = fit.toImage(focal);
    final z = fit.zoomBy(2, focal, image, view, 1);
    expect(z.scale, closeTo(fit.scale * 2, 1e-12));
    expect(z.toImage(focal).dx, closeTo(before.dx, 1e-9));
    // Zooming out past Fit stops at Fit.
    expect(z.zoomBy(0.01, focal, image, view, 1), fit);
  });

  test('snappedOffset rounds to physical pixels', () {
    const t = CompareTransform(scale: 1, offset: Offset(10.3, 7.8));
    expect(t.snappedOffset(1), const Offset(10, 8));
    expect(t.snappedOffset(2), const Offset(10.5, 8));
  });
}
