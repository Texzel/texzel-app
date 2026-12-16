import 'package:flutter_test/flutter_test.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';

void main() {
  group('MC.length, the one format of a length', () {
    test('under a minute says seconds', () {
      expect(MC.length(45000), '45 s');
      expect(MC.length(0), '0 s');
    });

    test('whole minutes say only minutes', () {
      expect(MC.length(24 * 60000), '24 min');
    });

    test('minutes with seconds say both', () {
      expect(MC.length(10 * 60000 + 20000), '10 min 20 s');
    });

    test('an hour or more says hours and minutes', () {
      expect(MC.length(119 * 60000), '1 h 59 min');
      expect(MC.length(2 * 3600000), '2 h');
    });

    test('a length is rounded to the second', () {
      expect(MC.length(59600), '1 min');
    });
  });
}
