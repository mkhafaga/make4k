import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../compare/compare_view.dart';
import '../pipeline/upscale_pipeline.dart';
import '../pipeline/upscale_plan.dart';
import 'queue_controller.dart';

/// Shown while the queue is empty: where to drop images.
class DropZone extends StatelessWidget {
  const DropZone({
    super.key,
    required this.onAddImages,
    required this.onAddFolders,
    this.destination = 'next to the original',
  });

  final VoidCallback onAddImages;
  final VoidCallback onAddFolders;

  /// Where results are saved, e.g. "next to the original" or "in D:K".
  final String destination;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    // Scrolls when the window is too short for the whole card.
    return Center(
      child: SingleChildScrollView(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 560),
          margin: const EdgeInsets.all(24),
          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 48),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: scheme.outlineVariant, width: 2),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.add_photo_alternate_outlined, size: 72, color: scheme.primary),
              const SizedBox(height: 16),
              Text('Drop images or folders here', style: theme.textTheme.headlineSmall),
              const SizedBox(height: 8),
              Text(
                'Each one is upscaled with AI and saved as 4K $destination.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 24),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: onAddImages,
                    icon: const Icon(Icons.image_outlined),
                    label: const Text('Add images'),
                  ),
                  OutlinedButton.icon(
                    onPressed: onAddFolders,
                    icon: const Icon(Icons.folder_outlined),
                    label: const Text('Add folder'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The queued images.
class QueueList extends StatelessWidget {
  const QueueList({
    super.key,
    required this.controller,
    required this.onShowInFolder,
    required this.onOpen,
    this.onRedo,
    this.onShowLog,
  });

  final QueueController controller;
  final void Function(String path) onShowInFolder;
  final void Function(String path) onOpen;

  /// Makes a finished image 4K again with the settings chosen now; null while
  /// that isn't possible (during a run, no graphics card).
  final void Function(QueueItem item)? onRedo;

  /// Opens the failure log; offered on images that failed.
  final VoidCallback? onShowLog;

  @override
  Widget build(BuildContext context) {
    final items = controller.items;
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      itemCount: items.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, i) {
        final item = items[i];
        return QueueTile(
          key: ValueKey(item.path),
          item: item,
          onRemove: () => controller.remove(item),
          onCancel: controller.cancelCurrent,
          onShowInFolder: () => onShowInFolder(item.result!.outputPath),
          onOpen: () => onOpen(item.result!.outputPath),
          onCompare: () => CompareView.open(
            context,
            originalPath: item.path,
            resultPath: item.result!.outputPath,
            shape: item.result!.shape,
          ),
          onRedo: onRedo == null ? null : () => onRedo!(item),
          onShowLog: onShowLog,
        );
      },
    );
  }
}

String _plan(QueueItem item) {
  final plan = item.shapePlan!;
  final shape = describeShape(item.output.shape);
  return '${item.width} × ${item.height} → ${plan.width} × ${plan.height}${shape == null ? '' : ' ($shape)'} · '
      '${describePlan(plan.aiPasses)}';
}

/// One line about the image: its plan, progress, result or problem.
String describeItem(QueueItem item) {
  switch (item.state) {
    case QueueItemState.reading:
      return 'Reading…';
    case QueueItemState.unreadable:
      return item.error ?? "Can't read this image";
    case QueueItemState.ready:
      return _plan(item);
    case QueueItemState.working:
      final percent = '${(item.progress * 100).round()}%';
      return switch (item.stage) {
        UpscaleStage.upscaling => 'Upscaling with AI… $percent',
        UpscaleStage.restoringFaces => 'Restoring faces…',
        UpscaleStage.saving => 'Saving the 4K image…',
        _ => 'Preparing…',
      };
    case QueueItemState.done:
      final r = item.result!;
      final faces = switch (r.facesRestored) {
        _ when r.faceError != null => ' · faces not restored (error)',
        null || 0 => '',
        1 => ' · 1 face restored',
        final n => ' · $n faces restored',
      };
      final note = r.note == null ? '' : ' · ${r.note}';
      return 'Saved as ${p.basename(r.outputPath)} · ${r.width} × ${r.height}$faces$note';
    case QueueItemState.failed:
      return item.error ?? 'Failed';
    case QueueItemState.cancelled:
      return 'Cancelled · ${_plan(item)}';
  }
}

class QueueTile extends StatelessWidget {
  const QueueTile({
    super.key,
    required this.item,
    required this.onRemove,
    required this.onCancel,
    required this.onShowInFolder,
    required this.onOpen,
    required this.onCompare,
    this.onRedo,
    this.onShowLog,
  });

  final QueueItem item;
  final VoidCallback onRemove;
  final VoidCallback onCancel;
  final VoidCallback onShowInFolder;
  final VoidCallback onOpen;
  final VoidCallback? onShowLog;

  /// Opens the before/after view (finished images only).
  final VoidCallback onCompare;

  /// Makes the image 4K again (finished images only); null disables it.
  final VoidCallback? onRedo;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final state = item.state;
    final isError = state == QueueItemState.unreadable || state == QueueItemState.failed;
    final working = state == QueueItemState.working;

    final Widget? badge = switch (state) {
      QueueItemState.done => Icon(Icons.check_circle, color: scheme.primary, size: 20),
      QueueItemState.failed || QueueItemState.unreadable => Icon(Icons.error, color: scheme.error, size: 20),
      _ => null,
    };

    return Material(
      color: working ? scheme.secondaryContainer.withValues(alpha: 0.5) : scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Row(
          children: [
            if (state == QueueItemState.done)
              Tooltip(
                message: 'Compare with the original',
                child: InkWell(
                  key: const ValueKey('compare-thumbnail'),
                  onTap: onCompare,
                  borderRadius: BorderRadius.circular(8),
                  mouseCursor: SystemMouseCursors.click,
                  child: _Thumbnail(path: item.path),
                ),
              )
            else
              _Thumbnail(path: item.path),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(item.name, style: theme.textTheme.titleSmall, overflow: TextOverflow.ellipsis),
                      ),
                      if (badge != null) ...[const SizedBox(width: 8), badge],
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    describeItem(item),
                    style: theme.textTheme.bodySmall?.copyWith(color: isError ? scheme.error : scheme.onSurfaceVariant),
                  ),
                  if (working) ...[
                    const SizedBox(height: 8),
                    LinearProgressIndicator(value: item.progress, borderRadius: BorderRadius.circular(4)),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (working)
              IconButton(
                tooltip: 'Cancel this image',
                onPressed: onCancel,
                icon: const Icon(Icons.stop_circle_outlined),
              )
            else if (state == QueueItemState.done) ...[
              IconButton(tooltip: 'Compare', onPressed: onCompare, icon: const Icon(Icons.compare)),
              IconButton(
                tooltip: 'Redo with the settings chosen now',
                onPressed: onRedo,
                icon: const Icon(Icons.refresh),
              ),
              IconButton(tooltip: 'Open', onPressed: onOpen, icon: const Icon(Icons.open_in_new)),
              IconButton(tooltip: 'Show in folder', onPressed: onShowInFolder, icon: const Icon(Icons.folder_open)),
              IconButton(tooltip: 'Remove', onPressed: onRemove, icon: const Icon(Icons.close)),
            ] else ...[
              if (isError && onShowLog != null)
                IconButton(tooltip: 'Show log', onPressed: onShowLog, icon: const Icon(Icons.description_outlined)),
              IconButton(tooltip: 'Remove', onPressed: onRemove, icon: const Icon(Icons.close)),
            ],
          ],
        ),
      ),
    );
  }
}

class _Thumbnail extends StatelessWidget {
  const _Thumbnail({required this.path});

  final String path;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: SizedBox.square(
        dimension: 64,
        child: Image.file(
          File(path),
          cacheWidth: 128, // decode small: thumbnails of 50 MP photos stay cheap
          fit: BoxFit.cover,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => ColoredBox(
            color: scheme.surfaceContainerHighest,
            child: Icon(Icons.image_not_supported_outlined, color: scheme.outline),
          ),
        ),
      ),
    );
  }
}
