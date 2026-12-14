import 'package:flutter_test/flutter_test.dart';
import 'package:omi/integrations/texzel/relay/security_patch.dart';

import '../../../support/relay_rig.dart';

/// CVE-2024-0039: a phone below the 2024-03-01 Android patch level gets a plain warning on the relay page, and the server is told the level.
void main() {
  group('the patch level', () {
    test('reads a date and sorts it', () {
      expect(parseSecurityPatch('2024-03-01'), 20240301);
      expect(parseSecurityPatch(' 2025-12-05 '), 20251205);
      expect(parseSecurityPatch('2024-3-1'), isNull);
      expect(parseSecurityPatch('2024-13-01'), isNull);
      expect(parseSecurityPatch('March 2024'), isNull);
      expect(parseSecurityPatch(''), isNull);
      expect(parseSecurityPatch(null), isNull);
    });

    test('below 2024-03-01 is behind, from that day on is not', () {
      expect(securityPatchBehind('2024-02-05'), isTrue);
      expect(securityPatchBehind('2023-12-01'), isTrue);
      expect(securityPatchBehind('2019-01-01'), isTrue);
      expect(securityPatchBehind('2024-03-01'), isFalse);
      expect(securityPatchBehind('2024-03-05'), isFalse);
      expect(securityPatchBehind('2026-11-05'), isFalse);
    });

    test('a level the system does not give is not a warning', () {
      expect(securityPatchBehind(''), isFalse);
      expect(securityPatchBehind(null), isFalse);
      expect(securityPatchBehind('unknown'), isFalse);
      expect(securityPatchWarning(''), isNull);
    });

    test('the warning says what is missing and what to do, in plain words', () {
      final text = securityPatchWarning('2023-08-05')!;
      expect(text, 'This phone is missing Android security updates from March 2024. Bluetooth is less safe. Update the phone if you can.');
      expect(text.contains('CVE'), isFalse);
      expect(securityPatchWarning('2025-01-05'), isNull);
    });
  });

  group('the relay', () {
    late RelayRig rig;
    tearDown(() async => rig.dispose());

    test('an old phone shows the warning and sends its patch level with every report', () async {
      rig = await RelayRig.make(securityPatch: '2023-08-05');
      expect(rig.engine.securityPatchWarning, securityPatchWarningText);
      await rig.engine.report();
      final r = rig.server.requests.lastWhere((q) => q.path.endsWith('/report'));
      expect(r.headers['x-relay-security-patch'], '2023-08-05');
    });

    test('a current phone shows no warning and still sends its level', () async {
      rig = await RelayRig.make(securityPatch: '2026-11-05');
      expect(rig.engine.securityPatchWarning, isNull);
      await rig.engine.report();
      final r = rig.server.requests.lastWhere((q) => q.path.endsWith('/report'));
      expect(r.headers['x-relay-security-patch'], '2026-11-05');
    });

    test('a relay with no level (iOS, the headless relay) sends no header and shows no warning', () async {
      rig = await RelayRig.make();
      expect(rig.engine.securityPatchWarning, isNull);
      await rig.engine.report();
      final r = rig.server.requests.lastWhere((q) => q.path.endsWith('/report'));
      expect(r.headers.containsKey('x-relay-security-patch'), isFalse);
    });
  });
}
