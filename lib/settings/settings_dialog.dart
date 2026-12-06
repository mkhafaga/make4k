import 'dart:io';

import 'package:flutter/material.dart';

import '../pipeline/upscale_plan.dart';
import 'app_settings.dart';

/// Where the next run's results go, for short notes in the UI.
String describeDestination(String? folder) => folder == null ? 'next to the original' : 'in $folder';

/// Output settings (shape, file format, JPEG quality, output folder) and the
/// app's appearance (light, dark or like Windows). Every change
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
              Text('Shape of 4K images', style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              SegmentedButton<OutputShape>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(
                    value: OutputShape.longSide,
                    label: Text('Keep shape'),
                    icon: Icon(Icons.photo_size_select_large),
                  ),
                  ButtonSegment(value: OutputShape.fit, label: Text('Fit 16:9'), icon: Icon(Icons.fit_screen_outlined)),
                  ButtonSegment(value: OutputShape.fill, label: Text('Fill 16:9'), icon: Icon(Icons.crop)),
                ],
                selected: {_s.shape},
                onSelectionChanged: (v) => _set(_s.copyWith(shape: v.single)),
              ),
              const SizedBox(height: 6),
              Text(switch (_s.shape) {
                OutputShape.longSide => 'The longest side becomes 3840 pixels; nothing is cut off or added.',
                OutputShape.fit =>
                  'The whole image inside 3840 × 2160. The empty sides show a blurred copy of the image '
                      '(transparent for images with transparency).',
                OutputShape.fill => 'Fills 3840 × 2160 exactly; what sticks out is cut off evenly on both sides.',
              }, style: note),
              CheckboxListTile(
                key: const ValueKey('swap-portrait'),
                value: _s.swapPortrait,
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: const Text('Portrait images become 2160 × 3840'),
                subtitle: Text(
                  _s.shape == OutputShape.longSide ? 'Only for Fit and Fill.' : 'Turned upright instead of landscape.',
                ),
                onChanged: _s.shape == OutputShape.longSide
                    ? null
                    : (on) => _set(_s.copyWith(swapPortrait: on ?? true)),
              ),
              heading('Save 4K images as'),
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
              heading('Appearance'),
              SegmentedButton<ThemeMode>(
                key: const ValueKey('theme-mode'),
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(
                    value: ThemeMode.system,
                    label: Text('Like Windows'),
                    icon: Icon(Icons.brightness_auto_outlined),
                  ),
                  ButtonSegment(value: ThemeMode.light, label: Text('Light'), icon: Icon(Icons.light_mode_outlined)),
                  ButtonSegment(value: ThemeMode.dark, label: Text('Dark'), icon: Icon(Icons.dark_mode_outlined)),
                ],
                selected: {_s.themeMode},
                onSelectionChanged: (v) => _set(_s.copyWith(themeMode: v.single)),
              ),
            ],
          ),
        ),
      ),
      actions: [FilledButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Done'))],
    );
  }
}
