import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:make4k/platform/native_bridge.dart';
import 'package:make4k/platform/path_batcher.dart';

/// Files forwarded by later Make4K processes (S4.3: Explorer right-click on
/// several images starts one process per file).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('make4k/native');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const burst = Duration(milliseconds: 50);

  late List<String> runnerCalls;

  setUp(() {
    runnerCalls = [];
    messenger.setMockMethodCallHandler(channel, (call) async {
      runnerCalls.add(call.method);
      return null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  /// Sends [method] from the runner to Dart, as the Windows runner does.
  Future<void> fromRunner(String method, List<String> paths) async {
    final message = const StandardMethodCodec().encodeMethodCall(MethodCall(method, paths));
    await messenger.handlePlatformMessage(channel.name, message, (_) {});
  }

  Future<void> wait(Duration d) => Future<void>.delayed(d);

  group('PathBatcher', () {
    test('a quick burst comes out as one list, in order', () async {
      final batches = <List<String>>[];
      final batcher = PathBatcher(batches.add, quiet: burst);
      batcher.add(['a.png']);
      await wait(const Duration(milliseconds: 10));
      batcher.add(['b.jpg']);
      batcher.add(['c.webp', 'd.tif']);
      expect(batches, isEmpty);
      await wait(burst * 3);
      expect(batches, [
        ['a.png', 'b.jpg', 'c.webp', 'd.tif'],
      ]);
    });

    test('bursts apart in time stay apart', () async {
      final batches = <List<String>>[];
      final batcher = PathBatcher(batches.add, quiet: burst);
      batcher.add(['a.png']);
      await wait(burst * 3);
      batcher.add(['b.png']);
      await wait(burst * 3);
      expect(batches, [
        ['a.png'],
        ['b.png'],
      ]);
    });

    test('nothing to add sends nothing', () async {
      final batches = <List<String>>[];
      PathBatcher(batches.add, quiet: burst).add(const []);
      await wait(burst * 3);
      expect(batches, isEmpty);
    });
  });

  group('NativeBridge', () {
    test('tells the runner it is ready for held files', () async {
      NativeBridge(burst: burst);
      await wait(Duration.zero);
      expect(runnerCalls, ['openFilesReady']);
    });

    test('files from several processes are added together', () async {
      final bridge = NativeBridge(burst: burst);
      final got = <List<String>>[];
      final sub = bridge.droppedFiles.listen(got.add);
      addTearDown(sub.cancel);

      await fromRunner('filesOpened', [r'C:\a\one.png']);
      await fromRunner('filesOpened', [r'C:\a\two.jpg']);
      await fromRunner('filesOpened', [r'C:\a\one.png', r'C:\b']);
      await wait(burst * 3);

      expect(got, [
        [r'C:\a\one.png', r'C:\a\two.jpg', r'C:\a\one.png', r'C:\b'],
      ]);
    });

    test('command-line files join the burst from other processes', () async {
      final bridge = NativeBridge(initialPaths: [r'C:\first.png'], burst: burst);
      final got = <List<String>>[];
      final sub = bridge.droppedFiles.listen(got.add);
      addTearDown(sub.cancel);

      await fromRunner('filesOpened', [r'C:\second.png']);
      await wait(burst * 3);

      expect(got, hasLength(1));
      expect(got.single, unorderedEquals([r'C:\first.png', r'C:\second.png']));
    });

    test('a slow start does not split the selection', () async {
      // The runner answers "openFilesReady" late (a slow first start) and sends
      // the files it held just before answering.
      messenger.setMockMethodCallHandler(channel, (call) async {
        await wait(burst * 3);
        await fromRunner('filesOpened', [r'C:\held.png']);
        return null;
      });
      final bridge = NativeBridge(initialPaths: [r'C:\own.png'], burst: burst);
      final got = <List<String>>[];
      final sub = bridge.droppedFiles.listen(got.add);
      addTearDown(sub.cancel);

      await wait(burst * 8);
      expect(got, hasLength(1));
      expect(got.single, unorderedEquals([r'C:\own.png', r'C:\held.png']));
    });

    test('files are held until the home screen listens', () async {
      final bridge = NativeBridge(initialPaths: [r'C:\early.png'], burst: burst);
      await wait(burst * 3); // the burst ends before anyone listens

      final got = <List<String>>[];
      final sub = bridge.droppedFiles.listen(got.add);
      addTearDown(sub.cancel);
      await wait(Duration.zero);

      expect(got, [
        [r'C:\early.png'],
      ]);
    });

    test('dropped files are passed on at once, not batched', () async {
      final bridge = NativeBridge(burst: const Duration(seconds: 10));
      final got = <List<String>>[];
      final sub = bridge.droppedFiles.listen(got.add);
      addTearDown(sub.cancel);

      await fromRunner('filesDropped', [r'C:\x.png', r'C:\y.png']);
      await wait(Duration.zero);

      expect(got, [
        [r'C:\x.png', r'C:\y.png'],
      ]);
    });
  });
}
