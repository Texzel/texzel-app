import 'dart:io';
import 'dart:typed_data';

import 'package:omi/integrations/texzel/seal/sec10_codec.dart';
import 'package:pointycastle/export.dart';

/// The protocol test vectors of `texzel-fw/tests/sec10/vectors.txt`, one `name = hex` per line.
Map<String, String> loadVectors() {
  final out = <String, String>{};
  for (final line in File('test/fixtures/sec10/vectors.txt').readAsLinesSync()) {
    if (line.startsWith('#') || !line.contains(' = ')) continue;
    final i = line.indexOf(' = ');
    out[line.substring(0, i)] = line.substring(i + 3);
  }
  return out;
}

final _curve = ECDomainParameters('secp256r1');

BigInt _int(List<int> b) => b.fold(BigInt.zero, (a, e) => (a << 8) | BigInt.from(e));

Uint8List _fixed(BigInt v, int n) {
  final out = Uint8List(n);
  var x = v;
  for (var i = n - 1; i >= 0; i--) {
    out[i] = (x & BigInt.from(0xFF)).toInt();
    x >>= 8;
  }
  return out;
}

/// A phone key in memory, for tests only. The app's key is in the Android key store.
class SoftPhoneKey implements PhoneKey {
  SoftPhoneKey([Uint8List? privateKey]) : _d = privateKey == null ? null : _int(privateKey);

  /// The viewer key of the test vectors.
  factory SoftPhoneKey.hex(String sk) => SoftPhoneKey(unhex(sk));

  BigInt? _d;
  int signs = 0;

  @override
  Future<Uint8List?> publicKey() async => _d == null ? null : (_curve.G * _d!)!.getEncoded(false);

  @override
  Future<Uint8List> create() async {
    final gen = ECKeyGenerator()..init(ParametersWithRandom(ECKeyGeneratorParameters(_curve), SecureRandom('Fortuna')..seed(KeyParameter(Uint8List.fromList(List.generate(32, (i) => i * 7 + 1))))));
    _d = gen.generateKeyPair().privateKey.d;
    return (await publicKey())!;
  }

  @override
  Future<Uint8List> ecdh(Uint8List peerPublic) async {
    final q = _curve.curve.decodePoint(peerPublic)!;
    final agreement = ECDHBasicAgreement()..init(ECPrivateKey(_d, _curve));
    return _fixed(agreement.calculateAgreement(ECPublicKey(q, _curve)), 32);
  }

  @override
  Future<Uint8List> sign(Uint8List message) async {
    signs++;
    final signer = ECDSASigner(SHA256Digest())..init(true, ParametersWithRandom(PrivateKeyParameter<ECPrivateKey>(ECPrivateKey(_d, _curve)), SecureRandom('Fortuna')..seed(KeyParameter(Uint8List.fromList(List.generate(32, (i) => i + signs))))));
    final sig = signer.generateSignature(message) as ECSignature;
    return Uint8List.fromList([..._fixed(sig.r, 32), ..._fixed(sig.s, 32)]);
  }

  @override
  Future<void> delete() async => _d = null;
}

/// Checks a raw `r || s` signature against a 65 byte public key.
bool verifyRaw(Uint8List publicKey, Uint8List message, Uint8List raw) {
  final signer = ECDSASigner(SHA256Digest())..init(false, PublicKeyParameter<ECPublicKey>(ECPublicKey(_curve.curve.decodePoint(publicKey), _curve)));
  return signer.verifySignature(message, ECSignature(_int(raw.sublist(0, 32)), _int(raw.sublist(32))));
}
