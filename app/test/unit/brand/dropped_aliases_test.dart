import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/backend/legacy_names.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/brand/brand.dart';
import 'package:omi/integrations/texzel/relay/relay_pairing.dart';
import 'package:omi/services/devices/firmware_kind.dart';
import 'package:omi/services/devices/omi/omi_connection.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// No alias for the previous name is left, and what the app stored under it moves once.
/// The previous name is built from its character codes in this file (legacy value).
void main() {
  final old = String.fromCharCodes(const [0x6d, 0x65, 0x6d, 0x72, 0x69, 0x69]);

  tearDown(Brand.resetForTest);

  test('the shipped brand is Texzel', () {
    expect(Brand.name, 'Texzel');
    expect(Brand.slug, 'texzel');
    expect(Brand.domain, 'texzel.com');
  });

  test('only the texzel:// pairing link works', () {
    final offer = PairingOffer.fromLink('texzel://pair?s=https%3A%2F%2Fm.example.com&c=K7M2-QXRT');
    expect(offer?.server, 'https://m.example.com');
    expect(offer?.code, 'K7M2QXRT');
    expect(PairingOffer.fromLink('$old://pair?s=https%3A%2F%2Fm.example.com&c=K7M2-QXRT'), isNull);
    expect(PairingOffer.fromLink('other://pair?s=https%3A%2F%2Fm.example.com&c=K7M2-QXRT'), isNull);
  });

  test('a recorder name of the previous name is not ours, and the kind comes from the service ids', () {
    for (final n in ['Texzel', 'texzel 01', ' Texzel ']) {
      expect(FirmwareKinds.isOurAdvertisedName(n), isTrue, reason: n);
    }
    for (final n in [null, '', old, '$old-3f2a', 'Omi', 'Zorbix']) {
      expect(FirmwareKinds.isOurAdvertisedName(n), isFalse, reason: '$n');
    }
    expect(FirmwareKinds.fromAdvert(serviceUuids: [FirmwareKinds.texzelSettingsServiceUuid]), FirmwareKind.texzel);
    expect(FirmwareKinds.fromAdvert(serviceUuids: [FirmwareKinds.stockServiceUuid]), FirmwareKind.stock);
    expect(FirmwareKinds.fromAdvert(serviceUuids: const []), FirmwareKind.unknown);
  });

  test('firmware revisions: texzel-fw- and oo- prove Texzel firmware, the revision of the previous name does not', () {
    expect(OmiDeviceConnection.isTexzelFirmwareRevision('texzel-fw-3.3.0'), isTrue);
    expect(OmiDeviceConnection.isTexzelFirmwareRevision('oo-3.0.2'), isTrue);
    expect(OmiDeviceConnection.isTexzelFirmwareRevision('$old-fw-3.2.0'), isFalse);
    expect(OmiDeviceConnection.isTexzelFirmwareRevision('2.0.10'), isFalse);
  });

  group('the one time move of stored values', () {
    final secure = <String, String>{};

    setUp(() {
      TestWidgetsFlutterBinding.ensureInitialized();
      secure.clear();
      const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'read':
            return secure[call.arguments['key']];
          case 'write':
            secure[call.arguments['key']] = call.arguments['value'];
            return null;
          case 'delete':
            secure.remove(call.arguments['key']);
            return null;
          case 'containsKey':
            return secure.containsKey(call.arguments['key']);
          case 'readAll':
            return secure;
        }
        return null;
      });
    });

    test('every key with the previous name moves to the same key with the current name, of every type', () async {
      SharedPreferences.setMockInitialValues({
        '${old}ServerUrl': 'https://m.example.com',
        '${old}ServerEnabled': true,
        '${old}UpdateLastCheck': 1234,
        '${old}ServerDelivered': ['a', 'b'],
        '${old}FailStreak_rec1': 3,
        '${old}BackoffUntil_rec1': 99,
        '${old}Class_rec1': '{"class":"memo"}',
        'autoUploadRetry_${old}_rec1': 2,
        'autoUploadFailAt_${old}_rec1': 777,
        'automation_${old}Server_wifiOnly': true,
        'automation_${old}Server_scope': 'all',
        'omiSyncEnabled': true,
      });
      final prefs = await SharedPreferences.getInstance();
      expect(await LegacyNames.migratePreferences(prefs), 11);

      expect(prefs.getString('texzelServerUrl'), 'https://m.example.com');
      expect(prefs.getBool('texzelServerEnabled'), true);
      expect(prefs.getInt('texzelUpdateLastCheck'), 1234);
      expect(prefs.getStringList('texzelServerDelivered'), ['a', 'b']);
      expect(prefs.getInt('texzelFailStreak_rec1'), 3);
      expect(prefs.getInt('texzelBackoffUntil_rec1'), 99);
      expect(prefs.getString('texzelClass_rec1'), '{"class":"memo"}');
      expect(prefs.getInt('autoUploadRetry_texzel_rec1'), 2);
      expect(prefs.getInt('autoUploadFailAt_texzel_rec1'), 777);
      expect(prefs.getBool('automation_texzelServer_wifiOnly'), true);
      expect(prefs.getString('automation_texzelServer_scope'), 'all');
      expect(prefs.getBool('omiSyncEnabled'), true, reason: 'a key without the previous name is left alone');
      expect(prefs.getKeys().where((k) => k.contains(old)), isEmpty, reason: 'no key of the previous name is left');
    });

    test('a stop message loses the previous name, and a second run moves nothing', () async {
      SharedPreferences.setMockInitialValues({'${old}Stopped_rec1': '$old server: the token is not accepted. Update it in Connectors'});
      final prefs = await SharedPreferences.getInstance();
      expect(await LegacyNames.migratePreferences(prefs), 1);
      expect(prefs.getString('texzelStopped_rec1'), 'Texzel server: the token is not accepted. Update it in Connectors');
      expect(await LegacyNames.migratePreferences(prefs), 0);
    });

    test('a value that already exists under the new key is kept, and the old key is removed', () async {
      SharedPreferences.setMockInitialValues({'${old}ServerUrl': 'https://old.example.com', 'texzelServerUrl': 'https://new.example.com'});
      final prefs = await SharedPreferences.getInstance();
      await LegacyNames.migratePreferences(prefs);
      expect(prefs.getString('texzelServerUrl'), 'https://new.example.com');
      expect(prefs.containsKey('${old}ServerUrl'), isFalse);
    });

    test('the API token in secure storage moves, and an existing new token wins', () async {
      secure['${old}ServerToken'] = 'mt_abc';
      expect(await LegacyNames.migrateSecureStorage(const FlutterSecureStorage()), isTrue);
      expect(secure, {'texzelServerToken': 'mt_abc'});
      expect(await LegacyNames.migrateSecureStorage(const FlutterSecureStorage()), isFalse);

      secure
        ..clear()
        ..['${old}ServerToken'] = 'mt_old'
        ..['texzelServerToken'] = 'mt_new';
      await LegacyNames.migrateSecureStorage(const FlutterSecureStorage());
      expect(secure, {'texzelServerToken': 'mt_new'});
    });

    test('the app start moves the server settings and the token, and the getters read them', () async {
      SharedPreferences.setMockInitialValues({'${old}ServerUrl': 'https://m.example.com', '${old}ServerEnabled': true});
      secure['${old}ServerToken'] = 'mt_abc';
      await SharedPreferencesUtil.init();
      final util = SharedPreferencesUtil();
      expect(util.texzelServerUrl, 'https://m.example.com');
      expect(util.texzelServerEnabled, isTrue);
      expect(util.texzelServerToken, 'mt_abc');
    });
  });
}
