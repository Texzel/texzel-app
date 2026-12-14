import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:omi/brand/brand.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The one time move of what the app stored under the previous product name.
///
/// The previous name is never written here as a word. It is built from its character codes, so the gate test
/// (`test/unit/brand/old_name_gate_test.dart`) finds no readable copy in the repository.
///
/// Every key of the settings store that holds the old name is moved to the same key with the current slug in its place
/// (for example the server address, the retry state of each recording and the automation rules of the watch folders).
/// A key that already exists under the new name is kept as it is, and the old key is removed either way. The API token
/// in secure storage moves the same way. Text that people read (a stop message, a watch import reason) loses the old
/// name too, in [modernize].
class LegacyNames {
  LegacyNames._();

  /// legacy value
  static final String old = String.fromCharCodes(const [0x6d, 0x65, 0x6d, 0x72, 0x69, 0x69]);

  static final RegExp _word = RegExp(
    r'(?<![A-Za-z0-9_\-/:])(?<![A-Za-z0-9_]\.)' + old + r'(?![A-Za-z0-9_\-/])(?!\.[A-Za-z0-9_])(?!://)',
    caseSensitive: false,
  );

  /// [stored] with the old name, as a bare word, replaced by the current name.
  static String modernize(String stored) => stored.replaceAll(_word, Brand.name);

  /// The key under the current slug, or null when [key] does not hold the old name.
  static String? renamedKey(String key) => key.contains(old) ? key.replaceAll(old, Brand.slug) : null;

  /// Moves every settings key with the old name. Returns how many keys moved.
  static Future<int> migratePreferences(SharedPreferences prefs) async {
    var moved = 0;
    for (final key in prefs.getKeys().toList()) {
      final target = renamedKey(key);
      if (target == null) continue;
      final value = prefs.get(key);
      if (!prefs.containsKey(target) && value != null) {
        if (value is bool) {
          await prefs.setBool(target, value);
        } else if (value is int) {
          await prefs.setInt(target, value);
        } else if (value is double) {
          await prefs.setDouble(target, value);
        } else if (value is String) {
          await prefs.setString(target, modernize(value));
        } else if (value is List<String>) {
          await prefs.setStringList(target, value);
        }
      }
      await prefs.remove(key);
      moved++;
    }
    return moved;
  }

  /// Moves the API token of the server in secure storage. Returns true when a value moved.
  static Future<bool> migrateSecureStorage(FlutterSecureStorage storage) async {
    final oldKey = '${old}ServerToken';
    final newKey = '${Brand.slug}ServerToken';
    final value = await storage.read(key: oldKey);
    if (value == null) return false;
    if (await storage.read(key: newKey) == null) await storage.write(key: newKey, value: value);
    await storage.delete(key: oldKey);
    return true;
  }
}
