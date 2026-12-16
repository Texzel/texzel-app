import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_api.dart';
import 'package:omi/integrations/texzel/review_client.dart';
import 'package:omi/utils/audio/sync_notification.dart';
import 'package:omi/utils/other/temp.dart';
import 'package:omi/utils/other/time_utils.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Every time of day in the app has one format.
void main() {
  final at = DateTime(2026, 11, 24, 14, 30);

  Future<SharedPreferencesUtil> start([Map<String, Object> stored = const {}]) async {
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (_) async => null,
    );
    SharedPreferences.setMockInitialValues(stored);
    await SharedPreferencesUtil.init();
    return SharedPreferencesUtil();
  }

  test('the choice in the app wins, then the server, then the phone', () async {
    final prefs = await start();
    final dispatcher = TestWidgetsFlutterBinding.instance.platformDispatcher;
    addTearDown(dispatcher.clearAlwaysUse24HourTestValue);
    dispatcher.alwaysUse24HourFormatTestValue = false;
    prefs.serverTimeFormat = '24h';
    expect(fmtHourMin(at), '14:30');
    prefs.timeFormat = '12h';
    expect(fmtHourMin(at), '2:30 PM');
    prefs.timeFormat = '';
    expect(fmtHourMin(at), '14:30');
    prefs.serverTimeFormat = '12h';
    expect(fmtHourMin(at), '2:30 PM');
  });

  test('the app learns the time format of the server with the day it loads', () async {
    final prefs = await start();
    var answer = <String, Object?>{'date': '2026-11-24', 'duration_ms': 0, 'recordings': [], 'tasks': [], 'time_format': '24h'};
    final client = ReviewClient(TexzelServerApi(baseUrl: 'https://texzel.example.com/', token: 't', client: MockClient((_) async => http.Response(jsonEncode(answer), 200, headers: {'content-type': 'application/json'}))));
    await client.day(at);
    expect(fmtHourMin(at), '14:30');
    answer = {...answer, 'time_format': '12h'};
    await client.day(at);
    expect(fmtHourMin(at), '2:30 PM');
    answer = {...answer}..remove('time_format');
    await client.day(at);
    expect(prefs.serverTimeFormat, '12h');
  });

  test('a 12 hour value that an older version stored by accident is not a choice, a 24 hour value is', () async {
    expect((await start({'use24HourTime': false})).timeFormat, '');
    expect((await start({'use24HourTime': true})).timeFormat, '24h');
  });

  test('the notification and the chat times follow the choice', () async {
    final prefs = await start();
    for (final (format, shown) in [('24h', '14:30'), ('12h', '2:30 PM')]) {
      prefs.timeFormat = format;
      expect(SyncNotification.idleBodyText(lastStatusMs: at.millisecondsSinceEpoch, skipped: false, partial: false, batteryLevel: -1), contains(shown));
      expect(formatChatTimestamp(at, now: at), shown);
      expect(dayAndTime(at), 'Nov 24, $shown');
    }
  });

  test('no page writes a time format that ignores the choice', () {
    final bad = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart') || f.path.contains('/gen/')) continue;
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final l = lines[i];
        if (l.trimLeft().startsWith('//')) continue;
        final writes = RegExp(r"DateFormat(\.jm\(|\([^)]*(h:mm|HH:mm))|dateTimeFormat\('[^']*(h:mm|HH:mm)").hasMatch(l);
        if (writes && !l.contains('use24Hour') && !l.contains("'Z'")) bad.add('${f.path}:${i + 1}');
      }
    }
    expect(bad, isEmpty, reason: 'Use fmtHourMin or dayAndTime of time_utils.dart');
  });
}
