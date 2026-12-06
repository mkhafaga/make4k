import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'package:flutter/material.dart';

import 'app_version.dart';
import 'engine/engine_service.dart';
import 'engine/engine_status_banner.dart';
import 'pipeline/upscale_pipeline.dart';
import 'platform/native_bridge.dart';
import 'queue/failure_log.dart';
import 'queue/queue_controller.dart';
import 'queue/queue_view.dart';
import 'settings/app_settings.dart';
import 'settings/settings_dialog.dart';

void main(List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  final engine = EngineService();
  runApp(
    Make4KApp(
      engine: engine,
      upscaler: UpscalePipeline(engine),
      // Files or folders passed on the command line (Explorer's right-click
      // "Make 4K", "Open with") are added to the list like dropped ones.
      host: NativeBridge(initialPaths: args),
      queue: QueueController(log: FailureLog.standard()),
      settings: SettingsStore.forCurrentUser(),
    ),
  );
}

class Make4KApp extends StatelessWidget {
  const Make4KApp({
    super.key,
    required this.engine,
    required this.upscaler,
    required this.host,
    required this.queue,
    this.settings,
  });

  final EngineService engine;
  final Upscaler upscaler;
  final NativeHost host;
  final QueueController queue;

  /// Where the user's choices are remembered; null remembers nothing.
  final SettingsStore? settings;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Make4K',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.system,
      theme: ThemeData(colorSchemeSeed: Colors.indigo, useMaterial3: true),
      darkTheme: ThemeData(colorSchemeSeed: Colors.indigo, brightness: Brightness.dark, useMaterial3: true),
      home: HomeScreen(engine: engine, upscaler: upscaler, host: host, queue: queue, settings: settings),
    );
  }
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.engine,
    required this.upscaler,
    required this.host,
    required this.queue,
    this.settings,
  });

  final EngineService engine;
  final Upscaler upscaler;
  final NativeHost host;
  final QueueController queue;
  final SettingsStore? settings;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  EngineStatus? _status;
  StreamSubscription<List<String>>? _drops;

  /// Model, Detail boost, Restore faces and output options, remembered
  /// across launches (S3.4).
  late AppSettings _settings = widget.settings?.load() ?? const AppSettings();
  late final bool _facesAvailable = widget.engine.facesInstalled;

  /// Pubspec version from the runner ("1.2.0+3"); "" until it arrives.
  String _version = '';

  QueueController get _queue => widget.queue;

  @override
  void initState() {
    super.initState();
    _drops = widget.host.droppedFiles.listen(_add);
    _queue.output = _settings.output; // the list shows planned work for these settings
    _queue.addListener(_changed);
    widget.engine.probe().then((s) {
      if (mounted) setState(() => _status = s);
    });
    widget.host.appVersion().then((v) {
      if (mounted) setState(() => _version = v);
    });
  }

  @override
  void dispose() {
    _drops?.cancel();
    _queue.removeListener(_changed);
    super.dispose();
  }

  void _changed() => setState(() {});

  /// Applies and saves a settings change. Settings can't change during a run.
  void _update(AppSettings s) {
    if (_queue.isRunning || s == _settings) return;
    setState(() => _settings = s);
    _queue.output = s.output;
    widget.settings?.save(s);
  }

  Future<void> _openSettings() => showDialog<void>(
    context: context,
    builder: (_) => SettingsDialog(initial: _settings, onChanged: _update, pickFolder: widget.host.pickOutputFolder),
  );

  void _snack(String text, {SnackBarAction? action}) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text), action: action));
  }

  Future<void> _add(List<String> paths) async {
    _debugTestLog(paths);
    final r = await _queue.addPaths(paths);
    if (!mounted) return;
    final notes = [
      if (r.notImages > 0) '${r.notImages} file${r.notImages == 1 ? '' : 's'} skipped (not an image)',
      if (r.duplicates > 0) '${r.duplicates} already in the list',
    ];
    if (r.added == 0 && notes.isEmpty) notes.add('No images found');
    if (notes.isNotEmpty) _snack(notes.join(' · '));
  }

  void _showAbout() {
    showAboutDialog(
      context: context,
      applicationName: 'Make4K',
      applicationVersion: versionDetails(_version),
      applicationIcon: Icon(Icons.hd_outlined, size: 40, color: Theme.of(context).colorScheme.primary),
      applicationLegalese: 'Offline AI upscaler by NerdyApps · MIT license',
    );
  }

  Future<void> _pickImages() async => _add(await widget.host.pickImages());

  Future<void> _pickFolders() async {
    final folders = await widget.host.pickFolders();
    if (folders.isNotEmpty) await _add(folders);
  }

  Future<void> _start() async {
    final gpu = _status?.selected;
    if (gpu == null) return;
    final r = await _queue.start(
      widget.upscaler,
      model: _settings.model,
      gpuId: gpu.id,
      detailBoost: _settings.detailBoost,
      restoreFaces: _settings.restoreFaces && _facesAvailable,
      output: _settings.output,
    );
    if (!mounted) return;
    final parts = [
      if (r.done > 0) '${r.done} image${r.done == 1 ? '' : 's'} saved as 4K',
      if (r.failed > 0) '${r.failed} failed',
      if (r.cancelled > 0) '${r.cancelled} cancelled',
    ];
    if (parts.isEmpty) return;
    final last = r.lastOutput;
    _snack(
      parts.join(' · '),
      action: last == null
          ? null
          : SnackBarAction(label: 'Show in folder', onPressed: () => widget.host.showInFolder(last)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final running = _queue.isRunning;
    final ready = _status?.ready ?? false;
    final canStart = ready && !running && _queue.hasPending;
    // Narrow windows: the add buttons become icons so the app bar fits.
    final compact = MediaQuery.sizeOf(context).width < 1000;

    return Scaffold(
      appBar: AppBar(
        title: Tooltip(
          message: versionLabel(_version),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.hd_outlined, color: theme.colorScheme.primary),
              const SizedBox(width: 8),
              const Flexible(child: Text('Make4K', overflow: TextOverflow.ellipsis, softWrap: false)),
            ],
          ),
        ),
        actions: [
          if (!_queue.isEmpty) ...[
            if (running)
              Center(
                child: Text(
                  'Making 4K · ${_queue.runFinished + 1} of ${_queue.runTotal}',
                  style: theme.textTheme.labelLarge,
                ),
              )
            else
              Center(
                child: Text(
                  '${_queue.items.length} image${_queue.items.length == 1 ? '' : 's'}',
                  style: theme.textTheme.labelLarge,
                ),
              ),
            const SizedBox(width: 16),
            if (compact) ...[
              IconButton(tooltip: 'Add folder', onPressed: _pickFolders, icon: const Icon(Icons.folder_outlined)),
              IconButton(tooltip: 'Add images', onPressed: _pickImages, icon: const Icon(Icons.add)),
            ] else ...[
              TextButton.icon(
                onPressed: _pickFolders,
                icon: const Icon(Icons.folder_outlined),
                label: const Text('Add folder'),
              ),
              const SizedBox(width: 4),
              TextButton.icon(onPressed: _pickImages, icon: const Icon(Icons.add), label: const Text('Add images')),
            ],
            const SizedBox(width: 4),
            if (running)
              OutlinedButton.icon(
                onPressed: _queue.cancelAll,
                icon: const Icon(Icons.stop),
                label: const Text('Cancel all'),
              )
            else ...[
              IconButton(tooltip: 'Clear list', onPressed: _queue.clear, icon: const Icon(Icons.clear_all)),
              const SizedBox(width: 4),
              Tooltip(
                message: ready ? 'Upscale every image in the list' : 'No compatible graphics card found',
                child: FilledButton.icon(
                  onPressed: canStart ? _start : null,
                  icon: const Icon(Icons.auto_awesome),
                  label: const Text('Make 4K'),
                ),
              ),
            ],
            const SizedBox(width: 4),
          ],
          IconButton(
            tooltip: running ? 'Settings (not while making 4K)' : 'Settings',
            onPressed: running ? null : _openSettings,
            icon: const Icon(Icons.settings_outlined),
          ),
          IconButton(
            tooltip: 'About ${versionLabel(_version)}',
            onPressed: _showAbout,
            icon: const Icon(Icons.info_outline),
          ),
          const SizedBox(width: 8),
        ],
        bottom: running
            ? PreferredSize(
                preferredSize: const Size.fromHeight(4),
                child: LinearProgressIndicator(value: _queue.overallProgress),
              )
            : null,
      ),
      body: _queue.isEmpty
          ? DropZone(
              onAddImages: _pickImages,
              onAddFolders: _pickFolders,
              destination: describeDestination(_settings.outputFolder),
            )
          : QueueList(
              controller: _queue,
              onShowInFolder: widget.host.showInFolder,
              onOpen: widget.host.openFile,
              onShowLog: _queue.log == null ? null : () => widget.host.openFile(_queue.log!.path),
            ),
      bottomNavigationBar: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        // Controls on one line (two in narrow windows), engine status below.
        // Not a Center: it would grow to the full window height here and
        // squeeze the list out of view.
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 16,
              runSpacing: 8,
              children: [
                SegmentedButton<UpscaleModel>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(
                      value: UpscaleModel.photo,
                      label: Text('Photo'),
                      icon: Icon(Icons.photo_camera_outlined),
                      tooltip: 'Best for phone and chat photos: cleans up noise and compression',
                    ),
                    ButtonSegment(
                      value: UpscaleModel.natural,
                      label: Text('Natural'),
                      icon: Icon(Icons.landscape_outlined),
                      tooltip: 'Best for good-quality photos: truer shapes and colours',
                    ),
                    ButtonSegment(
                      value: UpscaleModel.art,
                      label: Text('Art'),
                      icon: Icon(Icons.brush_outlined),
                      tooltip: 'Best for drawings, anime and illustrations',
                    ),
                  ],
                  selected: {_settings.model},
                  onSelectionChanged: running ? null : (s) => _update(_settings.copyWith(model: s.single)),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Tooltip(
                      message: 'Sharpen fine detail in the 4K result',
                      child: FilterChip(
                        avatar: const Icon(Icons.auto_fix_high, size: 18),
                        label: const Text('Detail boost'),
                        selected: _settings.detailBoost,
                        onSelected: running ? null : (on) => _update(_settings.copyWith(detailBoost: on)),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Tooltip(
                      message: _facesAvailable
                          ? 'Rebuild small faces with a face-restoration AI (GFPGAN)'
                          : 'Face restoration files are missing. Reinstall Make4K.',
                      child: FilterChip(
                        avatar: const Icon(Icons.face_retouching_natural, size: 18),
                        label: const Text('Restore faces'),
                        selected: _settings.restoreFaces && _facesAvailable,
                        onSelected: running || !_facesAvailable
                            ? null
                            : (on) => _update(_settings.copyWith(restoreFaces: on)),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [Flexible(child: EngineStatusBanner(status: _status))],
            ),
          ],
        ),
      ),
    );
  }
}

/// Debug builds only: with MAKE4K_TEST_LOG set to a file, each list of paths the
/// home screen adds is appended to it as one line (paths joined by "|"). Lets a
/// script check that files sent by a second Make4K process reach the running one,
/// together (tools/check_single_instance.ps1). Compiled out of release builds.
void _debugTestLog(List<String> paths) {
  if (!kDebugMode) return;
  final log = Platform.environment['MAKE4K_TEST_LOG'];
  if (log == null || log.isEmpty) return;
  File(log).writeAsStringSync('${paths.join('|')}\n', mode: FileMode.append, flush: true);
}
