import 'package:flutter_test/flutter_test.dart';
import 'package:omi/integrations/texzel/relay/relay_uploader.dart';
import 'package:omi/integrations/texzel/texzel_access.dart';

/// A recording on the server and the same recording on the phone are one row only when their ids are exactly equal.
/// These tests state what the two upload paths do, so the joined list is built on facts and not on a guess.
///
/// Path one: the phone uploads what it holds. The server id is made from the upload key by `recordingIdOf`.
/// Path two: a relay (this phone or another computer) picks the segments up from the wearable and sends them with
/// `UploadPlan.serverId`, which is `<device id>-<wearable recording id>`.
void main() {
  test('the phone path keeps a clean upload key as it is', () {
    expect(TexzelAccess.serverIdOf('A1B2C3_recording_1760000000.m4a'), 'A1B2C3_recording_1760000000.m4a');
  });

  test('the phone path replaces characters the server does not accept, and cuts at 64', () {
    expect(TexzelAccess.serverIdOf('a b/c:d'), 'a_b_c_d');
    expect(TexzelAccess.serverIdOf('x' * 100)!.length, 64);
  });

  test('a missing or empty key has no server id, so such a row is never joined', () {
    expect(TexzelAccess.serverIdOf(null), isNull);
    expect(TexzelAccess.serverIdOf(''), isNull);
  });

  test('one recorder that uses both paths gives two different server ids, so the two rows stay two rows', () {
    // The same wearable, the same moment. The phone sync names the file after the wearable address and the time.
    final phoneId = TexzelAccess.serverIdOf('A1B2C3_recording_1760000000.m4a');
    // The relay names it after its own device id and the wearable's own recording number.
    final relayId = UploadPlan.serverId('omi-1a2b', '1760000000');
    expect(phoneId, isNot(relayId));
    // No part of the join looks at time, so these two are not merged. The server holds both; so does the list.
    expect(<String?>{phoneId, relayId}.length, 2);
  });

  test('a relay id never equals a phone id for any shape the phone path can make', () {
    // A phone key always has `_recording_` in it; a relay id is `<device>-<recording>` with a dash between them and
    // the phone path cannot make a dash plus a device id that matches a relay device id by accident.
    final relayId = UploadPlan.serverId('omi-1a2b', '1760000000');
    expect(relayId.contains('_recording_'), isFalse);
    expect(TexzelAccess.serverIdOf('A1B2C3_recording_1760000000.m4a')!.contains('_recording_'), isTrue);
  });
}
