import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:omi/pages/shell/when.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_api.dart';
import 'package:omi/integrations/texzel/review_client.dart';
import 'package:omi/pages/texzel/recording_review_page.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';

/// Letters are not spaced out (the Material text theme adds 0.1 to 0.5 to small text), and tabular figures are only
/// for numbers that stand in a column, because they make the hyphen of Inter as wide as a digit.
void main() {
  bool tabular(TextStyle? s) => (s?.fontFeatures ?? const []).any((f) => f == const FontFeature.tabularFigures());

  test('every style of the brand theme has letter spacing 0', () {
    for (final platform in TargetPlatform.values) {
      final t = brandTheme(ThemeData(brightness: Brightness.dark, platform: platform)).textTheme;
      final styles = {
        'displayLarge': t.displayLarge, 'displayMedium': t.displayMedium, 'displaySmall': t.displaySmall,
        'headlineLarge': t.headlineLarge, 'headlineMedium': t.headlineMedium, 'headlineSmall': t.headlineSmall,
        'titleLarge': t.titleLarge, 'titleMedium': t.titleMedium, 'titleSmall': t.titleSmall,
        'bodyLarge': t.bodyLarge, 'bodyMedium': t.bodyMedium, 'bodySmall': t.bodySmall,
        'labelLarge': t.labelLarge, 'labelMedium': t.labelMedium, 'labelSmall': t.labelSmall,
      };
      styles.forEach((name, s) => expect(s?.letterSpacing, 0, reason: '$name on $platform (null lets Material fill in its own 0.1 to 0.5)'));
    }
  });

  testWidgets('body, small and label text resolve to letter spacing 0 in a page', (tester) async {
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(
      theme: brandTheme(ThemeData(brightness: Brightness.dark)),
      home: Builder(builder: (c) {
        context = c;
        return const Scaffold(body: Text('Battery 76%'));
      }),
    ));
    expect(DefaultTextStyle.of(context).style.letterSpacing ?? 0, 0);
    final t = Theme.of(context).textTheme;
    for (final s in [t.bodySmall, t.bodyMedium, t.labelSmall, t.labelMedium, t.labelLarge]) {
      expect(s?.letterSpacing ?? 0, 0);
    }
  });

  test('the text style for facts and dates has no tabular figures, the one for a column has', () {
    expect(tabular(MC.meta), isFalse);
    expect(tabular(MC.metaNum), isTrue);
  });

  testWidgets('the date line of a task has no tabular figures', (tester) async {
    final mock = MockClient((req) async {
      http.Response json(Object body) => http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json'});
      if (req.url.path == '/api/v1/recordings/r1') {
        return json({
          'id': 'r1', 'started_at': '2026-11-21T09:30:00+00:00', 'duration_ms': 1440000, 'state': 'done', 'title': 'A', 'summary': 'S',
          'tags': [], 'kind': '', 'open_tasks': 1, 'markers': [], 'points': [],
          'tasks': [{'id': 1, 'text': 'Send the report', 'owner': 'Priya', 'due': '2026-11-27', 'done': false}],
          'lines': [],
        });
      }
      return json([]);
    });
    final client = ReviewClient(TexzelServerApi(baseUrl: 'https://texzel.example.com/', token: 'mt_x', client: mock));
    await tester.pumpWidget(MaterialApp(theme: brandTheme(ThemeData(brightness: Brightness.dark)), home: RecordingReviewPage(id: 'r1', client: client)));
    await tester.pumpAndSettle();
    final line = tester.widget<Text>(find.text('Priya  ·  ${dueWord('2026-11-27', DateTime.now())}'));
    expect(tabular(line.style), isFalse);
    expect(line.style?.letterSpacing ?? 0, 0);
  });
}
