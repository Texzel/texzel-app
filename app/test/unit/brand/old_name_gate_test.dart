import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../support/brand_scan.dart';

/// The strict gate. The previous product name is written nowhere in this repository, in a file or in a file name.
///
/// Every tracked file is read as bytes, case blind. The only text that may hold the name is the proper name of the upstream
/// project and the lines of its MIT licence and attribution (legally required). The test itself holds the name only as codes.
void main() {
  // legacy value, built from its character codes
  final old = String.fromCharCodes(const [0x6d, 0x65, 0x6d, 0x72, 0x69, 0x69]);
  final allowed = ['simplee-labs/$old', 'copyright (c) 2026 $old contributors'];

  // the git root holds app/, omi/, the README and the LICENSE
  final gitRoot = repoRoot().parent;

  List<String> tracked() {
    final r = Process.runSync('git', ['-C', gitRoot.path, 'ls-files', '-z'], stdoutEncoding: utf8);
    return (r.stdout as String).split('\u0000').where((p) => p.isNotEmpty).toList();
  }

  test('no tracked file name holds the previous name', () {
    final bad = tracked().where((p) => p.toLowerCase().contains(old)).toList();
    expect(bad, isEmpty, reason: 'File names with the previous name:\n${bad.join('\n')}');
  });

  test('no tracked file holds the previous name', () {
    final bad = <String>[];
    for (final rel in tracked()) {
      final f = File('${gitRoot.path}/$rel');
      if (!f.existsSync() || FileSystemEntity.isLinkSync(f.path)) continue;
      var text = latin1.decode(f.readAsBytesSync()).toLowerCase();
      for (final phrase in allowed) {
        text = text.replaceAll(phrase, '');
      }
      if (text.contains(old)) bad.add(rel);
    }
    expect(bad, isEmpty, reason: 'Files with the previous name:\n${bad.join('\n')}');
  });
}
