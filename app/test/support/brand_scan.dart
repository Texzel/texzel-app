import 'dart:io';

/// The helpers of the brand tests: the string literal scanner, the bare word rule and
/// the allowlist. Used by `test/unit/brand/*`.

/// The product name (Texzel) written as a bare word: not touching a
/// letter, a digit, `_`, `-` or `/`, and not part of a dotted name (`com.texzel.app`, `texzel.example.com`) or a
/// scheme (`texzel://`, `package:texzel`). A full stop that ends a sentence (`Open Texzel.`) does not hide the name.
/// `texzel_server`, `TexzelServerApi` and `texzel-url` are identifiers. `Texzel server` and `'Texzel'` are the name.
final RegExp bareName = RegExp(r'(?<![A-Za-z0-9_\-/:])(?<![A-Za-z0-9_]\.)texzel(?![A-Za-z0-9_\-/])(?!\.[A-Za-z0-9_])(?!://)', caseSensitive: false);

/// The repo root, found from the test's working directory (`flutter test` runs in the package root).
Directory repoRoot() {
  var d = Directory.current;
  while (!File('${d.path}/pubspec.yaml').existsSync()) {
    final parent = d.parent;
    if (parent.path == d.path) throw StateError('pubspec.yaml not found above ${Directory.current.path}');
    d = parent;
  }
  return d;
}

/// One string literal: where it starts, and what is inside the quotes (with `${...}` kept).
class Literal {
  const Literal(this.line, this.text);
  final int line;
  final String text;
}

/// Reads every string literal of Dart or Kotlin [source], skipping comments. [singleQuotes] is true for Dart
/// (a single quote starts a string) and false for Kotlin (it starts a character).
List<Literal> scanLiterals(String source, {required bool singleQuotes}) {
  final out = <Literal>[];
  var i = 0;
  var line = 1;
  final n = source.length;

  // Reads the body of a string that starts at [i] (just after the opening quote). Returns the index after the closing quote.
  int readString(int start, String quote, bool triple, bool raw, int startLine, StringBuffer body) {
    var p = start;
    while (p < n) {
      final c = source[p];
      if (c == '\n') line++;
      if (!raw && c == r'\') {
        body.write(c);
        if (p + 1 < n) {
          body.write(source[p + 1]);
          if (source[p + 1] == '\n') line++;
        }
        p += 2;
        continue;
      }
      if (!raw && c == r'$' && p + 1 < n && source[p + 1] == '{') {
        // An interpolation is code: it may hold quotes of its own. Keep it in the body, find its end.
        var depth = 1;
        body.write(r'${');
        p += 2;
        while (p < n && depth > 0) {
          final d = source[p];
          if (d == '{') {
            depth++;
          } else if (d == '}') {
            depth--;
          } else if ((d == '"' || (singleQuotes && d == "'"))) {
            final inner = StringBuffer();
            final isTriple = source.startsWith(d * 3, p);
            final after = readString(p + (isTriple ? 3 : 1), d, isTriple, false, line, inner);
            body.write(inner);
            p = after;
            continue;
          } else if (d == '\n') {
            line++;
          }
          body.write(d);
          p++;
        }
        continue;
      }
      if (triple ? source.startsWith(quote * 3, p) : c == quote) {
        return p + (triple ? 3 : 1);
      }
      if (!triple && c == '\n') return p; // an unterminated string ends at the line
      body.write(c);
      p++;
    }
    return p;
  }

  while (i < n) {
    final c = source[i];
    if (c == '\n') {
      line++;
      i++;
    } else if (source.startsWith('//', i)) {
      while (i < n && source[i] != '\n') {
        i++;
      }
    } else if (source.startsWith('/*', i)) {
      i += 2;
      while (i < n && !source.startsWith('*/', i)) {
        if (source[i] == '\n') line++;
        i++;
      }
      i += 2;
    } else if (c == '"' || (singleQuotes && c == "'")) {
      final raw = singleQuotes && i > 0 && source[i - 1] == 'r' && (i < 2 || !RegExp(r'[A-Za-z0-9_]').hasMatch(source[i - 2]));
      final triple = source.startsWith(c * 3, i);
      final body = StringBuffer();
      final startLine = line;
      i = readString(i + (triple ? 3 : 1), c, triple, raw, startLine, body);
      out.add(Literal(startLine, body.toString()));
    } else {
      i++;
    }
  }
  return out;
}

/// One allowlist line: `path<TAB>text<TAB>reason`. An entry covers a hit when the file path ends with [path]
/// and the hit's literal contains [text]. Every entry needs a reason.
class AllowEntry {
  AllowEntry(this.path, this.text, this.reason);
  final String path;
  final String text;
  final String reason;
  int used = 0;

  bool covers(String file, String literal) => file.endsWith(path) && literal.contains(text);
}

List<AllowEntry> readAllowlist(String fileName) {
  final file = File('${repoRoot().path}/test/unit/brand/$fileName');
  final entries = <AllowEntry>[];
  for (final raw in file.readAsLinesSync()) {
    if (raw.trim().isEmpty || raw.startsWith('#')) continue;
    final parts = raw.split('\t');
    if (parts.length != 3 || parts.any((p) => p.trim().isEmpty)) {
      throw StateError('Bad allowlist line (need path, text and a reason, separated by tabs): $raw');
    }
    entries.add(AllowEntry(parts[0].trim(), parts[1], parts[2].trim()));
  }
  return entries;
}
