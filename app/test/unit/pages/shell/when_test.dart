import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/pages/shell/when.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final now = DateTime(2026, 12, 14, 15); // a Monday

  group('days', () {
    test('Today, Yesterday and Tomorrow, then the short form of the web app', () {
      expect(dayWord(DateTime(2026, 12, 14, 1), now), 'Today');
      expect(dayWord(DateTime(2026, 12, 13, 23), now), 'Yesterday');
      expect(dayWord(DateTime(2026, 12, 15), now), 'Tomorrow');
      expect(dayWord(DateTime(2026, 11, 27), now), 'Fri 27 Nov');
      expect(dayWord(DateTime(2026, 12, 4), now), 'Fri 4 Dec');
    });

    test('the year comes only when it is another year', () {
      expect(dayWord(DateTime(2025, 11, 27), now), 'Thu 27 Nov 2025');
      expect(dayWord(DateTime(2027, 1, 3), now), 'Sun 3 Jan 2027');
    });

    test('a date is never shown as 2026-11-27', () {
      for (final d in [DateTime(2026, 11, 27), DateTime(2026, 12, 14), DateTime(2025, 1, 2)]) {
        expect(dayWord(d, now), isNot(matches(RegExp(r'\d{4}-\d{2}-\d{2}'))));
      }
    });
  });

  group('due', () {
    test('a late task that is not done says Overdue, with the day', () {
      expect(dueWord('2026-11-20', now), 'Overdue Fri 20 Nov');
      expect(dueWord('2026-12-13', now), 'Overdue Sun 13 Dec');
      expect(isOverdue('2026-11-20', now), isTrue);
    });

    test('a done task is not overdue, and a day to come says Due', () {
      expect(dueWord('2026-11-20', now, done: true), 'Due Fri 20 Nov');
      expect(dueWord('2026-12-14', now), 'Due Today');
      expect(dueWord('2026-12-15', now), 'Due Tomorrow');
      expect(dueWord('2026-12-24', now), 'Due Thu 24 Dec');
      expect(isOverdue('2026-12-14', now), isFalse);
    });

    test('a text that is not a day is shown as it came, and empty stays empty', () {
      expect(dueWord('', now), '');
      expect(dueWord('soon', now), 'Due soon');
    });
  });

  group('the one time format', () {
    setUp(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
        (_) async => null,
      );
      SharedPreferences.setMockInitialValues({});
      await SharedPreferencesUtil.init();
    });

    test('follows the setting the owner chose in the app', () {
      final prefs = SharedPreferencesUtil();
      prefs.use24HourTime = true;
      expect(MC.clock(DateTime(2026, 11, 21, 14, 40)), '14:40');
      prefs.use24HourTime = false;
      expect(MC.clock(DateTime(2026, 11, 21, 14, 40)), '2:40 PM');
      expect(MC.clock(DateTime(2026, 11, 21, 0, 5)), '12:05 AM');
      expect(MC.clock(DateTime(2026, 11, 21, 12, 0)), '12:00 PM');
    });

    test('without a choice, the phone setting decides', () {
      expect(SharedPreferencesUtil().hasTimeFormatSetting, isFalse);
      // The test phone is 12 hour unless it says otherwise.
      final expected = TestWidgetsFlutterBinding.instance.platformDispatcher.alwaysUse24HourFormat ? '14:40' : '2:40 PM';
      expect(MC.clock(DateTime(2026, 11, 21, 14, 40)), expected);
    });
  });
}
