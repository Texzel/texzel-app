import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_api.dart';
import 'package:omi/integrations/texzel/review_client.dart';
import 'package:omi/pages/texzel/recording_review_page.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';

/// The four tab labels of a recording show whole on a 360, 390 and 412 dp wide phone.
void main() {
  http.Response json(Object body) => http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json'});

  ReviewClient client() {
    final mock = MockClient((req) async {
      if (req.url.path == '/api/v1/recordings/r1') {
        return json({
          'id': 'r1',
          'started_at': '2026-11-21T09:30:00+00:00',
          'duration_ms': 1440000,
          'state': 'done',
          'title': 'Training sign-ups and the report',
          'summary': 'A short summary.',
          'tags': [],
          'kind': '',
          'open_tasks': 0,
          'markers': [],
          'points': [],
          'tasks': [],
          'lines': [],
        });
      }
      if (req.url.path == '/api/v1/recordings/r1/translations') return json([]);
      return http.Response('{}', 404);
    });
    return ReviewClient(TexzelServerApi(baseUrl: 'https://texzel.example.com/', token: 'mt_x', client: mock));
  }

  // The test engine draws every letter as a wide block until a font is loaded. These are the fonts of the app.
  setUpAll(() async {
    final loader = FontLoader('Inter');
    for (final f in ['Regular', 'Medium', 'SemiBold']) {
      loader.addFont(Future.value(ByteData.sublistView(File('assets/fonts/Inter-$f.ttf').readAsBytesSync())));
    }
    await loader.load();
  });

  for (final width in [360.0, 390.0, 412.0]) {
    testWidgets('no tab label is cut off at ${width.toInt()} dp', (tester) async {
      tester.view.physicalSize = Size(width * 2, 1600);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(MaterialApp(
        theme: brandTheme(ThemeData(brightness: Brightness.dark)),
        home: RecordingReviewPage(id: 'r1', client: client()),
      ));
      await tester.pumpAndSettle();
      for (final label in ['Summary', 'Transcript', 'Translation', 'Ask']) {
        final paragraph = tester.renderObject<RenderParagraph>(find.descendant(of: find.byType(Tab), matching: find.text(label)));
        // the box the label gets is as wide as the text needs
        expect(paragraph.size.width, greaterThanOrEqualTo(paragraph.getMaxIntrinsicWidth(double.infinity) - 0.5), reason: '$label is cut off at $width dp');
      }
    });
  }
}
