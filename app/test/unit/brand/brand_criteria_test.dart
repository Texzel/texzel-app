import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/brand/brand_type.dart';

/// The font acceptance criteria of the brand kit.
void main() {
  testWidgets('28: a segment that mixes Latin and Tamil keeps every line the same height', (tester) async {
    const text = 'Meeting with Priya நாளை நான் வருவேன் about the budget and the plan for the next quarter, then வணக்கம் again and again';
    late List<double> heights;
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: SizedBox(
            width: 220,
            child: Builder(builder: (context) {
              final painter = TextPainter(
                text: TextSpan(text: text, style: BrandScript.transcriptStyle('ta')),
                strutStyle: BrandScript.transcriptStrut('ta'),
                textDirection: TextDirection.ltr,
                locale: const Locale('ta'),
              )..layout(maxWidth: 220);
              heights = painter.computeLineMetrics().map((m) => m.height).toList();
              return const SizedBox();
            }),
          ),
        ),
      ),
    );
    expect(heights.length, greaterThan(3));
    expect(heights.toSet().length, 1, reason: 'line heights: $heights');
    expect(heights.first, closeTo(28, 0.01));
  });

  testWidgets('29: an Arabic segment is right to left and its row chrome stays left to right', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Directionality(
          textDirection: TextDirection.ltr,
          child: Row(children: [
            Text('00:12', key: Key('time')),
            Expanded(child: SegmentText('مرحبا بكم في المكتب', language: 'ar', key: Key('segment'))),
          ]),
        ),
      ),
    );
    final text = tester.widget<Text>(find.descendant(of: find.byKey(const Key('segment')), matching: find.byType(Text)));
    expect(text.textDirection, TextDirection.rtl);
    expect(Directionality.of(tester.element(find.byKey(const Key('time')))), TextDirection.ltr);
    expect(tester.getTopLeft(find.byKey(const Key('time'))).dx, lessThan(tester.getTopLeft(find.byKey(const Key('segment'))).dx));
  });
}
