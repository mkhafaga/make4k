import 'dart:math' as math;
import 'dart:ui';

/// Where the image sits in the compare view: [scale] logical pixels per image
/// pixel, and [offset], the viewport position of the image's top-left corner.
/// A point p of the image is drawn at `offset + p * scale`.
class CompareTransform {
  const CompareTransform({required this.scale, required this.offset});

  final double scale;
  final Offset offset;

  /// Most zoom allowed, in image pixels per physical pixel (1600%).
  static const maxZoom = 16.0;

  /// Scale that shows the whole image in [viewport].
  static double fitScale(Size image, Size viewport) =>
      math.min(viewport.width / image.width, viewport.height / image.height);

  /// Scale where one image pixel covers one physical screen pixel.
  static double actualPixelsScale(double devicePixelRatio) => 1 / devicePixelRatio;

  /// The whole image, centred.
  factory CompareTransform.fit(Size image, Size viewport) =>
      CompareTransform.centered(image, viewport, fitScale(image, viewport));

  /// [image] at [scale], centred in [viewport].
  factory CompareTransform.centered(Size image, Size viewport, double scale) => CompareTransform(
    scale: scale,
    offset: Offset((viewport.width - image.width * scale) / 2, (viewport.height - image.height * scale) / 2),
  );

  /// Zoom as shown to the user: 1.0 = 100% (image pixel = screen pixel).
  double zoom(double devicePixelRatio) => scale * devicePixelRatio;

  /// The image's rectangle in the viewport.
  Rect imageRect(Size image) => offset & Size(image.width * scale, image.height * scale);

  /// The image point under viewport point [p].
  Offset toImage(Offset p) => (p - offset) / scale;

  /// Changes the scale to [newScale] keeping the image point under [focal]
  /// where it is.
  CompareTransform zoomAround(Offset focal, double newScale) =>
      CompareTransform(scale: newScale, offset: focal - (focal - offset) * (newScale / scale));

  CompareTransform panBy(Offset delta) => CompareTransform(scale: scale, offset: offset + delta);

  /// Smallest and largest scale allowed: down to whole-image-visible (or 100%
  /// for images smaller than the view), up to [maxZoom].
  static double clampScale(double scale, Size image, Size viewport, double devicePixelRatio) {
    final fit = fitScale(image, viewport);
    final actual = actualPixelsScale(devicePixelRatio);
    final min = math.min(fit, actual);
    final max = math.max(fit, actual * maxZoom);
    return scale.clamp(min, max);
  }

  /// Keeps the image on screen: along each axis, an image smaller than the
  /// view is centred, and a larger one can't be dragged past its edges.
  CompareTransform clamped(Size image, Size viewport) {
    double axis(double offset, double content, double view) =>
        content <= view ? (view - content) / 2 : offset.clamp(view - content, 0.0);
    return CompareTransform(
      scale: scale,
      offset: Offset(
        axis(offset.dx, image.width * scale, viewport.width),
        axis(offset.dy, image.height * scale, viewport.height),
      ),
    );
  }

  /// Zooms by [factor] around [focal], within the allowed range, staying on screen.
  CompareTransform zoomBy(double factor, Offset focal, Size image, Size viewport, double devicePixelRatio) {
    final next = clampScale(scale * factor, image, viewport, devicePixelRatio);
    return zoomAround(focal, next).clamped(image, viewport);
  }

  /// [offset] rounded to whole physical pixels, so 100% stays crisp.
  Offset snappedOffset(double devicePixelRatio) => Offset(
    (offset.dx * devicePixelRatio).roundToDouble() / devicePixelRatio,
    (offset.dy * devicePixelRatio).roundToDouble() / devicePixelRatio,
  );

  @override
  bool operator ==(Object other) => other is CompareTransform && other.scale == scale && other.offset == offset;

  @override
  int get hashCode => Object.hash(scale, offset);

  @override
  String toString() => 'CompareTransform(scale: $scale, offset: $offset)';
}
