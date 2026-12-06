import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Every GitHub Action the workflows use is pinned to a full commit SHA, so a
/// moved tag can't change what builds the release (bug #71). Local actions
/// (./...) are part of this repository and need no pin.
void main() {
  final files = [
    ...Directory('.github/workflows').listSync().whereType<File>().where((f) => f.path.endsWith('.yml')),
    ...Directory('.github/actions').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.yml')),
  ];

  test('every action is pinned to a commit SHA', () {
    final uses = <String>[];
    for (final file in files) {
      for (final match in RegExp(r'uses:\s*(\S+)').allMatches(file.readAsStringSync())) {
        uses.add(match.group(1)!);
      }
    }
    expect(uses, isNotEmpty);
    for (final use in uses.where((u) => !u.startsWith('./'))) {
      expect(use, matches(RegExp(r'^[\w.-]+/[\w./-]+@[0-9a-f]{40}$')), reason: '$use is not pinned to a SHA');
    }
  });
}
