import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:make4k/engine/engine_service.dart';
import 'package:make4k/main.dart';
import 'package:make4k/pipeline/upscale_pipeline.dart';
import 'package:make4k/platform/native_bridge.dart';
import 'package:make4k/queue/failure_log.dart';
import 'package:make4k/queue/queue_controller.dart';
import 'package:path/path.dart' as p;

class _FakeEngine extends EngineService {
  _FakeEngine(this.status, {this.faces = true}) : super(engineDir: 'unused');

  final EngineStatus status;
  final bool faces;

  @override
  bool get facesInstalled => faces;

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

  final shown = <String>[];
  final opened = <String>[];

  @override
  Future<void> showInFolder(String path) async => shown.add(path);

  @override
  Future<void> openFile(String path) async => opened.add(path);

  String version = '1.4.2+7';

  @override
  Future<String> appVersion() async => version;
}

/// Finishes every image at once.
class _InstantUpscaler implements Upscaler {
  final boosts = <bool>[];
  final models = <UpscaleModel>[];
  final faces = <bool>[];

  /// Errors to throw, by file name.
  final failures = <String, Object>{};

  /// Note to return, by file name.
  final notes = <String, String>{};

  @override
  Future<UpscaleResult> run(
    String inputPath, {
    required UpscaleModel model,
    required int gpuId,
    UpscaleProgress? onProgress,
    CancelToken? cancel,
    bool detailBoost = true,
    bool restoreFaces = false,
  }) async {
    boosts.add(detailBoost);
    models.add(model);
    faces.add(restoreFaces);
    onProgress?.call(UpscaleStage.upscaling, 0.5);
    final failure = failures[p.basename(inputPath)];
    if (failure != null) throw failure;
    return UpscaleResult(
      outputPath: p.join(p.dirname(inputPath), '${p.basenameWithoutExtension(inputPath)}_4K.png'),
      sourceWidth: 64,
      sourceHeight: 48,
      width: 3840,
      height: 2880,
      aiPasses: 2,
      facesRestored: restoreFaces ? 2 : null,
      note: notes[p.basename(inputPath)],
    );
  }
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

  late _InstantUpscaler upscaler;

  Future<void> pumpApp(
    WidgetTester tester, {
    EngineStatus? status,
    bool faces = true,
    FailureLog? log,
    NativeHost? nativeHost,
  }) async {
    upscaler = _InstantUpscaler();
    tester.view
      ..physicalSize = const Size(1100, 800)
      ..devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      Make4KApp(
        engine: _FakeEngine(status ?? EngineStatus.missing(), faces: faces),
        upscaler: upscaler,
        host: nativeHost ?? host,
        // Run file work inline: isolates don't advance under the test clock.
        queue: QueueController(background: <R>(work) async => work(), log: log),
      ),
    );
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

  testWidgets('files from Explorer (one process each) are added together, not started', (tester) async {
    // The real bridge, with the runner side played by the test (S4.3).
    const channel = MethodChannel('make4k/native');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    void fromRunner(List<String> paths) => messenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(MethodCall('filesOpened', paths)),
      (_) {},
    );

    final a = makePng('a.png', 640, 480), b = makePng('b.png', 640, 480);
    final notes = p.join(tmp.path, 'notes.txt');
    File(notes).writeAsStringSync('hi');
    final bridge = NativeBridge(initialPaths: [a]);
    await pumpApp(
      tester,
      status: EngineStatus.fromDevices(const [GpuDevice(0, 'NVIDIA GeForce RTX 4070')]),
      nativeHost: bridge,
    );

    fromRunner([b]);
    await tester.pump(const Duration(milliseconds: 100));
    fromRunner([a]);
    fromRunner([notes]);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('a.png'), findsNothing, reason: 'still gathering the burst');

    await tester.pump(const Duration(milliseconds: 400));
    await settle(tester);
    expect(find.text('a.png'), findsOneWidget);
    expect(find.text('b.png'), findsOneWidget);
    expect(find.text('2 images'), findsOneWidget);
    // One note for the whole burst.
    expect(find.text('1 file skipped (not an image) · 1 already in the list'), findsOneWidget);
    // Added to the list only: the user presses Make 4K.
    expect(upscaler.models, isEmpty);
    final makeButton = find.ancestor(of: find.text('Make 4K'), matching: find.bySubtype<ButtonStyleButton>());
    expect(tester.widget<ButtonStyleButton>(makeButton).onPressed, isNotNull);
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

  const gpu = [GpuDevice(1, 'NVIDIA GeForce RTX 4070 Laptop GPU')];

  testWidgets('Make 4K is disabled without a GPU', (tester) async {
    host.nextPick = [makePng('a.png', 64, 48)];
    await pumpApp(tester, status: EngineStatus.fromDevices(const []));
    await tester.tap(find.text('Add images'));
    await settle(tester);
    final button = tester.widget<ButtonStyleButton>(
      find.ancestor(of: find.text('Make 4K'), matching: find.bySubtype<ButtonStyleButton>()),
    );
    expect(button.onPressed, isNull);
  });

  testWidgets('Make 4K processes the list and offers the results', (tester) async {
    host.nextPick = [makePng('a.png', 64, 48), makePng('b.png', 64, 48)];
    await pumpApp(tester, status: EngineStatus.fromDevices(gpu));
    await tester.tap(find.text('Add images'));
    await settle(tester);

    await tester.tap(find.text('Make 4K'));
    await settle(tester);

    expect(find.text('Saved as a_4K.png · 3840 × 2880'), findsOneWidget);
    expect(find.text('Saved as b_4K.png · 3840 × 2880'), findsOneWidget);
    expect(find.text('2 images saved as 4K'), findsOneWidget);

    await tester.tap(find.byTooltip('Show in folder').first);
    await tester.tap(find.byTooltip('Open').last);
    expect(host.shown.single, endsWith('a_4K.png'));
    expect(host.opened.single, endsWith('b_4K.png'));

    // Nothing left to do: the button is disabled until new images are added.
    final button = tester.widget<ButtonStyleButton>(
      find.ancestor(of: find.text('Make 4K'), matching: find.bySubtype<ButtonStyleButton>()),
    );
    expect(button.onPressed, isNull);
  });

  testWidgets('failed images show their reason and offer the log; the rest still run', (tester) async {
    final log = FailureLog(p.join(tmp.path, 'make4k.log'));
    host.nextPick = [makePng('a.png', 64, 48), makePng('b.gif', 64, 48)];
    await pumpApp(tester, status: EngineStatus.fromDevices(gpu), log: log);
    upscaler.failures['a.png'] = EngineException('AI engine failed (exit code -1)', 'crash');
    upscaler.notes['b.gif'] = 'first frame only (animated image, 3 frames)';
    await tester.tap(find.text('Add images'));
    await settle(tester);
    await tester.tap(find.text('Make 4K'));
    await settle(tester);

    expect(find.text('AI engine failed (exit code -1)'), findsOneWidget);
    expect(find.text('Saved as b_4K.png · 3840 × 2880 · first frame only (animated image, 3 frames)'), findsOneWidget);
    expect(find.text('1 image saved as 4K · 1 failed'), findsOneWidget);
    expect(find.byTooltip('Show log'), findsOneWidget, reason: 'only on the failed image');
    await tester.tap(find.byTooltip('Show log'));
    expect(host.opened.single, log.path);
  });

  testWidgets('Detail boost is on by default and can be turned off', (tester) async {
    host.nextPick = [makePng('a.png', 64, 48)];
    await pumpApp(tester, status: EngineStatus.fromDevices(gpu));
    await tester.tap(find.text('Add images'));
    await settle(tester);

    final chip = find.widgetWithText(FilterChip, 'Detail boost');
    expect(tester.widget<FilterChip>(chip).selected, isTrue);
    await tester.tap(find.text('Make 4K'));
    await settle(tester);

    await tester.tap(chip);
    await tester.pump();
    expect(tester.widget<FilterChip>(chip).selected, isFalse);
    host.nextPick = [makePng('b.png', 64, 48)];
    await tester.tap(find.text('Add images'));
    await settle(tester);
    await tester.tap(find.text('Make 4K'));
    await settle(tester);

    expect(upscaler.boosts, [true, false]);
  });

  testWidgets('the chosen model is used for the run', (tester) async {
    host.nextPick = [makePng('a.png', 64, 48)];
    await pumpApp(tester, status: EngineStatus.fromDevices(gpu));
    await tester.tap(find.text('Add images'));
    await settle(tester);

    await tester.tap(find.text('Make 4K'));
    await settle(tester);
    await tester.tap(find.text('Natural'));
    await tester.pump();
    host.nextPick = [makePng('b.png', 64, 48)];
    await tester.tap(find.text('Add images'));
    await settle(tester);
    await tester.tap(find.text('Make 4K'));
    await settle(tester);
    await tester.tap(find.text('Art'));
    await tester.pump();
    host.nextPick = [makePng('c.png', 64, 48)];
    await tester.tap(find.text('Add images'));
    await settle(tester);
    await tester.tap(find.text('Make 4K'));
    await settle(tester);

    expect(upscaler.models, [UpscaleModel.photo, UpscaleModel.natural, UpscaleModel.art]);
  });

  testWidgets('Restore faces is off by default and can be turned on', (tester) async {
    host.nextPick = [makePng('a.png', 64, 48)];
    await pumpApp(tester, status: EngineStatus.fromDevices(gpu));
    await tester.tap(find.text('Add images'));
    await settle(tester);

    final chip = find.widgetWithText(FilterChip, 'Restore faces');
    expect(tester.widget<FilterChip>(chip).selected, isFalse);
    await tester.tap(find.text('Make 4K'));
    await settle(tester);
    expect(find.text('Saved as a_4K.png · 3840 × 2880'), findsOneWidget);

    await tester.tap(chip);
    await tester.pump();
    host.nextPick = [makePng('b.png', 64, 48)];
    await tester.tap(find.text('Add images'));
    await settle(tester);
    await tester.tap(find.text('Make 4K'));
    await settle(tester);

    expect(upscaler.faces, [false, true]);
    expect(find.text('Saved as b_4K.png · 3840 × 2880 · 2 faces restored'), findsOneWidget);
  });

  testWidgets('Restore faces is unavailable when its files are missing', (tester) async {
    host.nextPick = [makePng('a.png', 64, 48)];
    await pumpApp(tester, status: EngineStatus.fromDevices(gpu), faces: false);
    await tester.tap(find.text('Add images'));
    await settle(tester);
    final chip = tester.widget<FilterChip>(find.widgetWithText(FilterChip, 'Restore faces'));
    expect(chip.onSelected, isNull);
    expect(chip.selected, isFalse);
  });

  group('version', () {
    testWidgets('the About button shows the version from the runner', (tester) async {
      await pumpApp(tester);
      await tester.pump();
      expect(find.byTooltip('About Make4K 1.4.2'), findsOneWidget);
      expect(find.byTooltip('Make4K 1.4.2'), findsOneWidget);

      await tester.tap(find.byTooltip('About Make4K 1.4.2'));
      await tester.pumpAndSettle();
      expect(find.text('1.4.2 (build 7)'), findsOneWidget);
      expect(find.textContaining('NerdyApps'), findsOneWidget);
    });

    testWidgets('an unknown version still gives a working About box', (tester) async {
      host.version = '';
      await pumpApp(tester);
      await tester.pump();
      await tester.tap(find.byTooltip('About Make4K'));
      await tester.pumpAndSettle();
      expect(find.text('unknown version'), findsOneWidget);
    });

    testWidgets('the About button is there with images in the list too', (tester) async {
      host.nextPick = [makePng('a.png', 64, 48)];
      await pumpApp(tester);
      await tester.tap(find.text('Add images'));
      await settle(tester);
      expect(find.byTooltip('About Make4K 1.4.2'), findsOneWidget);
    });
  });

  group('engine status', () {
    testWidgets('shows the dedicated GPU in use', (tester) async {
      await pumpApp(
        tester,
        status: EngineStatus.fromDevices(const [
          GpuDevice(0, 'AMD Radeon(TM) 890M Graphics'),
          GpuDevice(1, 'NVIDIA GeForce RTX 4070 Laptop GPU'),
        ]),
      );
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
