import 'package:flutter/material.dart';
import 'package:omi/brand/brand.dart';

/// Per script type rules of the brand (brand-kit `tokens.json` v1.1.0, `fonts.md`, phone app section).
///
/// Flutter has no `size-adjust`, so the font size is scaled per segment language here. Sinhala is not
/// scaled: the 90 percent fix is baked into the bundled `Texzel Sinhala` font.
class BrandScript {
  BrandScript._();

  /// The transcript text size before the per script scale.
  static const double readingSize = 16;

  /// The transcript line height of Latin, Cyrillic and Greek text.
  static const double readingLine = 26;

  static const List<String> _rtl = ['ar', 'fa', 'ur', 'ps', 'sd', 'ug', 'ckb', 'he', 'yi', 'dv'];

  static const Map<String, String> _alpha3 = {
    'ara': 'ar', 'fas': 'fa', 'per': 'fa', 'urd': 'ur', 'pus': 'ps', 'snd': 'sd', 'uig': 'ug', 'heb': 'he', 'yid': 'yi',
    'tam': 'ta', 'sin': 'si', 'khm': 'km', 'amh': 'am', 'tir': 'ti', 'chr': 'chr', 'eng': 'en',
  };

  /// The primary language subtag in lower case, "ta" for "ta-LK" and "ar" for "ARA". Empty when unknown.
  static String primary(String? language) {
    if (language == null) return '';
    final tag = language.trim().toLowerCase().replaceAll('_', '-');
    if (tag.isEmpty) return '';
    final first = tag.split('-').first;
    return _alpha3[first] ?? first;
  }

  static bool _arabicScriptTag(String? language) => (language ?? '').toLowerCase().replaceAll('_', '-').endsWith('-arab');

  /// True for languages that read right to left. `pa-Arab` (Punjabi in Arabic script) is right to left, `pa` is not.
  static bool isRtl(String? language) => _rtl.contains(primary(language)) || _arabicScriptTag(language);

  /// The text direction of a segment, or null when the language is unknown (then let the text decide).
  static TextDirection? direction(String? language) {
    final p = primary(language);
    if (p.isEmpty) return null;
    return isRtl(language) ? TextDirection.rtl : TextDirection.ltr;
  }

  /// The font size factor for a segment language: Arabic and Persian 1.1, Khmer, Amharic and Tigrinya 0.95,
  /// Cherokee 0.9, everything else 1.0 (Sinhala is already baked into its font file).
  static double fontScale(String? language) => switch (primary(language)) {
        'ar' || 'fa' => 1.1,
        'km' || 'am' || 'ti' => 0.95,
        'chr' => 0.9,
        _ => 1.0,
      };

  /// The transcript line height in logical pixels at 16 px, from the script table.
  static double lineHeight(String? language) {
    if (_arabicScriptTag(language) && primary(language) == 'pa') return 40;
    return switch (primary(language)) {
      'ar' || 'fa' || 'ps' || 'sd' || 'ug' || 'ckb' => 30,
      'ur' => 40,
      'he' || 'yi' || 'ka' || 'hy' || 'am' || 'ti' || 'chr' || 'el' || 'ru' || 'uk' || 'bg' || 'sr' || 'en' || '' => 26,
      'km' => 30,
      'my' || 'shn' => 32,
      'bo' || 'dz' => 34,
      'ta' || 'si' || 'hi' || 'mr' || 'ne' || 'sa' || 'bn' || 'as' || 'pa' || 'gu' || 'or' || 'te' || 'kn' || 'ml' || 'th' || 'lo' || 'zh' || 'ja' || 'ko' => 28,
      _ => readingLine,
    };
  }

  /// The tallest line height of several segments, so a line that mixes scripts keeps one height.
  static double tallestLine(Iterable<String?> languages) {
    var line = readingLine;
    for (final language in languages) {
      final next = lineHeight(language);
      if (next > line) line = next;
    }
    return line;
  }

  /// Wraps a name, tag or file name so it keeps its place inside text of the other direction
  /// (U+2068 first strong isolate, U+2069 pop directional isolate). Flutter has no `bdi`.
  static String isolate(String value) => value.isEmpty ? value : '$isolateStart$value$isolateEnd';

  /// U+2068 first strong isolate.
  static final String isolateStart = String.fromCharCode(0x2068);

  /// U+2069 pop directional isolate.
  static final String isolateEnd = String.fromCharCode(0x2069);

  /// The transcript text style of a segment language.
  static TextStyle transcriptStyle(String? language, {Color color = const Color(0xFFF4F2EC), FontWeight weight = FontWeight.w400}) {
    final size = readingSize * fontScale(language);
    final p = primary(language);
    return TextStyle(
      color: color,
      fontSize: size,
      fontWeight: weight,
      fontFamily: BrandFonts.ui,
      fontFamilyFallback: BrandFonts.fallback,
      height: lineHeight(language) / size,
      leadingDistribution: TextLeadingDistribution.even,
      locale: p.isEmpty ? null : Locale(p),
    );
  }

  /// The strut that keeps every line of a segment at the same height whatever fallback font draws a letter.
  static StrutStyle transcriptStrut(String? language) => StrutStyle(
        fontSize: readingSize,
        height: lineHeight(language) / readingSize,
        leadingDistribution: TextLeadingDistribution.even,
        forceStrutHeight: true,
      );
}

/// A transcript segment: the right size, line height, locale and direction for its language.
/// Only the text is directional. The row around it stays left to right.
class SegmentText extends StatelessWidget {
  const SegmentText(this.text, {super.key, this.language, this.color = BrandColors.text});
  final String text;
  final String? language;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final direction = BrandScript.direction(language);
    return Directionality(
      textDirection: direction ?? Directionality.of(context),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: Text(
          text,
          textAlign: TextAlign.start,
          textDirection: direction,
          style: BrandScript.transcriptStyle(language, color: color),
          strutStyle: BrandScript.transcriptStrut(language),
        ),
      ),
    );
  }
}
