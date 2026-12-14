import 'package:flutter/material.dart';
import 'package:omi/brand/brand.dart';

/// The tokens and the few components of the phone screens, named as in the mock
/// (`design/phone/index.html`) and the web canon: flat, near black, dense, radius 6 at most,
/// coral for the one action, a count in a pill, one section header.
class MC {
  MC._();
  static const app = BrandColors.app;
  static const main = BrandColors.main;
  static const pop = Color(0xFF1A1D23);
  static const inset = Color(0xFF1A1D23);
  static const selected = Color(0xFF1A1D23);
  static const border = Color(0xFF2C3038);
  static const borderStrong = Color(0xFF2C3038);
  static const text = BrandColors.text;
  static const text2 = Color(0xFFB4B8C0);
  static const text3 = Color(0xFF8A909B);
  static const accent = BrandColors.accent;
  static const accentDeep = BrandColors.accentDeep;
  static const ok = Color(0xFF52C793);
  static const warn = Color(0xFFEBB94E);
  static const err = Color(0xFFF0746C);
  static const proc = Color(0xFF86B6F6);
  static const pill = Color(0xFF2C3038);
  static const speakers = [Color(0xFFF28B6B), Color(0xFF6FB3F2), Color(0xFFE8C35A)];

  static const body = TextStyle(color: text, fontSize: 13, height: 20 / 13);
  static const meta = TextStyle(color: text3, fontSize: 12, height: 16 / 12);

  /// For a number that stands in a column (a time at the left of a row, the running time). Tabular figures make the hyphen of Inter
  /// as wide as a digit, so text that holds dates, hyphens or words uses [meta].
  static const metaNum = TextStyle(color: text3, fontSize: 12, height: 16 / 12, fontFeatures: [FontFeature.tabularFigures()]);
  static const title = TextStyle(color: text, fontSize: 14, height: 20 / 14, fontWeight: FontWeight.w600);

  static Color speaker(String name) => speakers[name.codeUnits.fold<int>(0, (a, b) => a + b) % speakers.length];

  static String hms(int ms) {
    final s = ms ~/ 1000;
    final h = s ~/ 3600, m = (s % 3600) ~/ 60, sec = s % 60;
    String two(int n) => n.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(sec)}' : '${two(m)}:${two(sec)}';
  }

  static String clock(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  static String length(int ms) {
    final m = ms ~/ 60000;
    if (m >= 60) return '${m ~/ 60} h ${(m % 60).toString().padLeft(2, '0')} m';
    return m > 0 ? '$m min' : '${ms ~/ 1000} s';
  }

  static ThemeData theme(BuildContext context) => brandTheme(Theme.of(context)).copyWith(
        scaffoldBackgroundColor: main,
        appBarTheme: const AppBarTheme(backgroundColor: app, elevation: 0, scrolledUnderElevation: 0, titleTextStyle: TextStyle(fontFamily: BrandFonts.ui, fontFamilyFallback: BrandFonts.fallback, color: text, fontSize: 20, height: 28 / 20, fontWeight: FontWeight.w600)),
      );
}

/// The brand theme: the dark surface and text greys, Inter first with the bundled Tamil and Sinhala
/// fonts as fallback, flat (no shadows, no ripples that tint a row), radius 6 for controls.
ThemeData brandTheme(ThemeData base) {
  final text = base.textTheme.apply(fontFamily: BrandFonts.ui, bodyColor: MC.text, displayColor: MC.text);
  // letterSpacing 0: the Material text theme adds 0.1 to 0.5 to small text, which spaces the letters of Inter too widely.
  TextStyle? withFallback(TextStyle? s) => s?.copyWith(fontFamilyFallback: BrandFonts.fallback, letterSpacing: 0);
  return base.copyWith(
    brightness: Brightness.dark,
    scaffoldBackgroundColor: MC.main,
    canvasColor: MC.main,
    dividerColor: MC.border,
    colorScheme: base.colorScheme.copyWith(
      brightness: Brightness.dark,
      primary: BrandColors.accentDeep,
      onPrimary: Colors.white,
      secondary: MC.accent,
      surface: MC.main,
      onSurface: MC.text,
      error: MC.err,
      outline: MC.border,
    ),
    textTheme: text.copyWith(
      displayLarge: withFallback(text.displayLarge),
      displayMedium: withFallback(text.displayMedium),
      displaySmall: withFallback(text.displaySmall),
      headlineLarge: withFallback(text.headlineLarge),
      headlineMedium: withFallback(text.headlineMedium),
      headlineSmall: withFallback(text.headlineSmall),
      titleLarge: withFallback(text.titleLarge),
      titleMedium: withFallback(text.titleMedium),
      titleSmall: withFallback(text.titleSmall),
      bodyLarge: withFallback(text.bodyLarge),
      bodyMedium: withFallback(text.bodyMedium),
      bodySmall: withFallback(text.bodySmall),
      labelLarge: withFallback(text.labelLarge),
      labelMedium: withFallback(text.labelMedium),
      labelSmall: withFallback(text.labelSmall),
    ),
    cardTheme: base.cardTheme.copyWith(elevation: 0, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(BrandRadius.control))),
    dialogTheme: base.dialogTheme.copyWith(elevation: 0, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(BrandRadius.dialog))),
  );
}

/// The one section header: title, count pill, an action at the right, a hairline below.
class SectionHeader extends StatelessWidget {
  const SectionHeader(this.title, {super.key, this.count, this.trailing});
  final String title;
  final int? count;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Container(
        height: 32,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: MC.border))),
        child: Row(children: [
          Text(title, style: const TextStyle(color: MC.text, fontSize: 13, fontWeight: FontWeight.w600)),
          if (count != null) ...[const SizedBox(width: 8), CountPill(count!)],
          const Spacer(),
          if (trailing != null) trailing!,
        ]),
      );
}

class CountPill extends StatelessWidget {
  const CountPill(this.count, {super.key});
  final int count;
  @override
  Widget build(BuildContext context) => Container(
        constraints: const BoxConstraints(minWidth: 20),
        height: 20,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        alignment: Alignment.center,
        decoration: BoxDecoration(color: MC.pill, borderRadius: BorderRadius.circular(BrandRadius.pill)),
        child: Text('$count', style: const TextStyle(color: MC.text2, fontSize: 12, fontWeight: FontWeight.w500, fontFeatures: [FontFeature.tabularFigures()])),
      );
}

enum ChipKind { tag, language, ok, proc, warn, err }

/// Tags are solid pastel with dark text; languages are outlined in their colour; status chips
/// carry their meaning in colour (rule 9).
class MChip extends StatelessWidget {
  const MChip(this.label, {super.key, this.kind = ChipKind.tag, this.color});
  final String label;
  final ChipKind kind;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final (bg, fg, border) = switch (kind) {
      ChipKind.tag => (BrandTags.all[label.codeUnits.fold<int>(0, (a, b) => a + b) % BrandTags.all.length], BrandColors.ink, null),
      ChipKind.language => (Colors.transparent, color ?? MC.proc, color ?? MC.proc),
      ChipKind.ok => (const Color(0x2463B27F), MC.ok, null),
      ChipKind.proc => (const Color(0x265B9BF0), MC.proc, null),
      ChipKind.warn => (const Color(0x24E0A83A), MC.warn, null),
      ChipKind.err => (const Color(0x24E5534B), MC.err, null),
    };
    return Container(
      height: 20,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(BrandRadius.chip), border: border == null ? null : Border.all(color: border)),
      // widthFactor 1: the chip is as wide as its text, also inside a Wrap that gives it the whole row.
      child: Center(widthFactor: 1, child: Text(label, style: TextStyle(color: fg, fontSize: 12, height: 16 / 12, fontWeight: FontWeight.w500))),
    );
  }
}

/// A flat button: 32 high, radius 6, the deeper coral with white text for the primary one.
class MButton extends StatelessWidget {
  const MButton(this.label, {super.key, this.onPressed, this.primary = false, this.block = false, this.height = 32});
  final String label;
  final VoidCallback? onPressed;
  final bool primary;
  final bool block;
  final double height;

  @override
  Widget build(BuildContext context) {
    final button = TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        minimumSize: Size(block ? double.infinity : 0, height),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        backgroundColor: primary ? BrandColors.accentDeep : MC.selected,
        foregroundColor: primary ? Colors.white : MC.text,
        disabledBackgroundColor: MC.selected,
        disabledForegroundColor: MC.text3,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
        textStyle: const TextStyle(fontFamily: BrandFonts.ui, fontFamilyFallback: BrandFonts.fallback, fontSize: 14, fontWeight: FontWeight.w500),
      ),
      child: Text(label),
    );
    return block ? SizedBox(width: double.infinity, child: button) : button;
  }
}

/// A recording row: time, title, then its facts as separate groups (never one "·" sentence).
class RecordingRow extends StatelessWidget {
  const RecordingRow({super.key, required this.time, required this.title, required this.facts, this.onTap, this.detail});
  final String time;
  final String title;
  final List<Widget> facts;
  final String? detail;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 52),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: MC.border))),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            // A row without a time (the recorders) does not keep the empty column.
            if (time.isNotEmpty) SizedBox(width: 56, child: Padding(padding: const EdgeInsets.only(top: 2), child: Text(time, style: MC.metaNum))),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: MC.title),
                const SizedBox(height: 2),
                Wrap(spacing: 8, runSpacing: 2, crossAxisAlignment: WrapCrossAlignment.center, children: facts),
                if (detail != null) Padding(padding: const EdgeInsets.only(top: 2), child: Text(detail!, style: MC.meta)),
              ]),
            ),
          ]),
        ),
      );
}

class ErrorLine extends StatelessWidget {
  const ErrorLine(this.message, {super.key, this.onRetry});
  final String message;
  final VoidCallback? onRetry;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.circle, size: 8, color: MC.err),
            const SizedBox(width: 8),
            Expanded(child: Text(message, style: MC.body)),
          ]),
          if (onRetry != null) Padding(padding: const EdgeInsets.only(top: 8), child: MButton('Try again', onPressed: onRetry)),
        ]),
      );
}
