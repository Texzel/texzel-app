import 'package:flutter/services.dart';
import 'package:omi/integrations/texzel/seal/sec10_codec.dart';
import 'package:omi/integrations/texzel/seal/phone_signer.dart';

/// [PhoneKey] over the Android key store (`PhoneKeyChannel.kt`). The private half never leaves the key store: the app asks it to agree on a
/// secret and to sign, and gets bytes back. On Android 12 and later the key is made for key agreement in the key store (in the secure
/// hardware where the phone has it). On older phones the native side keeps the key wrapped by a key store key.
///
/// This file is the only Flutter part of the phone signing code. The headless relay (tool/relay_headless.dart) compiles with plain Dart, so
/// nothing it imports may reach this file.
class KeystorePhoneKey implements PhoneKey {
  KeystorePhoneKey({MethodChannel? channel}) : _c = channel ?? const MethodChannel('com.texzel.app/phone_key');
  final MethodChannel _c;

  Future<Uint8List?> _bytes(String method, [Object? args]) async => (await _c.invokeMethod<Uint8List>(method, args));

  @override
  Future<Uint8List?> publicKey() => _bytes('publicKey');

  @override
  Future<Uint8List> create() async => (await _bytes('create'))!;

  @override
  Future<Uint8List> ecdh(Uint8List peerPublic) async => (await _bytes('ecdh', peerPublic))!;

  @override
  Future<Uint8List> sign(Uint8List message) async => derToRaw((await _bytes('sign', message))!);

  @override
  Future<void> delete() => _c.invokeMethod<void>('delete');
}
