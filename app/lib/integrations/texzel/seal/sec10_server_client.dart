import 'dart:typed_data';

import 'package:omi/integrations/connectors/texzel_server/texzel_server_api.dart';
import 'package:omi/integrations/texzel/seal/sec10_codec.dart';

/// The answer of step 1: the server's key (Ks), or why there is none.
class RegisterAnswer {
  const RegisterAnswer({this.serverKey, this.kidChanged = false});
  final Uint8List? serverKey;
  final bool kidChanged;
}

/// The server calls sealed audio needs, in one place (`docs/sec10-server-api.md` of the server). Every call answers null or false when the network fails or
/// the server refuses, and the caller says so to the owner in plain words. These routes are the owner's: the app's API token must be an owner token.
class Sec10ServerClient {
  Sec10ServerClient(this._apiFactory);
  final TexzelServerApi Function() _apiFactory;

  Future<T> _call<T>(T failed, Future<T> Function(TexzelServerApi api) run) async {
    final api = _apiFactory();
    try {
      return await run(api);
    } on NetworkFailure {
      return failed;
    } finally {
      api.dispose();
    }
  }

  static String _path(String deviceId, String tail) => '/api/v1/devices/${Uri.encodeComponent(deviceId)}/security$tail';

  /// Step 1 of enrollment: gives the server the recorder's device key (Kd, from `enroll hello`). The answer is the server's active public key (Ks),
  /// which goes into `enroll set`. [replace] is sent only when the owner erased the recorder (the server then drops the old Kd). The answer has no
  /// key when the server refuses or is not reachable, and [RegisterAnswer.kidChanged] when the server holds another Kd for this recorder (409 `kid_changed`).
  Future<RegisterAnswer> registerDevice(String deviceId, Uint8List deviceKey, {bool replace = false}) => _call(const RegisterAnswer(), (api) async {
        final r = await api.putJson(_path(deviceId, ''), {'pub': b64u(deviceKey), if (replace) 'replace': true});
        if (r.status == 409 && r.json['code'] == 'kid_changed') return const RegisterAnswer(kidChanged: true);
        final server = r.ok ? r.json['server'] : null;
        final pub = server is Map ? server['pub'] : null;
        return RegisterAnswer(serverKey: pub is String ? unb64u(pub) : null);
      });

  /// Step 2: the recorder accepted the server key. [serverKid] is the `kid` its `enroll set` answered with.
  Future<bool> confirm(String deviceId, String serverKid) => _call(false, (api) async => (await api.postJson(_path(deviceId, '/confirm'), {'server_kid': serverKid})).ok);

  /// Gives the server this phone's public key (Kv), so it knows which key new segments are sealed to.
  Future<bool> setViewer(String deviceId, Uint8List viewerKey, String relayId) =>
      _call(false, (api) async => (await api.putJson(_path(deviceId, '/viewer'), {'pub': b64u(viewerKey), 'relay_id': relayId})).ok);

  /// Asks the server to sign and send `forget_phone` to the recorder. Used when the recorder is out of range of this phone: the holding relay delivers it.
  Future<bool> forgetPhone(String deviceId) => _call(false, (api) async => (await api.deleteJson(_path(deviceId, '/viewer'))).ok);
}
