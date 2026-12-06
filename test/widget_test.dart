import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:make4k/engine/engine_service.dart';
import 'package:make4k/main.dart';
import 'package:make4k/platform/native_bridge.dart';
import 'package:make4k/queue/queue_controller.dart';
import 'package:path/path.dart' as p;

class _FakeEngine extends EngineService {
  _FakeEngine(this.status) : super(engineDir: 'unused');

  final EngineStatus status;

  @override
  Future<EngineStatus> probe() async => status;
}

class _FakeHost implements NativeHost {
  List<String> nextPick = const [];
  final drops = StreamController<List<String>>.broadcast();

  @override
  Future<List<String>> pickImages() async => nextPick;

  @override
  Future<List<String>> pickFolders() async => nextPick;

  @override
  Stream<List<String>> get droppedFiles => drops.stream;
}

void main() {
  late Directory tmp;
  late _FakeHost host;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('make4k_ui_');
    host = _FakeHost();
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  String makePng(String name, int w, int h) {
    final file = p.join(tmp.path, name);
    File(file).writeAsBytesSync(img.encodePng(img.Image(width: w, height: h)));
    return file;
  }

  Future<void> pumpApp(WidgetTester tester, {EngineStatus? status}) async {
    tester.view
      ..physicalSize = const Size(1100, 800)
      ..devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(Make4KApp(
      engine: _FakeEngine(status ?? EngineStatus.missing()),
      host: host,
      // Run file work inline: isolates don't advance under the test clock.
      queue: QueueController(background: <R>(work) async => work()),
    ));
    await tester.pump();
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
  }

  testWidgets('empty queue shows the drop zone', (tester) async {
    await pumpApp(tester);
    expect(find.text('Drop images or folders here'), findsOneWidget);
    expect(find.text('Add images'), findsOneWidget);
    expect(find.text('Add folder'), findsOneWidget);
  });

  testWidgets('picked images appear with their size and planned work', (tester) async {
    host.nextPick = [makePng('tiny.png', 64, 48), makePng('hd.png', 1280, 720)];
    await pumpApp(tester);

    await tester.tap(find.text('Add images'));
    await settle(tester);

    expect(find.text('tiny.png'), findsOneWidget);
    expect(find.text('64 × 48 → 3840 × 2880 · 2 × 4× AI'), findsOneWidget);
    expect(find.text('hd.png'), findsOneWidget);
    expect(find.text('1280 × 720 → 3840 × 2160 · 4× AI'), findsOneWidget);
    expect(find.text('2 images'), findsOneWidget);
    expect(find.text('Drop images or folders here'), findsNothing);
  });

  testWidgets('dropped files are added; other files are skipped with a note', (tester) async {
    await pumpApp(tester);
    final notes = p.join(tmp.path, 'notes.txt');
    File(notes).writeAsStringSync('hi');

    host.drops.add([makePng('drop.png', 4000, 3000), notes]);
    await settle(tester);

    expect(find.text('drop.png'), findsOneWidget);
    expect(find.text('4000 × 3000 → 3840 × 2880 · resize only'), findsOneWidget);
    expect(find.text('1 file skipped (not an image)'), findsOneWidget);
  });

  testWidgets('remove and clear', (tester) async {
    host.nextPick = [makePng('a.png', 100, 100), makePng('b.png', 100, 100)];
    await pumpApp(tester);
    await tester.tap(find.text('Add images'));
    await settle(tester);

    await tester.tap(find.byTooltip('Remove').first);
    await tester.pump();
    expect(find.text('a.png'), findsNothing);
    expect(find.text('b.png'), findsOneWidget);

    await tester.tap(find.byTooltip('Clear list'));
    await tester.pump();
    expect(find.text('Drop images or folders here'), findsOneWidget);
  });

  group('engine status', () {
    testWidgets('shows the dedicated GPU in use', (tester) async {
      await pumpApp(tester, status: EngineStatus.fromDevices(const [
        GpuDevice(0, 'AMD Radeon(TM) 890M Graphics'),
        GpuDevice(1, 'NVIDIA GeForce RTX 4070 Laptop GPU'),
      ]));
      expect(find.text('AI runs on NVIDIA GeForce RTX 4070 Laptop GPU'), findsOneWidget);
    });

    testWidgets('warns when only integrated graphics are available', (tester) async {
      await pumpApp(tester, status: EngineStatus.fromDevices(const [GpuDevice(0, 'Intel(R) UHD Graphics 620')]));
      expect(find.textContaining('will be slower'), findsOneWidget);
    });

    testWidgets('explains when no GPU is found', (tester) async {
      await pumpApp(tester, status: EngineStatus.fromDevices(const []));
      expect(find.textContaining('No compatible graphics card'), findsOneWidget);
    });

    testWidgets('explains when the engine is missing', (tester) async {
      await pumpApp(tester);
      expect(find.textContaining('AI engine is missing'), findsOneWidget);
    });
  });
}
