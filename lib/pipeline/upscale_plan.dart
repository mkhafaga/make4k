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

/// How many 4x AI passes an image with this longest side gets (0, 1 or 2).
///
/// - 3840 px or more: 0 (already 4K, resize only)
/// - 960–3839 px: 1 (inputs above 1920 are scaled to 1920 first)
/// - under 960 px: 2
int planAiPasses(int longSide) {
  var current = longSide;
  var passes = 0;
  while (current < target4K && passes < 2) {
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
int planAiPassesFor(int width, int height) {
  final passes = planAiPasses(width > height ? width : height);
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
  const OutputOptions({this.format = OutputFormat.original, this.jpegQuality = defaultJpegQuality, this.folder});

  final OutputFormat format;

  /// 1-100; used only when the result is saved as JPEG.
  final int jpegQuality;

  /// Folder for the results, or null to save each next to its original.
  final String? folder;

  @override
  bool operator ==(Object other) =>
      other is OutputOptions && other.format == format && other.jpegQuality == jpegQuality && other.folder == folder;

  @override
  int get hashCode => Object.hash(format, jpegQuality, folder);

  @override
  String toString() => 'OutputOptions($format, q$jpegQuality, ${folder ?? 'next to original'})';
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
