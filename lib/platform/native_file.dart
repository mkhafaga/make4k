import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

/// A file Make4K created itself, used through its Windows handle only.
///
/// Opening, writing and deleting by path looks the path up again each time,
/// so someone who controls the folder could swap it (a junction plus an
/// object-manager link) between two steps and make Make4K write to, or
/// delete, another file (bug #97). A [NativeFile] is created new (it fails if
/// anything, a link included, already has the name), and everything after
/// that goes through the same handle. While it is open, the folder it is in
/// can't be renamed or replaced either: the handle doesn't share delete.
///
/// It uses the ntdll calls, which return their status, because GetLastError
/// isn't reliable from Dart (the VM may change it before Dart reads it).
/// The handle is a plain number, so it can be passed to another isolate.
class NativeFile {
  NativeFile._(this.path, this.handle);

  bool _closed = false;

  /// Rebuilds a [NativeFile] from [handle] in another isolate.
  NativeFile.fromHandle(this.path, this.handle);

  final String path;
  final int handle;

  /// Creates [path] as a new, empty file and opens it for writing. Throws
  /// [FileSystemException] (with the Windows error code) if anything is
  /// already there or the folder can't be written. With [deleteOnClose] the
  /// file disappears when [close] is called (or the app ends).
  static NativeFile createNew(String path, {bool deleteOnClose = false}) {
    final name = _ntPath(path).toNativeUtf16();
    final unicode = calloc<Uint8>(16); // UNICODE_STRING
    final attributes = calloc<Uint8>(48); // OBJECT_ATTRIBUTES
    final iosb = calloc<Uint8>(16); // IO_STATUS_BLOCK
    final handle = calloc<IntPtr>();
    try {
      final bytes = name.length * 2;
      unicode.cast<Uint16>()[0] = bytes; // Length
      unicode.cast<Uint16>()[1] = bytes; // MaximumLength
      (unicode + 8).cast<IntPtr>().value = name.address; // Buffer
      attributes.cast<Uint32>().value = 48; // Length
      (attributes + 16).cast<IntPtr>().value = unicode.address; // ObjectName
      (attributes + 24).cast<Uint32>().value = _objCaseInsensitive; // Attributes
      final status = _ntCreateFile(
        handle,
        _genericWrite | _delete | _synchronize,
        attributes.cast(),
        iosb.cast(),
        nullptr,
        _fileAttributeNormal,
        _fileShareRead,
        _fileCreate,
        _fileNonDirectoryFile |
            _fileSynchronousIoNonAlert |
            _fileOpenReparsePoint |
            (deleteOnClose ? _fileDeleteOnClose : 0),
        nullptr,
        0,
      );
      if (status != 0) throw _error("Can't create the file", path, status);
      return NativeFile._(path, handle.value);
    } finally {
      calloc.free(name);
      calloc.free(unicode);
      calloc.free(attributes);
      calloc.free(iosb);
      calloc.free(handle);
    }
  }

  /// Writes all of [bytes] at the current position and flushes them to disk.
  void writeAll(Uint8List bytes) {
    const chunk = 1 << 24;
    final buffer = calloc<Uint8>(bytes.isEmpty ? 1 : (bytes.length < chunk ? bytes.length : chunk));
    final iosb = calloc<Uint8>(16);
    try {
      for (var offset = 0; offset < bytes.length; offset += chunk) {
        final length = (offset + chunk < bytes.length ? offset + chunk : bytes.length) - offset;
        buffer.asTypedList(length).setRange(0, length, bytes, offset);
        final status = _ntWriteFile(handle, 0, nullptr, nullptr, iosb.cast(), buffer.cast(), length, nullptr, nullptr);
        if (status != 0) throw _error("Can't write the file", path, status);
        if ((iosb + 8).cast<IntPtr>().value != length) throw _error("Can't write the file", path, _statusDiskFull);
      }
      final status = _ntFlushBuffersFile(handle, iosb.cast());
      if (status != 0) throw _error("Can't write the file", path, status);
    } finally {
      calloc.free(buffer);
      calloc.free(iosb);
    }
  }

  /// Marks this file to be deleted when its handle is closed ([pending]), or
  /// clears that mark. Only this file: whatever its path points at by now is
  /// never looked up.
  void setDeletePending(bool pending) {
    final info = calloc<Uint8>(8); // FILE_DISPOSITION_INFORMATION { BOOLEAN DeleteFile; }
    final iosb = calloc<Uint8>(16);
    try {
      info.value = pending ? 1 : 0;
      final status = _ntSetInformationFile(handle, iosb.cast(), info.cast(), 1, _fileDispositionInformation);
      if (status != 0) throw _error(pending ? "Can't delete the file" : "Can't keep the file", path, status);
    } finally {
      calloc.free(info);
      calloc.free(iosb);
    }
  }

  /// Closes the handle; later calls do nothing (the number could belong to
  /// another handle by then).
  void close() {
    if (_closed) return;
    _closed = true;
    _ntClose(handle);
  }
}

/// NT form of an absolute [path] (`\??\C:\...`, `\??\UNC\server\share\...`),
/// which also has no 260-character limit.
String _ntPath(String path) {
  var full = p.normalize(p.absolute(path)).replaceAll('/', r'\');
  if (full.startsWith(r'\\?\')) full = full.substring(4);
  if (full.startsWith(r'\\')) return r'\??\UNC\' + full.substring(2);
  return r'\??\' + full;
}

FileSystemException _error(String message, String path, int ntStatus) {
  final code = _rtlNtStatusToDosError(ntStatus);
  return FileSystemException(message, path, OSError(_systemMessage(code), code));
}

String _systemMessage(int code) {
  final buffer = calloc<Uint16>(512);
  try {
    final length = _formatMessageW(
      _formatMessageFromSystem | _formatMessageIgnoreInserts,
      nullptr,
      code,
      0,
      buffer.cast(),
      512,
      nullptr,
    );
    return length == 0 ? 'Windows error $code' : buffer.cast<Utf16>().toDartString(length: length).trim();
  } finally {
    calloc.free(buffer);
  }
}

const _genericWrite = 0x40000000;
const _delete = 0x00010000;
const _synchronize = 0x00100000;
const _objCaseInsensitive = 0x40;
const _fileAttributeNormal = 0x80;
const _fileShareRead = 0x1;
const _fileCreate = 2;
const _fileSynchronousIoNonAlert = 0x20;
const _fileNonDirectoryFile = 0x40;
const _fileDeleteOnClose = 0x1000;
const _fileOpenReparsePoint = 0x00200000;
const _fileDispositionInformation = 13;
const _statusDiskFull = 0xC000007F;
const _formatMessageFromSystem = 0x1000;
const _formatMessageIgnoreInserts = 0x200;

final _ntdll = DynamicLibrary.open('ntdll.dll');
final _kernel32 = DynamicLibrary.open('kernel32.dll');

final _ntCreateFile = _ntdll
    .lookupFunction<
      Int32 Function(
        Pointer<IntPtr>,
        Uint32,
        Pointer<Void>,
        Pointer<Void>,
        Pointer<Void>,
        Uint32,
        Uint32,
        Uint32,
        Uint32,
        Pointer<Void>,
        Uint32,
      ),
      int Function(
        Pointer<IntPtr>,
        int,
        Pointer<Void>,
        Pointer<Void>,
        Pointer<Void>,
        int,
        int,
        int,
        int,
        Pointer<Void>,
        int,
      )
    >('NtCreateFile');
final _ntWriteFile = _ntdll
    .lookupFunction<
      Int32 Function(
        IntPtr,
        IntPtr,
        Pointer<Void>,
        Pointer<Void>,
        Pointer<Void>,
        Pointer<Void>,
        Uint32,
        Pointer<Void>,
        Pointer<Void>,
      ),
      int Function(
        int,
        int,
        Pointer<Void>,
        Pointer<Void>,
        Pointer<Void>,
        Pointer<Void>,
        int,
        Pointer<Void>,
        Pointer<Void>,
      )
    >('NtWriteFile');
final _ntFlushBuffersFile = _ntdll
    .lookupFunction<Int32 Function(IntPtr, Pointer<Void>), int Function(int, Pointer<Void>)>('NtFlushBuffersFile');
final _ntSetInformationFile = _ntdll
    .lookupFunction<
      Int32 Function(IntPtr, Pointer<Void>, Pointer<Void>, Uint32, Int32),
      int Function(int, Pointer<Void>, Pointer<Void>, int, int)
    >('NtSetInformationFile');
final _ntClose = _ntdll.lookupFunction<Int32 Function(IntPtr), int Function(int)>('NtClose');
final _rtlNtStatusToDosError = _ntdll.lookupFunction<Uint32 Function(Int32), int Function(int)>(
  'RtlNtStatusToDosError',
);
final _formatMessageW = _kernel32
    .lookupFunction<
      Uint32 Function(Uint32, Pointer<Void>, Uint32, Uint32, Pointer<Utf16>, Uint32, Pointer<Void>),
      int Function(int, Pointer<Void>, int, int, Pointer<Utf16>, int, Pointer<Void>)
    >('FormatMessageW');
