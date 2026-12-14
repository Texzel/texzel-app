import 'dart:async';
import 'dart:typed_data';

import 'package:omi/integrations/connectors/texzel_server/ogg_opus.dart';
import 'package:omi/integrations/texzel/seal/sec10_server_client.dart';
import 'package:omi/integrations/texzel/relay/ble_layer.dart';
import 'package:omi/integrations/texzel/seal/phone_signer.dart';
import 'package:omi/integrations/texzel/seal/sec10_codec.dart';

/// Opens sealed audio for the owner to hear. The phone may always do this for the segments sealed while it was paired (owner decision of
/// 2026-11-27). It opens them in memory and makes an Ogg Opus file for the player. Nothing it makes is ever sent to the server.
class SealedPreview {
  SealedPreview(this.key, this.devices);
  final PhoneKey key;
  final SealedDevices devices;

  /// The Opus packets of a stored segment. Throws [Sec10Error] for a segment that is not for this phone or has been changed.
  Future<List<Uint8List>> packets(String deviceId, Uint8List stored) async => (await open(deviceId, stored)).packets;

  /// The opened segment, with whether it ends with its final block (false when power was lost). Throws [Sec10Error] as [packets] does.
  Future<OpenedSegment> open(String deviceId, Uint8List stored) async {
    final kd = devices.devicePublic(deviceId);
    if (kd == null) throw const Sec10Error('this phone did not enroll on that recorder');
    final opened = await openSegment(stored, key, kd);
    if (opened.header.deviceId != deviceId) throw const Sec10Error('the segment is from another recorder');
    return opened;
  }

  /// An Ogg Opus file of one segment, for the player.
  Future<Uint8List> ogg(String deviceId, Uint8List stored) async => OggOpus.encode(await packets(deviceId, stored));
}

enum EnrollResult { done, serverKeyMissing, notReady, refused, serverRefused, recorderErased }

enum ForgetResult { done, notInRange, refused, offline }

/// Talks the `enroll` and `forget_phone` lines to a recorder over a link, and keeps the answer in the phone's own store.
class Sec10Service {
  Sec10Service({required this.key, required this.devices, required this.server, String Function()? relayId, this.timeout = const Duration(seconds: 8)}) : _relayId = relayId ?? (() => '');

  final PhoneKey key;
  final SealedDevices devices;
  final Sec10ServerClient server;
  final Duration timeout;
  final String Function() _relayId;

  late final PhoneSigner signer = PhoneSigner(key, devices);
  late final SealedPreview preview = SealedPreview(key, devices);

  Future<Map<String, dynamic>?> _ask(BleLink link, Map<String, Object?> line, bool Function(Map<String, dynamic>) answer) async {
    final c = Completer<Map<String, dynamic>>();
    final sub = link.events.listen((m) {
      if (!c.isCompleted && answer(m)) c.complete(m);
    });
    try {
      await link.write(line);
      return await c.future.timeout(timeout);
    } on TimeoutException {
      return null;
    } finally {
      await sub.cancel();
    }
  }

  /// Enrolls the phone on a recorder whose pairing window is open. The steps, each checked before the next:
  /// `hello` gives the recorder's key (Kd), the server keeps it and answers with its own key (Ks), `set` writes Ks and this phone's key (Kv) into
  /// the recorder, the server is told the recorder accepted, and told which phone key new segments are sealed to.
  ///
  /// [replace] is true only when the owner says the recorder was erased. Its new key then replaces the old one on the server. Audio still on the card
  /// was sealed under the old key and the server can not open it, so upload before an erase.
  Future<EnrollResult> enroll(BleLink link, {bool replace = false}) async {
    final hello = await _ask(link, {'enroll': 'hello'}, (m) => m.containsKey('enrolled'));
    final kdText = hello?['pub'];
    if (hello == null || kdText is! String) return EnrollResult.notReady;
    final kd = unb64u(kdText);
    if (!isOnCurve(kd) || hex(kidOf(kd)) != hello['kid']) return EnrollResult.notReady;
    final registered = await server.registerDevice(link.deviceId, kd, replace: replace);
    if (registered.kidChanged) return EnrollResult.recorderErased;
    final ks = registered.serverKey;
    if (ks == null || !isOnCurve(ks)) return EnrollResult.serverKeyMissing;
    final kv = await key.publicKey() ?? await key.create();
    final set = await _ask(link, {'enroll': 'set', 'server': b64u(ks), 'viewer': b64u(kv)}, (m) => m['enroll'] == 'set');
    if (set == null || set['ok'] != true) return EnrollResult.refused;
    await devices.add(link.deviceId, kd);
    final kidS = set['kid'];
    if (kidS is! String || !await server.confirm(link.deviceId, kidS)) return EnrollResult.serverRefused;
    if (!await server.setViewer(link.deviceId, kv, _relayId())) return EnrollResult.serverRefused;
    return EnrollResult.done;
  }

  /// Sends a signed `forget_phone` to the recorder: it forgets this phone key and every Bluetooth bond. When the recorder is out of range the
  /// server signs and sends it instead (the holding relay delivers it).
  Future<ForgetResult> forget(String deviceId, BleLink? link) async {
    if (link == null || !link.isOpen) {
      if (!await server.forgetPhone(deviceId)) return ForgetResult.notInRange;
      await _dropLocal(deviceId);
      return ForgetResult.done;
    }
    final command = await signer.wrap(deviceId, {'cmd': 'forget_phone'});
    final answer = await _ask(link, command, (m) => (m['cmd'] == 'forget_phone' || m['cmd'] == 'signed') && m.containsKey('note'));
    if (answer == null) return ForgetResult.notInRange;
    if (answer['note'] != 'ack') return ForgetResult.refused;
    await server.forgetPhone(deviceId); // so the server stops sealing to this key in its own records; the recorder has already forgotten it
    await _dropLocal(deviceId);
    return ForgetResult.done;
  }

  Future<void> _dropLocal(String deviceId) async {
    await devices.remove(deviceId);
    if (devices.ids.isEmpty) await key.delete();
  }
}
