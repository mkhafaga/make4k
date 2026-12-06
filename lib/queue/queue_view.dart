import 'dart:io';

import 'package:flutter/material.dart';

import '../pipeline/upscale_plan.dart';
import 'queue_controller.dart';

/// Shown while the queue is empty: where to drop images.
class DropZone extends StatelessWidget {
  const DropZone({super.key, required this.onAddImages, required this.onAddFolders});

  final VoidCallback onAddImages;
  final VoidCallback onAddFolders;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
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
              'Each one is upscaled with AI and saved as 4K next to the original.',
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
    );
  }
}

/// The queued images.
class QueueList extends StatelessWidget {
  const QueueList({super.key, required this.controller});

  final QueueController controller;

  @override
  Widget build(BuildContext context) {
    final items = controller.items;
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      itemCount: items.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, i) => QueueTile(
        key: ValueKey(items[i].path),
        item: items[i],
        onRemove: () => controller.remove(items[i]),
      ),
    );
  }
}

/// "1280 × 720 → 3840 × 2160 · 4× AI"
String describeItem(QueueItem item) {
  switch (item.state) {
    case QueueItemState.reading:
      return 'Reading…';
    case QueueItemState.unreadable:
      return item.error ?? "Can't read this image";
    case QueueItemState.ready:
      final out = item.outputDims!;
      return '${item.width} × ${item.height} → ${out.width} × ${out.height} · '
          '${describePlan(item.aiPasses!)}';
  }
}

class QueueTile extends StatelessWidget {
  const QueueTile({super.key, required this.item, required this.onRemove});

  final QueueItem item;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final failed = item.state == QueueItemState.unreadable;
    return Material(
      color: scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Row(
          children: [
            _Thumbnail(path: item.path),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(item.name, style: theme.textTheme.titleSmall, overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 4),
                  Text(
                    describeItem(item),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: failed ? scheme.error : scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Remove',
              onPressed: onRemove,
              icon: const Icon(Icons.close),
            ),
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
