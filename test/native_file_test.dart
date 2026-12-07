import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:make4k/platform/native_file.dart';
import 'package:path/path.dart' as p;

/// NativeFile (bug #97): files created new and used through their handle.
void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('make4k_native_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('creates, writes and closes a new file', () {
    final path = p.join(tmp.path, 'a.bin');
    final f = NativeFile.createNew(path);
    f.writeAll(Uint8List.fromList(List.generate(1000, (i) => i % 256)));
    f.close();
    expect(File(path).readAsBytesSync(), List.generate(1000, (i) => i % 256));
  });

  test('never opens an existing file, and says why', () {
    final path = p.join(tmp.path, 'taken.txt');
    File(path).writeAsStringSync('keep me');
    expect(
      () => NativeFile.createNew(path),
      throwsA(isA<FileSystemException>().having((e) => e.osError?.errorCode, 'code', 183)), // ERROR_ALREADY_EXISTS
    );
    expect(File(path).readAsStringSync(), 'keep me');
  });

  test('never opens through an existing junction', () {
    final target = Directory(p.join(tmp.path, 'target'))..createSync();
    final link = p.join(tmp.path, 'link');
    expect(Process.runSync('cmd', ['/c', 'mklink', '/J', link, target.path]).exitCode, 0);
    expect(() => NativeFile.createNew(link), throwsA(isA<FileSystemException>()));
    expect(target.listSync(), isEmpty);
  });

  test('a missing folder gives the Windows reason', () {
    expect(
      () => NativeFile.createNew(p.join(tmp.path, 'gone', 'a.bin')),
      throwsA(isA<FileSystemException>().having((e) => e.osError?.errorCode, 'code', 3)), // ERROR_PATH_NOT_FOUND
    );
  });

  test('setDeletePending removes only this file', () {
    final path = p.join(tmp.path, 'b.bin');
    final f = NativeFile.createNew(path)..writeAll(Uint8List(10));
    f.setDeletePending(true);
    f.close();
    expect(File(path).existsSync(), isFalse);

    final probe = p.join(tmp.path, 'probe');
    NativeFile.createNew(probe, deleteOnClose: true).close();
    expect(File(probe).existsSync(), isFalse);
  });

  test('paths longer than 260 characters work', () {
    final deep = Directory(p.join(tmp.path, 'd' * 120, 'e' * 120))..createSync(recursive: true);
    final path = p.join(deep.path, '${'n' * 40}.bin');
    expect(path.length, greaterThan(260));
    NativeFile.createNew(path)
      ..writeAll(Uint8List(3))
      ..close();
    expect(File(path).lengthSync(), 3);
  });

  // Bug #99: an interrupted save (the handle closed while delete-pending, as
  // when the app is killed) leaves no file; clearing the mark keeps it.
  test('a delete-pending file is gone if closed before the mark is cleared', () {
    final interrupted = p.join(tmp.path, 'interrupted.jpg');
    NativeFile.createNew(interrupted)
      ..setDeletePending(true)
      ..writeAll(Uint8List(100))
      ..close();
    expect(File(interrupted).existsSync(), isFalse);

    final finished = p.join(tmp.path, 'finished.jpg');
    NativeFile.createNew(finished)
      ..setDeletePending(true)
      ..writeAll(Uint8List(100))
      ..setDeletePending(false)
      ..close();
    expect(File(finished).lengthSync(), 100);
  });}
