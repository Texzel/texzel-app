import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omi/integrations/texzel/update/tuf/canonical_json.dart';

import '../../../support/tuf_vectors.dart';

String hex(Uint8List b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

void main() {
  group('canonical JSON is what securesystemslib writes', () {
    final cases = (jsonDecode(File('${vectorDir.path}/canonical.json').readAsStringSync())['cases'] as List).cast<Map<String, dynamic>>();

    test('the vector file has the tricky cases', () {
      expect(cases.length, greaterThanOrEqualTo(12));
    });

    for (final c in cases) {
      test('${c['json']}', () {
        expect(hex(canonicalJson(jsonDecode(c['json'] as String))), c['canonical_hex']);
      });
    }
  });

  group('the rules of the dialect', () {
    String canon(Object? v) => utf8.decode(canonicalJson(v));

    test('keys are sorted, nothing is spaced, only quote and backslash are escaped', () {
      expect(canon({'b': 1, 'a': [true, false, null, 'x"y\\z\n']}), '{"a":[true,false,null,"x\\"y\\\\z\n"],"b":1}');
    });

    test('keys sort by code point, not by UTF-16 unit', () {
      // U+FFFF is one unit (0xFFFF), U+10000 is two (0xD800 0xDC00): by code point the second is greater, by unit it is less
      expect(canon({'\u{10000}': 1, '￿': 2}), '{"￿":2,"\u{10000}":1}');
    });

    test('a float, a key that is not text, and another type cannot be written', () {
      expect(() => canonicalJson({'a': 1.5}), throwsFormatException);
      expect(() => canonicalJson(1.0), throwsFormatException);
      expect(() => canonicalJson({1: 'a'}), throwsFormatException);
      expect(() => canonicalJson(DateTime(2026)), throwsFormatException);
    });

    test('the bytes are UTF-8', () {
      expect(canonicalJson('é'), [0x22, 0xc3, 0xa9, 0x22]);
    });
  });
}
