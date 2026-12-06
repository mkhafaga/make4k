import 'dart:math' as math;

import 'package:flutter/foundation.dart' show immutable;
import 'package:path/path.dart' as p;

/// Longest side of a 4K result, landscape or portrait.
const int target4K = 3840;

/// Images above this size are scaled down before an AI pass. That keeps the
/// 4x result at 7680 px or less (memory and time), and the step down to 3840
/// afterwards still gives a supersampled, sharp image.
const int maxAiInput = 1920;

/// The engine garbles images smaller than its tile padding (about 12 px; bug
/// #30), so smaller AI inputs are enlarged to at least this short side.
const int minAiInput = 16;

/// Size to give the engine for an AI pass on a [width] x [height] image, or
/// null to use it as it is: the long side is shrunk to [maxAiInput] at most,
/// then a short side under [minAiInput] is enlarged by a whole factor (so
/// pixels stay square when enlarged with nearest neighbour).
({int width, int height})? aiInputSize(int width, int height) {
  var (w, h) = (width, height);
  final long = w > h ? w : h;
  if (long > maxAiInput) {
    final scale = maxAiInput / long;
    w = (w * scale).round().clamp(1, maxAiInput);
    h = (h * scale).round().clamp(1, maxAiInput);
  }
  final short = w < h ? w : h;
  if (short < minAiInput) {
    final factor = (minAiInput / short).ceil();
    w *= factor;
    h *= factor;
  }
  return w == width && h == height ? null : (width: w, height: h);
}

/// How many 4x AI passes an image with this longest side gets (0, 1 or 2) so
/// that its longest side reaches [target], the size it is shown at in the
/// result (3840 with "Long side 3840"; see [ShapePlan.aiTarget]).
///
/// With the default target:
/// - 3840 px or more: 0 (already 4K, resize only)
/// - 960–3839 px: 1 (inputs above 1920 are scaled to 1920 first)
/// - under 960 px: 2
int planAiPasses(int longSide, {int target = target4K}) {
  var current = longSide;
  var passes = 0;
  while (current < target && passes < 2) {
    if (current > maxAiInput) current = maxAiInput;
    current *= 4;
    passes++;
  }
  return passes;
}

/// The engine can't write a result with a side of 65536 px or more (it leaves
/// an empty file and still exits with 0), so its input stays at most this.
const int maxEngineInput = 16383;

/// How many 4x AI passes a [width] x [height] image gets: [planAiPasses], or
/// 0 for strips so thin (about 1000:1) that enlarging the short side for the
/// engine ([aiInputSize]) would pass [maxEngineInput]. Those get a plain resize.
/// [target] is the longest side the image needs in the result.
int planAiPassesFor(int width, int height, {int target = target4K}) {
  final passes = planAiPasses(width > height ? width : height, target: target);
  var (w, h) = (width, height);
  for (var i = 0; i < passes; i++) {
    final engineSize = aiInputSize(w, h);
    if (engineSize != null) (w, h) = (engineSize.width, engineSize.height);
    if (w > maxEngineInput || h > maxEngineInput) return 0;
    (w, h) = (w * 4, h * 4);
  }
  return passes;
}

/// Short description of the planned work, e.g. "4× AI" or "resize only".
String describePlan(int passes) => switch (passes) {
  0 => 'resize only',
  1 => '4× AI',
  _ => '2 × 4× AI',
};

/// Size of the 4K result: the longest side becomes exactly [target4K].
({int width, int height}) outputSize(int width, int height) {
  if (width >= height) {
    return (width: target4K, height: (height * target4K / width).round().clamp(1, target4K));
  }
  return (width: (width * target4K / height).round().clamp(1, target4K), height: target4K);
}

/// Short side of a 16:9 4K frame (3840 x 2160).
const int frame4KShort = 2160;

/// Fit: bars this thin or thinner (in total, both sides) are closed by
/// letting the image fill the frame.
const int fitSnap = 2;

/// How images that aren't 16:9 become 4K (a setting, S2.2).
enum OutputShape {
  /// The longest side becomes 3840 and the shape is kept (the default).
  longSide,

  /// The whole image inside a 3840 x 2160 frame; the empty area is filled
  /// with a blurred, darkened copy of the image (left transparent for images
  /// with transparency).
  fit,

  /// The image covers the whole 3840 x 2160 frame; what sticks out is cut off
  /// evenly on both sides.
  fill,
}

/// A rectangle in pixels.
typedef PixelRect = ({int left, int top, int width, int height});

/// How a [sourceWidth] x [sourceHeight] image becomes the result: which part
/// of it is used ([crop]), how big the result is ([width] x [height]) and
/// where in the result that part goes ([image]). Plain values only, so it
/// can cross isolates.
@immutable
class ShapePlan {
  const ShapePlan({
    required this.sourceWidth,
    required this.sourceHeight,
    required this.width,
    required this.height,
    required this.crop,
    required this.image,
  });

  final int sourceWidth;
  final int sourceHeight;

  /// Size of the result.
  final int width;
  final int height;

  /// The part of the source that is used: the whole image, except with
  /// [OutputShape.fill], which cuts off what sticks out of the frame.
  final PixelRect crop;

  /// Where [crop], scaled, lies in the result: all of it, except with
  /// [OutputShape.fit] when the source isn't the frame's shape.
  final PixelRect image;

  /// True when the whole source is used.
  bool get cropsNothing => crop.width == sourceWidth && crop.height == sourceHeight;

  /// True when the image doesn't cover the whole result (Fit), so the rest
  /// needs a background.
  bool get hasBackground => image.width < width || image.height < height;

  /// Longest side the cropped source has in the result: what its AI passes
  /// are planned for. Fit needs fewer pixels than Long side when the image is
  /// shown smaller than 3840.
  int get aiTarget => image.width > image.height ? image.width : image.height;

  /// How many 4x AI passes the cropped source gets ([planAiPassesFor]).
  int get aiPasses => planAiPassesFor(crop.width, crop.height, target: aiTarget);

  @override
  bool operator ==(Object other) =>
      other is ShapePlan &&
      other.sourceWidth == sourceWidth &&
      other.sourceHeight == sourceHeight &&
      other.width == width &&
      other.height == height &&
      other.crop == crop &&
      other.image == image;

  @override
  int get hashCode => Object.hash(sourceWidth, sourceHeight, width, height, crop, image);

  @override
  String toString() => 'ShapePlan(${sourceWidth}x$sourceHeight, crop $crop -> ${width}x$height, image $image)';
}

/// True when [shape] uses the upright 2160 x 3840 frame for a [width] x
/// [height] image: [swapPortrait] is on and the image is taller than wide.
/// Long side keeps every image's own shape, so it never swaps.
bool usesPortraitFrame(int width, int height, OutputShape shape, {bool swapPortrait = true}) =>
    shape != OutputShape.longSide && swapPortrait && height > width;

/// How an upright [width] x [height] image becomes 4K with [shape]. With
/// [portraitFrame], Fit and Fill use 2160 x 3840 instead of 3840 x 2160.
///
/// The orientation is passed in rather than read from the size because the
/// image's size changes on the way (AI passes, rounding): it is decided once,
/// from the original ([usesPortraitFrame]).
ShapePlan planShape(int width, int height, OutputShape shape, {bool portraitFrame = false}) {
  final whole = (left: 0, top: 0, width: width, height: height);
  if (shape == OutputShape.longSide) {
    final size = outputSize(width, height);
    return ShapePlan(
      sourceWidth: width,
      sourceHeight: height,
      width: size.width,
      height: size.height,
      crop: whole,
      image: (left: 0, top: 0, width: size.width, height: size.height),
    );
  }
  final (fw, fh) = portraitFrame ? (frame4KShort, target4K) : (target4K, frame4KShort);
  final frame = (left: 0, top: 0, width: fw, height: fh);
  if (shape == OutputShape.fill) {
    final crop = coverCrop(width, height, fw, fh);
    return ShapePlan(sourceWidth: width, sourceHeight: height, width: fw, height: fh, crop: crop, image: frame);
  }
  // Fit: as large as fits, centred.
  final scale = math.min(fw / width, fh / height);
  // Images that are 16:9 but for rounding (1366 x 768, 1921 x 1080, or a
  // size the AI passes rounded) would leave a 1-2 px strip of dark blurred
  // background along one edge: they fill the frame instead (a stretch of at
  // most 0.1%, which nobody sees).
  int side(int size, int frame) {
    final s = (size * scale).round().clamp(1, frame);
    return frame - s <= fitSnap ? frame : s;
  }

  final iw = side(width, fw), ih = side(height, fh);
  return ShapePlan(
    sourceWidth: width,
    sourceHeight: height,
    width: fw,
    height: fh,
    crop: whole,
    image: (left: (fw - iw) ~/ 2, top: (fh - ih) ~/ 2, width: iw, height: ih),
  );
}

/// The centre part of a [width] x [height] image that has the shape of
/// [frameWidth] x [frameHeight]: a source wider than the frame keeps its full
/// height, a taller one its full width.
PixelRect coverCrop(int width, int height, int frameWidth, int frameHeight) {
  if (width * frameHeight > height * frameWidth) {
    final cw = (height * frameWidth / frameHeight).round().clamp(1, width);
    return (left: (width - cw) ~/ 2, top: 0, width: cw, height: height);
  }
  final ch = (width * frameHeight / frameWidth).round().clamp(1, height);
  return (left: 0, top: (height - ch) ~/ 2, width: width, height: ch);
}

/// [planShape] with the shape chosen in [options], for an upright original.
ShapePlan planShapeFor(int width, int height, OutputOptions options) => planShape(
  width,
  height,
  options.shape,
  portraitFrame: usesPortraitFrame(width, height, options.shape, swapPortrait: options.swapPortrait),
);

/// Word for [shape] in the queue's planned work, or null for Long side.
String? describeShape(OutputShape shape) => switch (shape) {
  OutputShape.longSide => null,
  OutputShape.fit => 'fit',
  OutputShape.fill => 'fill',
};

const _jpegExtensions = {'.jpg', '.jpeg', '.jfif', '.webp'};

/// File format of the 4K result (a setting, S3.4).
enum OutputFormat {
  /// Photos stay JPEG; lossless inputs (PNG, BMP, TIFF, GIF) become PNG.
  original,
  jpeg,
  png,
}

/// JPEG quality used unless the user picks another one.
const int defaultJpegQuality = 95;

/// Lowest JPEG quality offered in settings: below this 4K images look worse
/// than the original.
const int minJpegQuality = 60;

/// How and where the 4K result is saved.
class OutputOptions {
  const OutputOptions({
    this.format = OutputFormat.original,
    this.jpegQuality = defaultJpegQuality,
    this.folder,
    this.shape = OutputShape.longSide,
    this.swapPortrait = true,
  });

  final OutputFormat format;

  /// How images that aren't 16:9 become 4K.
  final OutputShape shape;

  /// Fit and Fill: portrait images get a 2160 x 3840 frame instead of
  /// 3840 x 2160. Not used with [OutputShape.longSide].
  final bool swapPortrait;

  /// 1-100; used only when the result is saved as JPEG.
  final int jpegQuality;

  /// Folder for the results, or null to save each next to its original.
  final String? folder;

  @override
  bool operator ==(Object other) =>
      other is OutputOptions &&
      other.format == format &&
      other.jpegQuality == jpegQuality &&
      other.folder == folder &&
      other.shape == shape &&
      other.swapPortrait == swapPortrait;

  @override
  int get hashCode => Object.hash(format, jpegQuality, folder, shape, swapPortrait);

  @override
  String toString() =>
      'OutputOptions($format, q$jpegQuality, ${folder ?? 'next to original'}, ${shape.name}'
      '${swapPortrait ? '' : ', no portrait swap'})';
}

/// Whether the result is saved as JPEG (otherwise PNG). Images with
/// transparency are always PNG, whatever [format] says: JPEG can't keep it.
/// With [OutputFormat.original], photos stay JPEG and anything that started
/// lossless becomes PNG.
bool saveAsJpeg(String inputPath, {required bool hasAlpha, OutputFormat format = OutputFormat.original}) {
  if (hasAlpha) return false;
  return switch (format) {
    OutputFormat.jpeg => true,
    OutputFormat.png => false,
    OutputFormat.original => _jpegExtensions.contains(p.extension(inputPath).toLowerCase()),
  };
}

/// `photo.jpg` -> `photo_4K.jpg` in [folder] (next to the original when null),
/// or `photo_4K (2).jpg` and so on if that already exists. Never returns an
/// existing file.
String uniqueOutputPath(String inputPath, {required bool jpeg, String? folder, bool Function(String path)? exists}) {
  final dir = folder ?? p.dirname(inputPath);
  final base = p.basenameWithoutExtension(inputPath);
  final ext = jpeg ? '.jpg' : '.png';
  final taken = exists ?? (String _) => false;
  var candidate = p.join(dir, '${base}_4K$ext');
  for (var i = 2; taken(candidate); i++) {
    candidate = p.join(dir, '${base}_4K ($i)$ext');
  }
  return candidate;
}
