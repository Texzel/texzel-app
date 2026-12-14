import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omi/pages/dfuota/firmware_mixin.dart' show firmwareNumbers, isNewerFirmware;

void main() {
  group('the app version', () {
    test('pubspec.yaml is the one source: 0.1.0 with build number 1 (the build number restarted with the application id com.texzel.app)', () {
      final line = File('pubspec.yaml').readAsLinesSync().firstWhere((l) => l.startsWith('version:'));
      expect(line.split(':').last.trim(), '0.1.0+1');
    });

    test('the Android build takes its version from Flutter, never from a number typed in build.gradle', () {
      final gradle = File('android/app/build.gradle').readAsStringSync();
      expect(gradle, contains('versionCode flutterVersionCode.toInteger()'));
      expect(gradle, contains('versionName flutterVersionName'));
    });
  });

  group('firmware versions', () {
    test('the numbers are read from a plain version or from a revision with a prefix', () {
      expect(firmwareNumbers('4.0.0'), [4, 0, 0]);
      expect(firmwareNumbers('texzel-fw-3.2.0'), [3, 2, 0]);
      expect(firmwareNumbers('Unknown'), isNull);
    });

    test('4.0.0 is newer than every 3.x, and an older image is never offered over a newer one', () {
      expect(isNewerFirmware('4.0.0', '3.2.0'), isTrue);
      expect(isNewerFirmware('texzel-fw-4.0.0', 'texzel-fw-3.2.0'), isTrue);
      expect(isNewerFirmware('4.0.0', '4.0.0'), isFalse);
      expect(isNewerFirmware('3.2.0', '4.0.0'), isFalse);
      expect(isNewerFirmware('3.10.0', '3.9.0'), isTrue);
    });

    test('with no version number to compare, any difference counts as newer', () {
      expect(isNewerFirmware('4.0.0', 'Unknown'), isTrue);
      expect(isNewerFirmware('Unknown', 'Unknown'), isFalse);
    });
  });
}
