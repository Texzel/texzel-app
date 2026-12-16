import 'package:flutter/material.dart';
import 'dart:ui' show PlatformDispatcher;

import 'package:omi/backend/preferences.dart';
import 'package:omi/brand/brand.dart';
import 'package:omi/pages/shell/when.dart';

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

  /// The time of day in the one format of the app: the setting the owner chose in App, else the phone's own (24 hour or AM/PM).
  static String clock(DateTime t) {
    final prefs = SharedPreferencesUtil();
    final use24 = prefs.hasTimeFormatSetting ? prefs.use24HourTime : PlatformDispatcher.instance.alwaysUse24HourFormat;
    final m = t.minute.toString().padLeft(2, '0');
    if (use24) return '${t.hour.toString().padLeft(2, '0')}:$m';
    final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
    return '$h:$m ${t.hour < 12 ? 'AM' : 'PM'}';
  }

  /// The one format of a length: "45 s", "24 min", "10 min 20 s", "1 h 5 min". Phone rows and server rows use it.
  static String length(int ms) {
    final total = (ms / 1000).round();
    final h = total ~/ 3600, m = (total % 3600) ~/ 60, s = total % 60;
    if (h > 0) return m > 0 ? '$h h $m min' : '$h h';
    if (m > 0) return s > 0 ? '$m min $s s' : '$m min';
    return '$s s';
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
    // A snack bar is dark like the page, with a hairline: the default light bar was the one bright thing on a dark screen.
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: MC.pop,
      contentTextStyle: TextStyle(fontFamily: BrandFonts.ui, fontFamilyFallback: BrandFonts.fallback, color: MC.text, fontSize: 14, height: 20 / 14),
      actionTextColor: MC.accent,
      behavior: SnackBarBehavior.fixed,
      elevation: 0,
      shape: Border(top: BorderSide(color: MC.border)),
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
        constraints: const BoxConstraints(minHeight: 32),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: MC.border))),
        child: Row(children: [
          Expanded(
            child: Row(children: [
              Flexible(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: MC.text, fontSize: 13, fontWeight: FontWeight.w600))),
              if (count != null) ...[const SizedBox(width: 8), CountPill(count!)],
            ]),
          ),
          if (trailing != null) Flexible(child: trailing!),
        ]),
      );
}

class CountPill extends StatelessWidget {
  const CountPill(this.count, {super.key});
  final int count;
  @override
  Widget build(BuildContext context) => Container(
        constraints: const BoxConstraints(minWidth: 20, minHeight: 20),
        padding: const EdgeInsets.symmetric(horizontal: 6),
        alignment: Alignment.center,
        decoration: BoxDecoration(color: MC.pill, borderRadius: BorderRadius.circular(BrandRadius.pill)),
        child: Text('$count', style: const TextStyle(color: MC.text2, fontSize: 12, fontWeight: FontWeight.w500, fontFeatures: [FontFeature.tabularFigures()])),
      );
}

enum ChipKind { tag, language, ok, proc, warn, err, neutral }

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
      ChipKind.neutral => (Colors.transparent, MC.text2, MC.border),
    };
    return Container(
      constraints: const BoxConstraints(minHeight: 20),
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
        // The secondary button has a visible edge, so it reads as a button on the near black page.
        side: primary ? null : const BorderSide(color: Color(0xFF555B67)),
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
            if (time.isNotEmpty) SizedBox(width: MediaQuery.textScalerOf(context).scale(72), child: Padding(padding: const EdgeInsets.only(top: 2), child: Text(time, softWrap: false, style: MC.metaNum))),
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

/// A row that leads to another page: a title, a short line under it, an optional state at the right and a chevron. At least 48 high.
class NavRow extends StatelessWidget {
  const NavRow({super.key, required this.title, this.sub, this.trailing, this.onTap});
  final String title;
  final String? sub;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 52),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: MC.border))),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: MC.body.copyWith(fontWeight: FontWeight.w500)),
                if (sub != null) Text(sub!, maxLines: 2, overflow: TextOverflow.ellipsis, style: MC.meta),
              ]),
            ),
            if (trailing != null) ...[const SizedBox(width: 8), trailing!],
            if (onTap != null) const Padding(padding: EdgeInsets.only(left: 4), child: Icon(Icons.chevron_right, color: MC.text2)),
          ]),
        ),
      );
}

/// The quiet line above the saved recordings when the server cannot be reached: "Offline. Last updated 14:05".
/// A list saved on an earlier day says the day too ("Offline. Last updated Yesterday 14:05").
class OfflineLine extends StatelessWidget {
  const OfflineLine({super.key, required this.savedAt, required this.now});
  final DateTime savedAt;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final sameDay = savedAt.year == now.year && savedAt.month == now.month && savedAt.day == now.day;
    final when = sameDay ? MC.clock(savedAt) : '${dayWord(savedAt, now)} ${MC.clock(savedAt)}';
    return Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 8), child: Text('Offline. Last updated $when', style: MC.meta));
  }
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
