import 'dart:io';

import 'package:path/path.dart' as p;

/// Appends one line per failed image to a log file, so problems can be looked
/// into after the fact (and sent along with a bug report).
///
/// Each line is `time | file | reason | details`. When the file grows past
/// [maxBytes] it is renamed to `make4k.log.1` (replacing an older one) and a
/// new file is started, so the log never takes more than about 2 MB.
class FailureLog {
  FailureLog(this.path, {this.maxBytes = 1024 * 1024});

  /// `%LOCALAPPDATA%\Make4K\logs\make4k.log`, or the temp folder if
  /// LOCALAPPDATA isn't set.
  factory FailureLog.standard() {
    final base = Platform.environment['LOCALAPPDATA'] ?? Directory.systemTemp.path;
    return FailureLog(p.join(base, 'Make4K', 'logs', 'make4k.log'));
  }

  final String path;
  final int maxBytes;

  bool get exists => File(path).existsSync();

  /// Writes a line for [file]. Never throws: a log that can't be written must
  /// not stop the queue.
  void add(String file, String reason, [String details = '']) {
    try {
      final f = File(path);
      f.parent.createSync(recursive: true);
      if (f.existsSync() && f.lengthSync() >= maxBytes) {
        final old = File('$path.1');
        if (old.existsSync()) old.deleteSync();
        f.renameSync(old.path);
      }
      final fields = [DateTime.now().toIso8601String().split('.').first, file, reason, details].map(_oneLine);
      f.writeAsStringSync('${fields.join(' | ')}\n', mode: FileMode.append, flush: true);
    } on Object {
      // Best effort.
    }
  }

  static String _oneLine(String s) => s.trim().replaceAll(RegExp(r'\s*\r?\n\s*'), ' / ');
}
