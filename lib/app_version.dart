/// Display helpers for the app version, which comes from pubspec.yaml as
/// "major.minor.patch+build" (see NativeHost.appVersion).
library;

/// "1.2.0+3" -> "1.2.0". Empty when the version is unknown.
String versionName(String raw) => raw.trim().split('+').first;

/// Short label for tooltips: "Make4K 1.2.0", or just "Make4K" when unknown.
String versionLabel(String raw) {
  final name = versionName(raw);
  return name.isEmpty ? 'Make4K' : 'Make4K $name';
}

/// Longer text for the About box: "1.2.0 (build 3)", "1.2.0", or
/// "unknown version" when the runner didn't report one.
String versionDetails(String raw) {
  final parts = raw.trim().split('+');
  final name = parts.first;
  if (name.isEmpty) return 'unknown version';
  final build = parts.length > 1 ? parts[1] : '';
  return build.isEmpty || build == '0' ? name : '$name (build $build)';
}
