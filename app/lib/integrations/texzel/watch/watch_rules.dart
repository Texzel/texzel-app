import 'package:omi/brand/brand.dart';

/// The rules every watch folder relay shares (the import contract of the Texzel server). The server holds the rules that decide a recording (the sha256 dedupe, the
/// recording time, the source label); what is here only decides what the phone looks at and in
/// which order, so the same file gives the same recording whichever relay found it.
class WatchRules {
  WatchRules._();

  /// A file is taken only once its size and modified time have not changed for this long
  /// (the server's `imports.stable_s`).
  static const stableFor = Duration(seconds: 10);

  /// Parts of 4 MiB suit a phone on mobile data (the contract allows 64 MB at most).
  static const partSize = 4 * 1024 * 1024;

  /// The formats Texzel reads: audio, and video files whose audio the server extracts. The file is sent as it is.
  static const formats = {'wav', 'mp3', 'm4a', 'aac', 'ogg', 'opus', 'flac', 'webm', 'amr', '3gp', 'mp4', 'mov', 'mkv', 'm4v'};

  /// The name of the folder inside a watched folder that originals move to.
  static const importedFolder = 'imported';

  /// A name another app is still writing: a leading `.` or `~`, or a partial ending.
  static bool isTempName(String name) {
    final lower = name.toLowerCase();
    return lower.startsWith('.') ||
        lower.startsWith('~') ||
        lower.endsWith('.tmp') ||
        lower.endsWith('.part') ||
        lower.endsWith('.crdownload');
  }

  /// The extension in lower case, without the dot; empty when there is none.
  static String extensionOf(String name) {
    final dot = name.lastIndexOf('.');
    return dot <= 0 || dot == name.length - 1 ? '' : name.substring(dot + 1).toLowerCase();
  }

  static bool isSupported(String name) => formats.contains(extensionOf(name));

  /// Why a name is skipped, in the words shown to the owner.
  static String unsupportedReason(String name) {
    final ext = extensionOf(name);
    return ext.isEmpty ? 'Not an audio file (no extension)' : 'Not an audio format ${Brand.name} reads (.$ext)';
  }
}

/// A best guess at when a file was recorded, used only to import the oldest first so the
/// recordings appear in the order they were made. The server decides the real time from the
/// file's own dates, then its name, then its modified time (contract, section 5).
class RecordingTime {
  RecordingTime._();

  static final _full = RegExp(r'(?<!\d)(\d{4})[-_.]?(\d{2})[-_.]?(\d{2})[ T_\-.]?(\d{2})[:._\-]?(\d{2})[:._\-]?(\d{2})(?!\d)');
  static final _short = RegExp(r'(?<!\d)(\d{2})(\d{2})(\d{2})[_ \-](\d{2})(\d{2})(\d{2})(?!\d)');
  static final _unix = RegExp(r'(?<!\d)(\d{13}|\d{10})(?!\d)');
  static final _day = RegExp(r'(?<!\d)(\d{4})[-_.]?(\d{2})[-_.]?(\d{2})(?!\d)');

  static DateTime guess(String name, DateTime modified, {DateTime? now}) {
    final clock = now ?? DateTime.now();
    bool plausible(DateTime t) => t.year >= 1995 && t.isBefore(clock.add(const Duration(days: 1)));

    DateTime? build(String y, String mo, String d, [String h = '0', String mi = '0', String s = '0']) {
      final parts = [y, mo, d, h, mi, s].map(int.parse).toList();
      final t = DateTime(parts[0], parts[1], parts[2], parts[3], parts[4], parts[5]);
      // DateTime rolls 13 months or 32 days over; a name that needs that is not a date.
      final same = t.year == parts[0] && t.month == parts[1] && t.day == parts[2] && t.hour == parts[3];
      return same && plausible(t) ? t : null;
    }

    final stem = name.contains('.') ? name.substring(0, name.lastIndexOf('.')) : name;

    final full = _full.firstMatch(stem);
    if (full != null) {
      final t = build(full[1]!, full[2]!, full[3]!, full[4]!, full[5]!, full[6]!);
      if (t != null) return t;
    }
    final short = _short.firstMatch(stem);
    if (short != null) {
      final t = build('20${short[1]}', short[2]!, short[3]!, short[4]!, short[5]!, short[6]!);
      if (t != null) return t;
    }
    final unix = _unix.firstMatch(stem);
    if (unix != null) {
      final raw = int.parse(unix[1]!);
      final t = DateTime.fromMillisecondsSinceEpoch(unix[1]!.length == 13 ? raw : raw * 1000);
      if (plausible(t)) return t;
    }
    final day = _day.firstMatch(stem);
    if (day != null) {
      final t = build(day[1]!, day[2]!, day[3]!);
      if (t != null) return t;
    }
    return modified;
  }
}
