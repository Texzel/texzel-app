import 'package:flutter/painting.dart';

/// The one brand source of the app. Every string that names the product to the owner
/// (screen text, tooltips, notification titles, the diagnostics header) is read from [Brand],
/// never typed in place. The Android app label (`resValue app_name` in `android/app/build.gradle`)
/// and the flavor names in `flavorizr.yaml` are read by Gradle, so a test checks them against this
/// file (`test/unit/brand/brand_source_test.dart`). `test/unit/brand/brand_lint_test.dart` fails
/// when a Dart string literal writes the name as a bare word instead.
///
/// To rename the product: change [Brand.current] below, then run the brand tests. They name every
/// other place that has to follow.
class BrandIdentity {
  const BrandIdentity({
    required this.name,
    required this.shortName,
    required this.slug,
    required this.domain,
    required this.markGlyph,
  });

  /// The name as written in a sentence and as the wordmark.
  final String name;

  /// The short form, for narrow places such as a notification title.
  final String shortName;

  /// The lower case token used in file names and example addresses.
  final String slug;

  /// The product domain.
  final String domain;

  /// TODO(logo): a neutral placeholder. The logo is not chosen yet. See
  /// the logo shortlist, `10-shortlist.png`. Do not draw a final mark here.
  final String markGlyph;
}

class Brand {
  Brand._();

  /// The brand the app ships with (Texzel).
  static const BrandIdentity current = BrandIdentity(
    name: 'Texzel',
    shortName: 'Texzel',
    slug: 'texzel',
    domain: 'texzel.com',
    markGlyph: '■',
  );

  static BrandIdentity _active = current;

  static BrandIdentity get active => _active;

  static String get name => _active.name;
  static String get shortName => _active.shortName;
  static String get slug => _active.slug;
  static String get domain => _active.domain;
  static String get markGlyph => _active.markGlyph;

  /// Makes [brand] the active brand. Only tests call this.
  static void useForTest(BrandIdentity brand) => _active = brand;

  /// Puts the shipped brand back. Tests call this in `tearDown`.
  static void resetForTest() => _active = current;
}

/// The colour tokens of palette A (brand-kit `tokens.json` v1.1.0), dark theme. `MC` in
/// `lib/pages/texzel/texzel_ui.dart` reads these. Ink and paper are also the two mark colours.
class BrandColors {
  BrandColors._();
  static const ink = Color(0xFF111318);
  static const paper = Color(0xFFF4F2EC);

  /// The cell and the diagonal of the mark, dots and lines. No text sits on it.
  static const accent = Color(0xFFE5482B);

  /// The fill under white text and white icons: the one primary action per view, a switch track. 4.9 to 1 with white.
  static const accentDeep = Color(0xFFCC3D20);

  /// Coral text and links on paper.
  static const accentText = Color(0xFFC2381C);

  static const app = ink;
  static const main = ink;
  static const text = paper;
}

/// The dark and light surface and text greys of the brand.
class BrandSurface {
  const BrandSurface({required this.bg, required this.raised, required this.line, required this.text, required this.text2, required this.text3});
  final Color bg;
  final Color raised;
  final Color line;
  final Color text;
  final Color text2;
  final Color text3;

  static const dark = BrandSurface(
    bg: Color(0xFF111318),
    raised: Color(0xFF1A1D23),
    line: Color(0xFF2C3038),
    text: Color(0xFFF4F2EC),
    text2: Color(0xFFB4B8C0),
    text3: Color(0xFF8A909B),
  );

  static const light = BrandSurface(
    bg: Color(0xFFF4F2EC),
    raised: Color(0xFFE9E6DD),
    line: Color(0xFFDCD8CE),
    text: Color(0xFF111318),
    text2: Color(0xFF4A4F59),
    text3: Color(0xFF5F646E),
  );
}

/// Solid pastel chips with ink text, on both themes.
class BrandTags {
  BrandTags._();
  static const coral = Color(0xFFF9D3C9);
  static const sand = Color(0xFFEFE3C2);
  static const sage = Color(0xFFD3E6D1);
  static const sky = Color(0xFFCFE0F2);
  static const all = [coral, sand, sage, sky];
}

/// Language labels and speaker accents. `dark` is for the dark theme, `lightText` for text on paper.
class BrandLanguageColors {
  BrandLanguageColors._();
  static const taDark = Color(0xFFF28B6B);
  static const siDark = Color(0xFFE8C35A);
  static const enDark = Color(0xFF6FB3F2);
  static const taLight = Color(0xFFB4401C);
  static const siLight = Color(0xFF8A6400);
  static const enLight = Color(0xFF1F64A8);
}

/// The font families of the brand. Flutter falls back per letter, so the list order matters:
/// Inter first, then the two bundled scripts, then the platform fonts for every other script.
class BrandFonts {
  BrandFonts._();
  static const ui = 'Inter';
  static const tamil = 'Noto Sans Tamil';
  static const sinhala = 'Texzel Sinhala';
  static const fallback = [tamil, sinhala, 'Noto Sans Arabic', 'Noto Nastaliq Urdu', 'Noto Sans'];
}

/// Radius tokens: chips 4, buttons, inputs, rows and menus 6, dialogs 8. Count pills are round.
class BrandRadius {
  BrandRadius._();
  static const double chip = 4;
  static const double control = 6;
  static const double dialog = 8;
  static const double pill = 999;
}

/// The type scale (size, line height, weight) of `tokens.json`.
class BrandType {
  BrandType._();
  static const display = TextStyle(fontSize: 32, height: 40 / 32, fontWeight: FontWeight.w600, letterSpacing: -0.64);
  static const title = TextStyle(fontSize: 24, height: 32 / 24, fontWeight: FontWeight.w600, letterSpacing: -0.24);
  static const heading = TextStyle(fontSize: 20, height: 28 / 20, fontWeight: FontWeight.w600);
  static const section = TextStyle(fontSize: 16, height: 22 / 16, fontWeight: FontWeight.w600);
  static const reading = TextStyle(fontSize: 16, height: 26 / 16, fontWeight: FontWeight.w400);
  static const rowTitle = TextStyle(fontSize: 14, height: 20 / 14, fontWeight: FontWeight.w600);
  static const body = TextStyle(fontSize: 13, height: 20 / 13, fontWeight: FontWeight.w400);
  static const meta = TextStyle(fontSize: 12, height: 16 / 12, fontWeight: FontWeight.w400);
  static const metaNum = TextStyle(fontSize: 12, height: 16 / 12, fontWeight: FontWeight.w400, fontFeatures: [FontFeature.tabularFigures()]);
  static const chip = TextStyle(fontSize: 12, height: 16 / 12, fontWeight: FontWeight.w500);
}
