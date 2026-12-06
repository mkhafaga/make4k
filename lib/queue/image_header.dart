import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import '../pipeline/image_ops.dart';

/// File types the queue accepts.
const supportedImageExtensions = {'.jpg', '.jpeg', '.jfif', '.png', '.webp', '.bmp', '.gif', '.tif', '.tiff'};

/// Photo formats Make4K can't read yet. They still join the queue, marked
/// with the reason, so the user isn't left wondering where they went.
const unsupportedImageExtensions = {'.heic', '.heif', '.avif'};

bool isSupportedImage(String path) => supportedImageExtensions.contains(p.extension(path).toLowerCase());

/// True for files the queue lists: images it reads and known photo formats
/// it can't read.
bool isQueueableImage(String path) {
  final ext = p.extension(path).toLowerCase();
  return supportedImageExtensions.contains(ext) || unsupportedImageExtensions.contains(ext);
}

// Enough for the header of almost any file; JPEG camera data can carry a
// 64 KB thumbnail before the size marker.
const _headBytes = 512 * 1024;

/// Reads an image's upright size from its header, without decoding pixels.
/// Phone photos tagged as rotated report their rotated (as-seen) size.
/// Throws [ImageDecodeException] with the reason when the file can't be
/// used: empty, damaged, HEIC, too large, not an image.
({int width, int height}) readImageSize(String path) {
  final RandomAccessFile file;
  try {
    file = File(path).openSync();
  } on FileSystemException catch (e) {
    throw ImageDecodeException(path, "Can't open the file: ${osMessage(e)}", e.toString());
  }
  try {
    final length = file.lengthSync();
    final head = file.readSync(math.min(length, _headBytes));
    var size = _sizeFromBytes(head);
    if (size.error != null && head.length < length) {
      size = _sizeFromBytes(File(path).readAsBytesSync());
    }
    final (:width, :height, :error) = size;
    if (error != null) throw ImageDecodeException(path, diagnoseUnreadable(head, length, error: error), error);
    if (width * height > maxImagePixels) throw ImageDecodeException(path, tooLargeMessage(width, height));
    return (width: width, height: height);
  } finally {
    file.closeSync();
  }
}

/// The size from the header in [bytes], or why it couldn't be read.
({int width, int height, String? error}) _sizeFromBytes(Uint8List bytes) {
  try {
    final decoder = findImageDecoder(bytes);
    final info = decoder?.startDecode(bytes);
    if (info == null || info.width <= 0 || info.height <= 0) return (width: 0, height: 0, error: 'no image header');
    var (w, h) = (info.width, info.height);
    if (decoder is img.JpegDecoder) {
      final orientation = img.decodeJpgExif(bytes)?.imageIfd.orientation ?? 1;
      if (orientation >= 5 && orientation <= 8) (w, h) = (h, w);
    }
    return (width: w, height: h, error: null);
  } on Object catch (e) {
    // Truncated or damaged: the caller retries with the whole file.
    return (width: 0, height: 0, error: e is img.ImageException ? e.message : '$e');
  }
}

/// The EXIF orientation tag of a JPEG (1 = upright, 2-8 = flipped or rotated),
/// read from the file's header. Other formats, and JPEGs without the tag, give 1.
int readExifOrientation(String path) {
  final file = File(path).openSync();
  try {
    final head = file.readSync(math.min(file.lengthSync(), _headBytes));
    if (img.findDecoderForData(head) is! img.JpegDecoder) return 1;
    return img.decodeJpgExif(head)?.imageIfd.orientation ?? 1;
  } on Object {
    return 1; // damaged header: show it as stored
  } finally {
    file.closeSync();
  }
}
