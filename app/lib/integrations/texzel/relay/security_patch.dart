/// The Android security patch level of the phone (CVE-2024-0039).
///
/// CVE-2024-0039 is a remote code execution bug in the Android Bluetooth stack, fixed in the 2024-03-01 patch level. The relay holds the owner's
/// server token and phone key and talks to a recorder over the phone's Bluetooth, so a phone below that level is told about it. The app still
/// runs on Android 8 (`minSdkVersion` 26), whose phones may never get the fix.
///
/// Plain Dart on purpose: the headless relay (tool/relay_headless.dart) compiles with no Flutter, so nothing here may import Flutter.
/// `NativeSecurityPatch` (native_security_patch.dart) reads `Build.VERSION.SECURITY_PATCH` and passes the text in.
library;

/// The first patch level that has the fix, as the date text the system gives.
const minimumSecurityPatch = '2024-03-01';

/// What the relay page says about a phone below [minimumSecurityPatch]. Plain words, no jargon.
const securityPatchWarningText =
    'This phone is missing Android security updates from March 2024. Bluetooth is less safe. Update the phone if you can.';

/// A patch level like `2024-03-01` as a number that sorts (20240301), or null when the text is not a date.
int? parseSecurityPatch(String? text) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch((text ?? '').trim());
  if (m == null) return null;
  final month = int.parse(m.group(2)!);
  final day = int.parse(m.group(3)!);
  if (month < 1 || month > 12 || day < 1 || day > 31) return null;
  return int.parse(m.group(1)!) * 10000 + month * 100 + day;
}

/// True when [patch] is a date below [minimum]. An empty or unreadable value is not a warning: the app does not guess.
bool securityPatchBehind(String? patch, {String minimum = minimumSecurityPatch}) {
  final have = parseSecurityPatch(patch);
  final need = parseSecurityPatch(minimum);
  return have != null && need != null && have < need;
}

/// The warning for [patch], or null when the phone is at or above the level (or the level is unknown).
String? securityPatchWarning(String? patch) => securityPatchBehind(patch) ? securityPatchWarningText : null;
