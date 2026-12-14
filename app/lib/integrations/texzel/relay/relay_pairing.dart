import 'package:omi/integrations/connectors/texzel_server/server_pins.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_api.dart';

/// What the Add a phone dialog on the server gives: a link `texzel://pair?s=<address>&c=<code>` in the QR (the phone's camera app opens it
/// in this app), or the address and the code typed by hand.
class PairingOffer {
  const PairingOffer(this.server, this.code, [this.pins = ServerPins.none]);

  final String server;
  final String code;

  /// `k` and `k2` of the link (the server key and the next key). Empty for a typed address: then the phone's own trust list decides.
  final ServerPins pins;

  /// The link of the QR, or null when [text] is not one.
  static PairingOffer? fromLink(String text) {
    final uri = Uri.tryParse(text.trim());
    // texzel:// is the link the server makes.
    if (uri == null || uri.scheme != 'texzel' || uri.host != 'pair') return null;
    final server = uri.queryParameters['s'] ?? '';
    final code = uri.queryParameters['c'] ?? '';
    if (TexzelServerApi.normalizeBase(server).isEmpty || normalCode(code).length != codeLength) return null;
    return PairingOffer(TexzelServerApi.normalizeBase(server), normalCode(code), ServerPins.of([uri.queryParameters['k'], uri.queryParameters['k2']]));
  }

  static const codeLength = 8;

  /// Upper case, letters and digits only: "k7m2-qxrt" and "K7M2QXRT" are one code.
  static String normalCode(String raw) => raw.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

  /// What a person typed: the server address and the code. Null when either cannot be right.
  static PairingOffer? typed(String address, String code) {
    final a = address.trim();
    final server = TexzelServerApi.normalizeBase(a.isEmpty || a.contains('://') ? a : 'https://$a');
    final c = normalCode(code);
    return server.isEmpty || c.length != codeLength ? null : PairingOffer(server, c);
  }
}

class PairingResult {
  const PairingResult({this.server = '', this.token = '', this.relayId = '', this.name = '', this.error = '', this.pins = ServerPins.none});

  final String server;
  final String token;
  final String relayId;

  /// The pins of the link, to keep with the token.
  final ServerPins pins;
  final String name;

  /// In words the owner reads, when the server refused or could not be reached.
  final String error;

  bool get ok => error.isEmpty && token.isNotEmpty;
}

/// Trades a pairing code for a token and a relay id (`POST /api/v1/relays/pair`). The code is the only proof, so the server counts wrong guesses
/// and answers 429 after a few; this never retries by itself.
class RelayPairing {
  RelayPairing({TexzelServerApi Function(String server, ServerPins pins)? apiFor}) : _apiFor = apiFor ?? ((s, pins) => TexzelServerApi(baseUrl: s, token: '', pins: pins));

  final TexzelServerApi Function(String server, ServerPins pins) _apiFor;

  Future<PairingResult> redeem(PairingOffer offer, {String deviceName = '', String platform = '', String app = ''}) async {
    final api = _apiFor(offer.server, offer.pins);
    try {
      final res = await api.pair(offer.code, name: deviceName, platform: platform, app: app);
      if (res.ok) {
        return PairingResult(server: offer.server, token: res.json['token'] as String? ?? '', relayId: res.json['relay_id'] as String? ?? '', name: res.json['name'] as String? ?? '', pins: offer.pins);
      }
      final detail = res.json['detail'];
      final message = detail is Map && detail['message'] is String ? detail['message'] as String : '';
      return PairingResult(error: switch (res.status) {
        404 => message.isNotEmpty ? message : 'That code is not valid. It works one time and expires after 10 minutes.',
        429 => 'Too many wrong codes. Wait a minute and try again.',
        _ => 'The server refused the code (${res.status}).',
      });
    } on NetworkFailure catch (e) {
      return PairingResult(error: switch (e.reason) {
        'no server address' => 'That is not a server address. Use an address that starts with https://.',
        NetworkFailure.certificateChanged => serverCertificateChangedText,
        'timed out' => 'The server did not answer.',
        _ => 'Cannot reach the server. Check the address and that this phone can reach it.',
      });
    } finally {
      api.dispose();
    }
  }
}
