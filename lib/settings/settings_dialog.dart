import 'dart:io';

import 'package:flutter/material.dart';

import '../pipeline/upscale_plan.dart';
import 'app_settings.dart';

/// Where the next run's results go, for short notes in the UI.
String describeDestination(String? folder) => folder == null ? 'next to the original' : 'in $folder';

/// Output settings: file format, JPEG quality and output folder. Every change
/// is passed to [onChanged] at once (and saved there); there is no Cancel.
///
/// Model, Detail boost and Restore faces stay in the bottom bar.
class SettingsDialog extends StatefulWidget {
  const SettingsDialog({super.key, required this.initial, required this.onChanged, required this.pickFolder});

  final AppSettings initial;
  final ValueChanged<AppSettings> onChanged;

  /// Asks the user for a folder; null if cancelled.
  final Future<String?> Function() pickFolder;

  @override
  State<SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<SettingsDialog> {
  late AppSettings _s = widget.initial;

  /// The slider's value while it is being dragged (saved when released).
  double? _dragQuality;

  void _set(AppSettings s) {
    setState(() => _s = s);
    widget.onChanged(s);
  }

  Future<void> _chooseFolder() async {
    final folder = await widget.pickFolder();
    if (folder != null && mounted) _set(_s.copyWith(outputFolder: () => folder));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final note = theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    final quality = _dragQuality ?? _s.jpegQuality.toDouble();
    final jpegOff = _s.format == OutputFormat.png;
    final folder = _s.outputFolder;
    final folderMissing = folder != null && !Directory(folder).existsSync();

    Widget heading(String text) => Padding(
      padding: const EdgeInsets.only(top: 20, bottom: 8),
      child: Text(text, style: theme.textTheme.titleSmall),
    );

    return AlertDialog(
      title: const Row(children: [Icon(Icons.settings_outlined), SizedBox(width: 12), Text('Settings')]),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480, minWidth: 360),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Save 4K images as', style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              SegmentedButton<OutputFormat>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: OutputFormat.original, label: Text('Same as original')),
                  ButtonSegment(value: OutputFormat.jpeg, label: Text('JPEG')),
                  ButtonSegment(value: OutputFormat.png, label: Text('PNG')),
                ],
                selected: {_s.format},
                onSelectionChanged: (v) => _set(_s.copyWith(format: v.single)),
              ),
              const SizedBox(height: 6),
              Text(switch (_s.format) {
                OutputFormat.original => 'Photos stay JPEG; PNG and other lossless images stay PNG.',
                OutputFormat.jpeg => 'Smaller files.',
                OutputFormat.png => 'Lossless, but files are several times bigger.',
              }, style: note),
              Text('Images with transparency are always saved as PNG to keep it.', style: note),
              heading('JPEG quality'),
              Row(
                children: [
                  Expanded(
                    child: Slider(
                      value: quality,
                      min: minJpegQuality.toDouble(),
                      max: 100,
                      divisions: 100 - minJpegQuality,
                      label: quality.round().toString(),
                      onChanged: jpegOff ? null : (v) => setState(() => _dragQuality = v),
                      onChangeEnd: jpegOff
                          ? null
                          : (v) {
                              _dragQuality = null;
                              _set(_s.copyWith(jpegQuality: v.round()));
                            },
                    ),
                  ),
                  SizedBox(
                    width: 32,
                    child: Text(
                      '${quality.round()}',
                      textAlign: TextAlign.end,
                      style: theme.textTheme.titleMedium?.copyWith(color: jpegOff ? theme.disabledColor : null),
                    ),
                  ),
                ],
              ),
              Text(
                jpegOff
                    ? 'Not used: images are saved as PNG.'
                    : 'Higher keeps more fine detail; files get bigger. Default $defaultJpegQuality.',
                style: note,
              ),
              heading('Save 4K images'),
              RadioGroup<bool>(
                groupValue: folder != null,
                onChanged: (chosen) {
                  if (chosen == true) {
                    _chooseFolder();
                  } else {
                    _set(_s.copyWith(outputFolder: () => null));
                  }
                },
                child: Column(
                  children: [
                    const RadioListTile<bool>(
                      value: false,
                      contentPadding: EdgeInsets.zero,
                      title: Text('Next to the original'),
                    ),
                    RadioListTile<bool>(
                      value: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('In this folder'),
                      subtitle: folder == null
                          ? null
                          : Text(
                              folderMissing ? '$folder (folder not found)' : folder,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: folderMissing ? TextStyle(color: scheme.error) : null,
                            ),
                      secondary: OutlinedButton(onPressed: _chooseFolder, child: const Text('Choose…')),
                    ),
                  ],
                ),
              ),
              if (folder != null)
                Text(
                  "If this folder is missing or can't be written to, images fail instead of being saved elsewhere.",
                  style: note,
                ),
            ],
          ),
        ),
      ),
      actions: [FilledButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Done'))],
    );
  }
}
