import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../support/brand_scan.dart';

/// Lint: a user facing string must read the product name from the brand source (`lib/brand/brand.dart`),
/// never write it as a bare word. The scan covers the Dart string literals of lib/, the Kotlin string literals,
/// the Android resources and manifests, and the iOS native files. A line that has to keep the word (a stable
/// identifier, an upstream name, a stored value) is listed in `brand_allowlist.txt` with its reason.
void main() {
  final root = repoRoot();

  List<File> filesUnder(String dir, bool Function(String path) keep) {
    final d = Directory('${root.path}/$dir');
    if (!d.existsSync()) return [];
    return [
      for (final e in d.listSync(recursive: true))
        if (e is File && keep(e.path)) e,
    ]..sort((a, b) => a.path.compareTo(b.path));
  }

  String rel(File f) => f.path.substring(root.path.length + 1);

  /// Every hit as `file:line: literal`, after the allowlist.
  List<String> hitsOf(List<AllowEntry> allow) {
    final hits = <String>[];
    void check(String file, int line, String text) {
      if (!bareName.hasMatch(text)) return;
      final cover = allow.where((a) => a.covers(file, text)).toList();
      if (cover.isNotEmpty) {
        for (final a in cover) {
          a.used++;
        }
        return;
      }
      hits.add('$file:$line: "${text.replaceAll('\n', ' ')}"');
    }

    for (final f in filesUnder('lib', (p) => p.endsWith('.dart') && !p.contains('/gen/'))) {
      for (final lit in scanLiterals(f.readAsStringSync(), singleQuotes: true)) {
        check(rel(f), lit.line, lit.text);
      }
    }
    for (final f in filesUnder('android/app/src', (p) => p.endsWith('.kt'))) {
      for (final lit in scanLiterals(f.readAsStringSync(), singleQuotes: false)) {
        check(rel(f), lit.line, lit.text);
      }
    }
    for (final f in filesUnder('ios_native', (p) => p.endsWith('.swift'))) {
      for (final lit in scanLiterals(f.readAsStringSync(), singleQuotes: false)) {
        check(rel(f), lit.line, lit.text);
      }
    }
    for (final f in filesUnder('android/app/src', (p) => p.endsWith('.xml'))) {
      final text = f.readAsStringSync().replaceAllMapped(RegExp(r'<!--.*?-->', dotAll: true), (m) => '\n' * '\n'.allMatches(m.group(0)!).length);
      final lines = text.split('\n');
      for (var i = 0; i < lines.length; i++) {
        for (final m in RegExp(r'="([^"]*)"').allMatches(lines[i])) {
          check(rel(f), i + 1, m.group(1)!);
        }
        for (final m in RegExp(r'>([^<>]+)<').allMatches(lines[i])) {
          check(rel(f), i + 1, m.group(1)!);
        }
      }
    }
    return hits;
  }

  test('no user facing string writes the product name as a bare word', () {
    final allow = readAllowlist('brand_allowlist.txt');
    final hits = hitsOf(allow);
    expect(
      hits,
      isEmpty,
      reason: 'These strings write the product name instead of reading it from the brand source.\n'
          'Fix: in Dart use \${Brand.name} (import package:omi/brand/brand.dart), Brand.slug for file names, and in Kotlin '
          'use getString(R.string.app_name). If the word must stay (a stable identifier, an upstream name, a stored value), '
          'add a line with a reason to test/unit/brand/brand_allowlist.txt.\n${hits.join('\n')}',
    );
  });

  test('every allowlist entry still matches something and has a reason', () {
    final allow = readAllowlist('brand_allowlist.txt');
    hitsOf(allow);
    final stale = allow.where((a) => a.used == 0).map((a) => '${a.path}: ${a.text}').toList();
    expect(stale, isEmpty, reason: 'Remove these entries, the text is gone:\n${stale.join('\n')}');
  });

  group('the scanner', () {
    test('finds the bare word in a literal and not in a comment', () {
      const source = "// texzel in a comment\nfinal a = 'Open texzel now'; /* texzel */\nfinal b = \"texzel\";\n";
      final lits = scanLiterals(source, singleQuotes: true);
      expect(lits.map((l) => l.text), ['Open texzel now', 'texzel']);
      expect(lits.map((l) => l.line), [2, 3]);
      expect(lits.every((l) => bareName.hasMatch(l.text)), isTrue);
    });

    test('does not flag identifiers, addresses and schemes', () {
      for (final s in ['texzel_server', 'com.texzel.app/system', 'texzel://pair', 'TexzelServerApi', 'package:omi/pages/texzel/x.dart', 'texzel-url', 'texzel.example.com', 'TEXZEL_KEY', 'texzel_server']) {
        expect(bareName.hasMatch(s), isFalse, reason: s);
      }
      for (final s in ['texzel', 'the TEXZEL app', 'texzel server', 'Open texzel.', '(texzel)', 'texzel,', 'Texzel', 'Open Texzel.', 'Texzel server']) {
        expect(bareName.hasMatch(s), isTrue, reason: s);
      }
    });

    test('reads a name taken from the brand source as clean', () {
      final lits = scanLiterals("final a = '\${Brand.name} server';\n", singleQuotes: true);
      expect(lits.single.text, r'${Brand.name} server');
      expect(bareName.hasMatch(lits.single.text), isFalse);
    });

    test('keeps a nested literal inside an interpolation with its outer string', () {
      final lits = scanLiterals("final a = '\${r['reason'] ?? 'Not texzel'} end'; final b = 'x';\n", singleQuotes: true);
      expect(lits.map((l) => l.text).toList(), hasLength(2));
      expect(lits.first.text, contains('Not texzel'));
      expect(lits.last.text, 'x');
    });

    test('Kotlin: an apostrophe in a comment or a char does not start a string', () {
      const source = "// it's texzel\nval c = 'x'\nval s = \"Open texzel\"\n";
      final lits = scanLiterals(source, singleQuotes: false);
      expect(lits.map((l) => l.text), ['Open texzel']);
    });

    test('a bare word in a string fails the way the lint reports it', () {
      final hit = scanLiterals("Text('Hello texzel');", singleQuotes: true).where((l) => bareName.hasMatch(l.text));
      expect(hit, hasLength(1));
    });
  });
}
