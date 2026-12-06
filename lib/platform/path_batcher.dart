import 'dart:async';

/// Gathers paths that arrive in a quick burst and hands them on as one list.
///
/// Explorer's right-click "Make 4K" on several images starts one Make4K
/// process per file; each one forwards its file to the running app on its
/// own (windows/runner/single_instance.cpp). Adding them together gives one
/// update and at most one snackbar instead of one per file.
class PathBatcher {
  PathBatcher(this.onBatch, {this.quiet = const Duration(milliseconds: 300)});

  /// Receives each burst, in arrival order.
  final void Function(List<String> paths) onBatch;

  /// A burst ends when no paths arrive for this long.
  final Duration quiet;

  final _pending = <String>[];
  Timer? _timer;

  void add(Iterable<String> paths) {
    _pending.addAll(paths);
    if (_pending.isEmpty) return;
    _timer?.cancel();
    _timer = Timer(quiet, flush);
  }

  /// Hands on what is pending now.
  void flush() {
    _timer?.cancel();
    _timer = null;
    if (_pending.isEmpty) return;
    final batch = List<String>.of(_pending);
    _pending.clear();
    onBatch(batch);
  }

  void dispose() {
    _timer?.cancel();
    _pending.clear();
  }
}
