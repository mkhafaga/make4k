// Image work that runs in a background isolate (decode, rotate, resize, encode).
// Everything here takes and returns plain values so it can cross isolates.
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../platform/native_file.dart';

import 'detail_boost.dart';
import 'keep_detail.dart';
import 'resample.dart';
import 'upscale_plan.dart';

/// An image Make4K can't read, with a short reason the user can act on.
class ImageDecodeException implements Exception {
  ImageDecodeException(this.path, [this.message = defaultMessage, this.details = '']);

  static const defaultMessage = "Can't read this image (unsupported or damaged file)";

  final String path;

  /// Shown in the queue, e.g. "The file is empty (0 bytes)".
  final String message;

  /// Extra detail for the log file (decoder or system error).
  final String details;

  @override
  String toString() => '$message: $path';
}

/// The 4K image couldn't be written next to the original.
class SaveException implements Exception {
  SaveException(this.path, this.message, [this.details = '']);

  /// Where the 4K image was going to be saved.
  final String path;
  final String message;
  final String details;

  @override
  String toString() => '$message: $path';
}

/// Largest image Make4K decodes: 2^28 pixels (e.g. 16384 x 16384), the image
/// package's own limit. Bigger images would need several GB of memory.
const maxImagePixels = 1 << 28;

/// Most memory one decoded image may take: 1 GiB, the size of the largest
/// 8-bit RGBA image ([maxImagePixels] x 4 bytes). A 16-bit or floating-point
/// PNG or TIFF of the same size would need 2 to 4 times that (bug #68).
const maxDecodedBytes = maxImagePixels * 4;

/// Bytes the image package needs to hold the decoded pixels described by
/// [info]: channels x bytes per sample per pixel. Formats that always decode
/// to 8 bits per channel count as 4 bytes per pixel.
int decodedBytes(img.DecodeInfo info) {
  var bytesPerPixel = 4;
  if (info is img.PngInfo) {
    final channels = switch (info.colorType) {
      0 => 1,
      2 => 3,
      4 => 2,
      6 => 4,
      _ => 1,
    };
    bytesPerPixel = channels * (info.bits > 8 ? 2 : 1);
  } else if (info is img.TiffInfo && info.images.isNotEmpty) {
    final tiff = info.images.first;
    final sampleBytes = (tiff.bitsPerSample + 7) ~/ 8;
    bytesPerPixel = math.max(1, tiff.samplesPerPixel) * math.max(1, sampleBytes);
  }
  return info.width * info.height * math.max(bytesPerPixel, 1);
}

String tooMuchMemoryMessage(img.DecodeInfo info) =>
    'Too large: ${_megapixels(info.width * info.height)} megapixels at this color depth would need '
    '${(decodedBytes(info) / (1 << 30)).toStringAsFixed(1)} GB of memory (the limit is 1 GB)';

typedef ImageDims = ({int width, int height, bool hasAlpha});

/// What [decodeUpright] found: the upright size of the original, whether it
/// has transparency, and a note for the user (e.g. only the first frame of an
/// animation was used). [workWidth] x [workHeight] is the size of the PNG it
/// wrote (cropped for Fill, shrunk when larger than needed).
typedef SourceInfo = ({int width, int height, bool hasAlpha, String? note, int workWidth, int workHeight});

const damagedMessage = 'The image file is damaged or incomplete';

String _megapixels(int pixels) => (pixels / 1e6).toStringAsFixed(0);

String tooLargeMessage(int width, int height) =>
    'Too large: ${_megapixels(width * height)} megapixels (the limit is ${_megapixels(maxImagePixels)})';

/// The short reason shown when a file can't be decoded. [head] is the start
/// of the file, [length] its full size and [error] the decoder's complaint.
String diagnoseUnreadable(Uint8List head, int length, {String? error}) {
  if (length == 0) return 'The file is empty (0 bytes)';
  // HEIF family (iPhone photos, AVIF): an ISO box "ftyp" at byte 4, then the brand.
  if (head.length >= 12 && String.fromCharCodes(head.sublist(4, 8)) == 'ftyp') {
    final brand = String.fromCharCodes(head.sublist(8, 12));
    if (brand.startsWith('avi')) return "AVIF images aren't supported yet. Convert it to JPEG or PNG first.";
    if (const {'heic', 'heix', 'heim', 'heis', 'hevc', 'hevx', 'mif1', 'msf1'}.contains(brand)) {
      return "HEIC photos aren't supported yet. Convert it to JPEG first (in Photos: Save as).";
    }
  }
  if (_hasImageSignature(head)) {
    // The decoder refuses sizes over its pixel limit before reading pixels.
    if (error != null && error.contains('exceed the maximum')) {
      return 'Too large: more than ${_megapixels(maxImagePixels)} megapixels';
    }
    return damagedMessage;
  }
  return "Not an image Make4K can read (the file isn't JPEG, PNG, WebP, BMP, GIF or TIFF)";
}

bool _startsWith(Uint8List b, List<int> sig, [int at = 0]) {
  if (b.length < at + sig.length) return false;
  for (var i = 0; i < sig.length; i++) {
    if (b[at + i] != sig[i]) return false;
  }
  return true;
}

/// True when [b] starts like a format Make4K reads.
bool _hasImageSignature(Uint8List b) =>
    _startsWith(b, const [0xFF, 0xD8]) || // JPEG
    _startsWith(b, const [0x89, 0x50, 0x4E, 0x47]) || // PNG
    _startsWith(b, 'GIF8'.codeUnits) ||
    _startsWith(b, 'BM'.codeUnits) ||
    _startsWith(b, const [0x49, 0x49, 0x2A, 0x00]) || // TIFF, little-endian
    _startsWith(b, const [0x4D, 0x4D, 0x00, 0x2A]) || // TIFF, big-endian
    (_startsWith(b, 'RIFF'.codeUnits) && _startsWith(b, 'WEBP'.codeUnits, 8));

/// True when the JPEG [b] ends before its end-of-image marker, as after an
/// interrupted download or copy. The decoder fills the missing part with grey
/// without complaint, so this is checked separately. Walks the marker
/// segments rather than looking at the last bytes: phones append data (e.g.
/// motion-photo video) after the end marker.
bool jpegIsTruncated(Uint8List b) {
  if (!_startsWith(b, const [0xFF, 0xD8])) return false;
  bool isRst(int m) => m >= 0xD0 && m <= 0xD7;
  var i = 2;
  while (i + 1 < b.length) {
    if (b[i] != 0xFF) {
      i++; // stray byte between segments: tolerated, as decoders do
      continue;
    }
    final m = b[i + 1];
    if (m == 0xD9) return false; // end of image
    if (m == 0xFF) {
      i++; // fill byte
      continue;
    }
    if (m == 0x00 || m == 0x01 || isRst(m)) {
      i += 2; // markers without a length
      continue;
    }
    if (i + 3 >= b.length) return true;
    i += 2 + ((b[i + 2] << 8) | b[i + 3]);
    if (m == 0xDA) {
      // Scan data runs to the next marker; 0xFF00 is an escaped 0xFF byte.
      while (i + 1 < b.length && !(b[i] == 0xFF && b[i + 1] != 0x00 && !isRst(b[i + 1]))) {
        i++;
      }
    }
  }
  return true;
}

/// The decoder for [bytes] if they are JPEG, PNG, GIF, WebP, BMP or TIFF.
/// Other formats the image package knows are refused: some (TGA) have no
/// signature, so any file could pass for one and decode as noise.
img.Decoder? findImageDecoder(Uint8List bytes) {
  final decoder = img.findDecoderForData(bytes);
  return switch (decoder) {
    img.JpegDecoder() || img.PngDecoder() || img.GifDecoder() => decoder,
    img.WebPDecoder() || img.BmpDecoder() || img.TiffDecoder() => decoder,
    _ => null,
  };
}

String osMessage(FileSystemException e) => (e.osError?.message ?? e.message).trim();

img.Image _read(String path) {
  final image = img.decodeImage(File(path).readAsBytesSync());
  if (image == null) throw ImageDecodeException(path);
  return image;
}

ImageDims _dims(img.Image i) => (width: i.width, height: i.height, hasAlpha: i.hasAlpha);

/// Decodes the first frame of the original image at [path]. JPEGs much larger
/// than 4K are decoded at 1/2, 1/4 or 1/8 scale, which saves most of the
/// memory and time and loses nothing, as the result is 4K anyway: the longest
/// side stays at least [neededLongSide] (given the stored width and height;
/// 3840 when null).
({img.Image image, String? note, int scale, int width, int height, bool bmp}) _readSource(
  String path, {
  int Function(int width, int height)? neededLongSide,
}) {
  final Uint8List bytes;
  try {
    bytes = File(path).readAsBytesSync();
  } on FileSystemException catch (e) {
    throw ImageDecodeException(path, "Can't open the file: ${osMessage(e)}", e.toString());
  }
  final decoder = findImageDecoder(bytes);
  if (decoder == null) throw ImageDecodeException(path, diagnoseUnreadable(bytes, bytes.length));
  try {
    final info = decoder.startDecode(bytes);
    if (info == null || info.width <= 0 || info.height <= 0) {
      throw ImageDecodeException(path, diagnoseUnreadable(bytes, bytes.length));
    }
    if (info.width * info.height > maxImagePixels) {
      throw ImageDecodeException(path, tooLargeMessage(info.width, info.height));
    }
    if (decodedBytes(info) > maxDecodedBytes) {
      throw ImageDecodeException(path, tooMuchMemoryMessage(info));
    }
    if (decoder is img.JpegDecoder && jpegIsTruncated(bytes)) {
      throw ImageDecodeException(path, 'The image file is incomplete (cut off, e.g. by an interrupted copy)');
    }
    final frames = decoder.numFrames();
    img.Image? image;
    var scale = 1;
    if (decoder is img.JpegDecoder) {
      final long = info.width > info.height ? info.width : info.height;
      final needed = neededLongSide?.call(info.width, info.height) ?? target4K;
      while (scale < 8 && long / (scale * 2) >= needed) {
        scale *= 2;
      }
      image = img.JpegDecoder(scale: scale).decode(bytes);
    } else {
      image = decoder.decode(bytes, frame: 0); // first frame only, never the whole animation
    }
    if (image == null) throw ImageDecodeException(path, damagedMessage);
    String? note;
    if (frames > 1) {
      note = decoder is img.TiffDecoder
          ? 'first page only ($frames pages)'
          : 'first frame only (animated image, $frames frames)';
    }
    return (
      image: image,
      note: note,
      scale: scale,
      width: info.width,
      height: info.height,
      bmp: decoder is img.BmpDecoder,
    );
  } on img.ImageException catch (e) {
    // Also files that only look like an image to a lenient decoder (TGA has
    // no signature, so random data can pass as one).
    throw ImageDecodeException(path, diagnoseUnreadable(bytes, bytes.length, error: e.message), e.message);
  }
}

/// Converts [image] to 8 bits per channel without a palette, with 3 channels
/// (or 4 with [alpha]). The engine, the face helper and the encoders then all
/// see the same simple layout, whatever the original was: 16-bit, greyscale,
/// palette, 1-bit or float.
img.Image _plain8Bit(img.Image image, {required bool alpha}) {
  final channels = alpha ? 4 : 3;
  if (image.format == img.Format.uint8 && image.numChannels == channels && !image.hasPalette) return image;
  return image.convert(format: img.Format.uint8, numChannels: channels, noAnimation: true);
}

/// True when every pixel of the 8-bit RGBA [rgba] has alpha [value].
bool _alphaAll(img.Image rgba, int value) {
  final b = rgba.toUint8List();
  for (var i = 3; i < b.length; i += 4) {
    if (b[i] != value) return false;
  }
  return true;
}

/// Decodes [src], applies the camera's EXIF rotation, and writes an upright PNG
/// to [dstPng] (the engine reads only jpg/png/webp, and ignores EXIF rotation).
///
/// [dstPng] is always plain 8-bit RGB. Animated images and multi-page TIFFs
/// use their first frame (the returned note says so). Images larger than 4K
/// are scaled down to their final 4K size here, so the rest of the pipeline
/// never holds a huge image. The returned size is the original's.
///
/// Transparency never goes to the engine: its own alpha handling corrupts the
/// output of some models (realesr-general-x4v3). For images with alpha,
/// [dstPng] gets the colours only and [alphaPng] the alpha channel as a
/// greyscale PNG, which [saveFinal4K] scales and puts back.
///
/// [shape] and [swapPortrait] are the output shape (S2.2): with Fill only the
/// part that ends up in the result is kept (before any shrinking, so no
/// detail is lost), and nothing is shrunk below the size it is shown at.
SourceInfo decodeUpright(
  String src,
  String dstPng, {
  String? alphaPng,
  OutputShape shape = OutputShape.longSide,
  bool swapPortrait = true,
}) {
  ShapePlan planFor(int w, int h) =>
      planShape(w, h, shape, portraitFrame: usesPortraitFrame(w, h, shape, swapPortrait: swapPortrait));
  // Longest side the whole image needs so its used part is shown at full
  // size. The EXIF rotation isn't known yet: either way round is covered.
  int neededLongSide(int w, int h) {
    if (shape == OutputShape.longSide) return target4K;
    int need(int w, int h) {
      final plan = planFor(w, h);
      return (math.max(w, h) * plan.image.width / plan.crop.width).ceil();
    }

    return math.max(need(w, h), need(h, w));
  }

  final source = _readSource(src, neededLongSide: neededLongSide);
  var upright = img.bakeOrientation(source.image);
  // Report the original's full size, also when a JPEG was decoded at reduced
  // scale (rotated by 90 degrees if the orientation swapped the sides; the
  // JPEG decoder applies the orientation itself).
  final swapped = (upright.width >= upright.height) != (source.width >= source.height);
  final full = source.scale == 1
      ? (width: upright.width, height: upright.height)
      : swapped
      ? (width: source.height, height: source.width)
      : (width: source.width, height: source.height);
  var hasAlpha = upright.hasAlpha;
  upright = _plain8Bit(upright, alpha: hasAlpha);
  // Many 32-bit BMPs store 0 in the unused fourth byte; taken as alpha, the
  // image would vanish.
  // Fully opaque images (WebP and some PNGs always carry alpha) are treated
  // as having none, so photos stay JPEG.
  if (hasAlpha && (_alphaAll(upright, 255) || (source.bmp && _alphaAll(upright, 0)))) {
    hasAlpha = false;
    upright = upright.convert(numChannels: 3);
  }
  final plan = planFor(full.width, full.height);
  final crop = plan.crop;
  if (crop.width != full.width || crop.height != full.height) {
    // Fill: keep the centre part. A JPEG decoded at reduced scale is smaller
    // than the original; the rectangle is scaled to match.
    final sx = upright.width / full.width, sy = upright.height / full.height;
    final left = (crop.left * sx).round().clamp(0, upright.width - 1);
    final top = (crop.top * sy).round().clamp(0, upright.height - 1);
    upright = img.copyCrop(
      upright,
      x: left,
      y: top,
      width: (crop.width * sx).round().clamp(1, upright.width - left),
      height: (crop.height * sy).round().clamp(1, upright.height - top),
    );
  }
  // Larger than it will be shown: shrink now, so the rest of the pipeline
  // never holds a huge image. (Long side: images over 4K become 4K here.)
  if (crop.width > plan.image.width || crop.height > plan.image.height) {
    upright = _resize(upright, plan.image.width, plan.image.height);
  }

  final w = upright.width, h = upright.height;
  if (hasAlpha && alphaPng != null) {
    final rgba = upright.toUint8List();
    final n = w * h;
    final rgb = Uint8List(n * 3), alpha = Uint8List(n);
    for (var i = 0; i < n; i++) {
      rgb[i * 3] = rgba[i * 4];
      rgb[i * 3 + 1] = rgba[i * 4 + 1];
      rgb[i * 3 + 2] = rgba[i * 4 + 2];
      alpha[i] = rgba[i * 4 + 3];
    }
    File(dstPng).writeAsBytesSync(
      img.encodePng(img.Image.fromBytes(width: w, height: h, bytes: rgb.buffer, numChannels: 3), level: 1),
    );
    File(alphaPng).writeAsBytesSync(
      img.encodePng(img.Image.fromBytes(width: w, height: h, bytes: alpha.buffer, numChannels: 1), level: 1),
    );
  } else {
    if (upright.numChannels != 3) upright = upright.convert(numChannels: 3);
    File(dstPng).writeAsBytesSync(img.encodePng(upright, level: 1));
  }
  return (width: full.width, height: full.height, hasAlpha: hasAlpha, note: source.note, workWidth: w, workHeight: h);
}

/// Returns [rgb] with the greyscale [alpha] (the same size) as alpha.
img.Image _withAlpha(img.Image rgb, img.Image alpha) {
  final a = alpha.numChannels == 1 && alpha.format == img.Format.uint8
      ? alpha.toUint8List()
      : Uint8List.fromList([for (final px in alpha) px.r.toInt()]);
  final src = rgb.format == img.Format.uint8 && rgb.numChannels >= 3 && !rgb.hasPalette
      ? rgb
      : rgb.convert(format: img.Format.uint8, numChannels: 3);
  final s = src.toUint8List(), ch = src.numChannels;
  final n = src.width * src.height;
  final out = Uint8List(n * 4);
  for (var i = 0; i < n; i++) {
    out[i * 4] = s[i * ch];
    out[i * 4 + 1] = s[i * ch + 1];
    out[i * 4 + 2] = s[i * ch + 2];
    out[i * 4 + 3] = a[i];
  }
  return img.Image.fromBytes(width: src.width, height: src.height, bytes: out.buffer, numChannels: 4);
}

/// [image] at [width] x [height], every source pixel counted (bug #10).
img.Image _resize(img.Image image, int width, int height) {
  if (image.width == width && image.height == height) return image;
  if (image.format != img.Format.uint8 || image.hasPalette) image = _plain8Bit(image, alpha: image.hasAlpha);
  return resampleImage(image, width, height);
}

/// Scales the PNG [src] to [width] x [height] and writes a PNG. Enlarging
/// uses nearest neighbour, which keeps the exact colours of tiny images.
ImageDims resizeTo(String src, String dstPng, int width, int height) {
  final image = _read(src);
  final out = width >= image.width && height >= image.height
      ? img.copyResize(image, width: width, height: height, interpolation: img.Interpolation.nearest)
      : _resize(image, width, height);
  File(dstPng).writeAsBytesSync(img.encodePng(out, level: 1));
  return _dims(out);
}

img.Image _crop(img.Image image, PixelRect r) {
  if (r.left == 0 && r.top == 0 && r.width == image.width && r.height == image.height) return image;
  return img.copyCrop(image, x: r.left, y: r.top, width: r.width, height: r.height);
}

/// How much darker Fit's blurred background is than the image (0-1).
const fitBackgroundBrightness = 0.65;

/// Fit's background: [image] scaled to cover [width] x [height], strongly
/// blurred and darkened. Blurred at 1/16 size and enlarged smoothly, which
/// is far cheaper than blurring at 4K and looks the same.
img.Image blurredBackground(img.Image image, int width, int height) {
  final sw = math.max(1, width ~/ 16), sh = math.max(1, height ~/ 16);
  var small = _resize(_crop(image, coverCrop(image.width, image.height, width, height)), sw, sh);
  if (small.numChannels != 3 || small.format != img.Format.uint8 || small.hasPalette) {
    small = small.convert(format: img.Format.uint8, numChannels: 3);
  } else {
    small = small.clone();
  }
  small = img.gaussianBlur(small, radius: 4);
  final px = small.toUint8List();
  for (var i = 0; i < px.length; i++) {
    px[i] = (px[i] * fitBackgroundBrightness).round();
  }
  return img.copyResize(small, width: width, height: height, interpolation: img.Interpolation.linear);
}

/// Copies [image] into [canvas] (same channel count, 8-bit) at [left], [top].
void _paste(img.Image canvas, img.Image image, int left, int top) {
  final ch = canvas.numChannels;
  final dst = canvas.toUint8List(), src = image.toUint8List();
  final rowBytes = image.width * ch;
  for (var y = 0; y < image.height; y++) {
    final d = ((top + y) * canvas.width + left) * ch;
    dst.setRange(d, d + rowBytes, src, y * rowBytes);
  }
}

/// Resizes [src] to its 4K result and saves it to [dst] as JPEG (at
/// [jpegQuality], 1-100) or PNG, sharpened with [applyDetailBoost] when
/// [detailBoost] is on. Writes through the handle of a file it created new
/// (or [into], the one reserveOutputPath created), delete-pending until the
/// data is on disk, so a failure or crash never leaves a half-written
/// result. Throws [SaveException] when
/// the file can't be written; [inOutputFolder] says whether [dst] is in the
/// output folder chosen in settings (for the reason shown to the user).
///
/// [shape] and [portraitFrame] give the result's shape ([planShape]):
/// - Long side: the longest side becomes exactly 3840.
/// - Fill: [src] already has the frame's shape (cropped by [decodeUpright]);
///   it is scaled to the frame, after trimming a rounding pixel if needed.
/// - Fit: [src] is scaled to fit and centred on a blurred, darkened copy of
///   itself ([blurredBackground]); with transparency ([alphaPng]) the empty
///   area is left transparent instead.
/// Detail boost runs on the image before it is framed, so the blurred
/// background isn't sharpened.
///
/// [originalPng] is the image as it was before the AI passes: the fine detail
/// they lost is put back from it ([keepDetail]; [drawing]: gentler, for the
/// Art model). Null when there were none. [beforeFacesPng] is the AI result
/// before faces were restored in [src]; those faces are left as they are.
ImageDims saveFinal4K(
  String src,
  String dst, {
  required bool jpeg,
  int jpegQuality = defaultJpegQuality,
  bool detailBoost = false,
  String? alphaPng,
  String? originalPng,
  String? beforeFacesPng,
  bool drawing = false,
  bool inOutputFolder = false,
  OutputShape shape = OutputShape.longSide,
  bool portraitFrame = false,
  NativeFile? into,
}) {
  final image = _read(src);
  final plan = planShape(image.width, image.height, shape, portraitFrame: portraitFrame);
  final placed = plan.image;
  var resized = _resize(_crop(image, plan.crop), placed.width, placed.height);
  // How much larger the original is shown: decides how much detail it can
  // give back and how much sharpening the result needs.
  var scale = math.max(placed.width, placed.height) / math.max(plan.crop.width, plan.crop.height);
  if (originalPng != null) {
    resized = _plain8Bit(resized, alpha: false);
    var original = _plain8Bit(_read(originalPng), alpha: false);
    Uint8List? faces;
    if (beforeFacesPng != null) {
      final before = _plain8Bit(_read(beforeFacesPng), alpha: false);
      faces = changedAreas(before, _plain8Bit(image, alpha: false), original.width, original.height);
    }
    // The same part of the picture as [plan] keeps of the AI result (Fill
    // may trim a rounding pixel).
    if (!plan.cropsNothing) {
      final crop = planShape(original.width, original.height, shape, portraitFrame: portraitFrame).crop;
      if (faces != null) {
        final mask = img.Image.fromBytes(
          width: original.width,
          height: original.height,
          bytes: faces.buffer,
          numChannels: 1,
        );
        faces = _crop(mask, crop).toUint8List();
      }
      original = _crop(original, crop);
    }
    scale = math.max(placed.width, placed.height) / math.max(original.width, original.height);
    keepDetail(resized, original, KeepDetail.forScale(scale, drawing: drawing), keepOut: faces);
  }
  var out = detailBoost ? applyDetailBoost(resized, DetailBoost.forScale(scale)) : resized;
  if (alphaPng != null) {
    // The alpha PNG has the source's size; it is cropped like the image.
    var alpha = _read(alphaPng);
    if (!plan.cropsNothing) alpha = _crop(_resize(alpha, image.width, image.height), plan.crop);
    out = _withAlpha(out, _resize(alpha, placed.width, placed.height));
  }
  if (plan.hasBackground) {
    final img.Image canvas;
    if (alphaPng != null) {
      // Transparent images keep a transparent background: a blurred copy
      // would fill in what the transparency leaves open.
      canvas = img.Image(width: plan.width, height: plan.height, numChannels: 4);
    } else {
      canvas = blurredBackground(resized, plan.width, plan.height);
    }
    if (out.numChannels != canvas.numChannels || out.format != img.Format.uint8 || out.hasPalette) {
      out = out.convert(format: img.Format.uint8, numChannels: canvas.numChannels);
    }
    _paste(canvas, out, placed.left, placed.top);
    out = canvas;
  }
  final bytes = jpeg ? img.encodeJpg(out, quality: jpegQuality.clamp(1, 100)) : img.encodePng(out, level: 6);
  // Written through a handle to a file this save created itself (CREATE_NEW),
  // never by path again: whatever the folder or the name points at by now,
  // only that file is written to or deleted (bugs #90, #97). [into] is the
  // result name reserved by reserveOutputPath.
  final owned = into == null;
  final NativeFile file;
  try {
    file = into ?? NativeFile.createNew(dst);
  } on FileSystemException catch (e) {
    throw SaveException(dst, describeSaveError(e, inOutputFolder: inOutputFolder), e.toString());
  }
  try {
    // Delete-pending while the image is written: if the app is killed or the
    // PC loses power mid-save, Windows removes the file instead of leaving a
    // truncated result under the real name (bug #99).
    file.setDeletePending(true);
    file.writeAll(bytes);
    file.setDeletePending(false);
  } on FileSystemException catch (e) {
    if (owned) _discard(file);
    throw SaveException(dst, describeSaveError(e, inOutputFolder: inOutputFolder), e.toString());
  }
  if (owned) file.close();
  return _dims(out);
}

/// Upright RGBA pixels of an image, for showing it on screen.
typedef UprightPixels = ({int width, int height, int sourceWidth, int sourceHeight, Uint8List rgba});

/// Decodes [src], applies its EXIF rotation and, when it is larger than
/// [maxWidth] × [maxHeight], shrinks it to fit. Returns RGBA8 pixels with
/// premultiplied alpha, as Flutter's raw images expect.
/// Used by the compare view for photos Flutter's own decoder might not turn
/// upright. Decodes like [decodeUpright]: JPEGs much larger than 4K at reduced
/// scale (the compare view never shows them above 4K), so a huge photo doesn't
/// need gigabytes; the source size reported is still the full one.
UprightPixels decodeUprightRgba(String src, {int? maxWidth, int? maxHeight}) {
  final source = _readSource(src);
  var image = img.bakeOrientation(source.image);
  // As in decodeUpright: the full size, turned like the decoded image.
  final swapped = (image.width >= image.height) != (source.width >= source.height);
  final (sourceWidth, sourceHeight) = source.scale == 1
      ? (image.width, image.height)
      : swapped
      ? (source.height, source.width)
      : (source.width, source.height);
  // As in decodeUpright: a 32-bit BMP whose fourth byte is always 0 is opaque.
  if (source.bmp && image.hasAlpha) {
    final rgba = _plain8Bit(image, alpha: true);
    image = _alphaAll(rgba, 0) ? rgba.convert(numChannels: 3) : rgba;
  }
  if (maxWidth != null && maxHeight != null && (image.width > maxWidth || image.height > maxHeight)) {
    final scale = math.min(maxWidth / image.width, maxHeight / image.height);
    image = _resize(
      image,
      (image.width * scale).round().clamp(1, maxWidth),
      (image.height * scale).round().clamp(1, maxHeight),
    );
  }
  if (image.hasPalette || image.format != img.Format.uint8 || image.numChannels != 4) {
    image = image.convert(format: img.Format.uint8, numChannels: 4, alpha: 255);
  }
  final rgba = image.toUint8List();
  for (var i = 0; i < rgba.length; i += 4) {
    final a = rgba[i + 3];
    if (a == 255) continue;
    rgba[i] = (rgba[i] * a + 127) ~/ 255;
    rgba[i + 1] = (rgba[i + 1] * a + 127) ~/ 255;
    rgba[i + 2] = (rgba[i + 2] * a + 127) ~/ 255;
  }
  return (width: image.width, height: image.height, sourceWidth: sourceWidth, sourceHeight: sourceHeight, rgba: rgba);
}

final _random = math.Random.secure();

/// [path] with a random 64-bit hex tag and [suffix] appended, e.g.
/// `.make4k_write_test.3f9a0c12d4e5b6a7`: a name nobody can guess in advance.
String unpredictablePath(String path, String suffix) {
  final tag = List.generate(8, (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  return '$path.$tag$suffix';
}

/// Picks the 4K result's name in [folder] (next to [inputPath] when null) and
/// reserves it by creating it, empty: [file] is that new file, open for
/// [saveFinal4K] (`into:`) to write the image through, so nothing else is
/// ever written to or replaced (bugs #90, #97). The caller closes it, or
/// removes it with [discardReserved] if saving fails. [reserved] is false
/// when the folder can't be written, with the [error] that says why; the
/// image is then not saved at all.
({String path, bool reserved, FileSystemException? error, NativeFile? file}) reserveOutputPath(
  String inputPath, {
  required bool jpeg,
  String? folder,
}) {
  // Anything at the name (also a folder) counts as taken.
  bool taken(String f) => FileSystemEntity.typeSync(f, followLinks: false) != FileSystemEntityType.notFound;
  while (true) {
    final dest = uniqueOutputPath(inputPath, jpeg: jpeg, folder: folder, exists: taken);
    try {
      final file = NativeFile.createNew(dest);
      return (path: dest, reserved: true, error: null, file: file);
    } on FileSystemException catch (e) {
      if (!taken(dest)) return (path: dest, reserved: false, error: e, file: null);
      // Someone else took the name just now: try the next one.
    }
  }
}

/// Short reason the 4K image couldn't be written, from the Windows error.
String describeSaveError(FileSystemException e, {bool inOutputFolder = false}) {
  final prefix = "Can't save the 4K image ${inOutputFolder ? 'in the output folder' : 'next to the original'}";
  return switch (e.osError?.errorCode) {
    5 => '$prefix: the folder is read-only or protected (access denied)',
    2 || 3 => '$prefix: the folder no longer exists',
    19 => '$prefix: the disk is write-protected',
    32 || 33 => '$prefix: the file is in use by another app',
    39 || 112 => '$prefix: the disk is full',
    _ => '$prefix: ${osMessage(e)}',
  };
}

/// Deletes [file] (through its handle, so only that file) and closes it.
void _discard(NativeFile file) {
  try {
    file.setDeletePending(true);
  } on FileSystemException {
    // Best effort; it is closed either way.
  }
  file.close();
}

/// Removes the reserved result [file] after a failed save and closes it.
void discardReserved(NativeFile file) => _discard(file);
