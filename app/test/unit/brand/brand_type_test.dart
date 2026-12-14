import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/brand/brand_type.dart';
import 'package:omi/brand/texzel_mark.dart';

void main() {
  group('font scale', () {
    test('follows the per script table', () {
      expect(BrandScript.fontScale('ar'), 1.1);
      expect(BrandScript.fontScale('fa'), 1.1);
      expect(BrandScript.fontScale('km'), 0.95);
      expect(BrandScript.fontScale('am'), 0.95);
      expect(BrandScript.fontScale('ti'), 0.95);
      expect(BrandScript.fontScale('chr'), 0.9);
    });

    test('Sinhala is not scaled again, it is baked into the font', () {
      expect(BrandScript.fontScale('si'), 1.0);
      expect(BrandScript.fontScale('sin'), 1.0);
    });

    test('Latin, Tamil and unknown languages keep 1.0', () {
      for (final l in ['en', 'ta', 'hi', null, '', 'xx']) {
        expect(BrandScript.fontScale(l), 1.0, reason: '$l');
      }
    });

    test('reads three letter codes and region tags', () {
      expect(BrandScript.fontScale('ara'), 1.1);
      expect(BrandScript.fontScale('ar-EG'), 1.1);
      expect(BrandScript.fontScale('FA_IR'), 1.1);
    });
  });

  group('direction', () {
    test('right to left languages', () {
      for (final l in ['ar', 'fa', 'ur', 'ps', 'sd', 'ug', 'ckb', 'he', 'yi', 'dv', 'pa-Arab', 'heb']) {
        expect(BrandScript.direction(l), TextDirection.rtl, reason: l);
      }
    });

    test('left to right languages', () {
      for (final l in ['en', 'ta', 'si', 'pa', 'zh-Hans']) {
        expect(BrandScript.direction(l), TextDirection.ltr, reason: l);
      }
    });

    test('unknown language gives no direction', () {
      expect(BrandScript.direction(null), isNull);
      expect(BrandScript.direction(''), isNull);
    });
  });

  group('line height', () {
    test('uses the script table', () {
      expect(BrandScript.lineHeight('en'), 26);
      expect(BrandScript.lineHeight('ar'), 30);
      expect(BrandScript.lineHeight('ur'), 40);
      expect(BrandScript.lineHeight('ta'), 28);
      expect(BrandScript.lineHeight('si'), 28);
      expect(BrandScript.lineHeight('km'), 30);
    });

    test('the tallest script in a segment wins', () {
      expect(BrandScript.tallestLine(['en', 'ta']), 28);
      expect(BrandScript.tallestLine(['en', 'ur', 'ta']), 40);
      expect(BrandScript.tallestLine(['en']), 26);
    });

    test('text style and strut give the same line height in pixels', () {
      for (final l in ['en', 'ta', 'ar', 'km', 'chr']) {
        final style = BrandScript.transcriptStyle(l);
        final strut = BrandScript.transcriptStrut(l);
        expect(style.fontSize! * style.height!, closeTo(BrandScript.lineHeight(l), 0.001), reason: l);
        expect(strut.fontSize! * strut.height!, closeTo(BrandScript.lineHeight(l), 0.001), reason: l);
        expect(strut.forceStrutHeight, isTrue);
      }
    });

    test('Arabic text is 17.6 px, Cherokee 14.4 px', () {
      expect(BrandScript.transcriptStyle('ar').fontSize, closeTo(17.6, 0.001));
      expect(BrandScript.transcriptStyle('chr').fontSize, closeTo(14.4, 0.001));
    });
  });

  test('isolate wraps a name in U+2068 and U+2069', () {
    expect(BrandScript.isolate('عمر').codeUnits.first, 0x2068);
    expect(BrandScript.isolate('عمر').codeUnits.last, 0x2069);
    expect(BrandScript.isolate(''), '');
  });

  testWidgets('an Arabic segment is right to left and the row around it stays left to right', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Directionality(
        textDirection: TextDirection.ltr,
        child: Row(children: [Expanded(child: SegmentText('Priya قال شيئا', language: 'ar'))]),
      ),
    ));
    final text = tester.widget<Text>(find.text('Priya قال شيئا'));
    expect(text.textDirection, TextDirection.rtl);
    final row = tester.widget<Row>(find.byType(Row));
    expect(row.textDirection, isNull);
  });

  group('mark size switch', () {
    test('colour mark from 32 px', () {
      expect(markVariantFor(32), MarkVariant.colour);
      expect(markVariantFor(48), MarkVariant.colour);
      expect(markVariantFor(128), MarkVariant.colour);
    });

    test('plain TZ below 32 px, on the 16 grid up to 20 and the 22 grid above', () {
      expect(markVariantFor(31.9), MarkVariant.small22);
      expect(markVariantFor(24), MarkVariant.small22);
      expect(markVariantFor(22), MarkVariant.small22);
      expect(markVariantFor(20), MarkVariant.small16);
      expect(markVariantFor(16), MarkVariant.small16);
    });

    testWidgets('the widget paints the variant of its size and forces one colour on request', (tester) async {
      Future<MarkPainter> painterFor(Widget w) async {
        await tester.pumpWidget(Directionality(textDirection: TextDirection.ltr, child: w));
        final paint = tester.widget<CustomPaint>(find.descendant(of: find.byType(TexzelMark), matching: find.byType(CustomPaint)));
        return paint.painter! as MarkPainter;
      }

      expect((await painterFor(const TexzelMark(size: 32))).variant, MarkVariant.colour);
      expect((await painterFor(const TexzelMark(size: 24))).variant, MarkVariant.small22);
      expect((await painterFor(const TexzelMark(size: 64, color: Colors.black))).variant, MarkVariant.small22);
    });
  });
}
