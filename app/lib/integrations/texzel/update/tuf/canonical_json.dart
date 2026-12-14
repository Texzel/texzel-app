import 'dart:convert';
import 'dart:typed_data';

/// Canonical JSON, the form that python-tuf signs: the OLPC dialect that `securesystemslib.formats.encode_canonical` writes.
///
/// * keys of an object are sorted by Unicode code point (Python sorts `str` that way; Dart's `compareTo` sorts by UTF-16 unit, which differs above U+FFFF),
/// * no white space at all,
/// * a string escapes only the quote and the backslash. Every other character, control characters and non ASCII text included, is written as it is
///   and the result is UTF-8,
/// * a number is a whole number (no floats, no exponents),
/// * `true`, `false` and `null` in lower case.
///
/// The signature of a TUF file is over these bytes for the `signed` object, not over the bytes on the wire. Throws [FormatException] for a value that
/// the dialect cannot write (a float, a key that is not text, any other type), which python-tuf refuses too.
Uint8List canonicalJson(Object? value) {
  final out = StringBuffer();
  _write(value, out);
  return Uint8List.fromList(utf8.encode(out.toString()));
}

void _write(Object? value, StringBuffer out) {
  if (value == null) {
    out.write('null');
  } else if (value is bool) {
    out.write(value ? 'true' : 'false');
  } else if (value is int) {
    out.write(value.toString());
  } else if (value is String) {
    _string(value, out);
  } else if (value is List) {
    out.write('[');
    for (var i = 0; i < value.length; i++) {
      if (i > 0) out.write(',');
      _write(value[i], out);
    }
    out.write(']');
  } else if (value is Map) {
    final keys = value.keys.toList();
    if (keys.any((k) => k is! String)) throw const FormatException('an object key is not text');
    keys.sort((a, b) => _byCodePoint(a as String, b as String));
    out.write('{');
    for (var i = 0; i < keys.length; i++) {
      if (i > 0) out.write(',');
      _string(keys[i] as String, out);
      out.write(':');
      _write(value[keys[i]], out);
    }
    out.write('}');
  } else {
    throw FormatException('canonical JSON cannot write a ${value.runtimeType}');
  }
}

void _string(String s, StringBuffer out) {
  out.write('"');
  out.write(s.replaceAll(r'\', r'\\').replaceAll('"', r'\"'));
  out.write('"');
}

int _byCodePoint(String a, String b) {
  final x = a.runes.iterator, y = b.runes.iterator;
  while (true) {
    final hasX = x.moveNext(), hasY = y.moveNext();
    if (!hasX || !hasY) return hasX == hasY ? 0 : (hasX ? 1 : -1);
    if (x.current != y.current) return x.current < y.current ? -1 : 1;
  }
}
