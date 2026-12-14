import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:pointycastle/export.dart';

/// Seals the phone's own upload queue at rest. A memo recorded with the phone's microphone waits on the phone until the server
/// confirms it. Each piece is written as AES-256-GCM cipher text, so a copy of the app's folder without the key opens nothing.
///
/// A sealed piece is `TXQ1`, a 12 byte nonce, then the cipher text with its 16 byte tag. The name of the piece goes in as the authenticated data, so
/// a piece moved to another memo does not open. A file that does not start with `TXQ1` was written plain by an older version and is read as it is.
class QueueVault {
  QueueVault(this._keys, {Random? random}) : _random = random ?? Random.secure();

  final QueueKeys _keys;
  final Random _random;

  static final _magic = Uint8List.fromList(utf8.encode('TXQ1'));

  static bool isSealed(Uint8List blob) => blob.length >= 4 && blob[0] == _magic[0] && blob[1] == _magic[1] && blob[2] == _magic[2] && blob[3] == _magic[3];

  Uint8List _bytes(int n) => Uint8List.fromList(List<int>.generate(n, (_) => _random.nextInt(256)));

  Future<Uint8List> seal(Uint8List plain, String context) async {
    final nonce = _bytes(12);
    final cipher = GCMBlockCipher(AESEngine())..init(true, AEADParameters(KeyParameter(await _keys.key()), 128, nonce, Uint8List.fromList(utf8.encode(context))));
    final body = cipher.process(plain);
    return Uint8List.fromList([..._magic, ...nonce, ...body]);
  }

  /// The plain bytes. Throws [QueueSealError] for a piece that does not open: the wrong key, another name or a changed file.
  Future<Uint8List> open(Uint8List blob, String context) async {
    if (!isSealed(blob)) return blob;
    if (blob.length < 4 + 12 + 16) throw const QueueSealError();
    try {
      final cipher = GCMBlockCipher(AESEngine())
        ..init(false, AEADParameters(KeyParameter(await _keys.key()), 128, Uint8List.sublistView(blob, 4, 16), Uint8List.fromList(utf8.encode(context))));
      return cipher.process(Uint8List.sublistView(blob, 16));
    } on InvalidCipherTextException {
      throw const QueueSealError();
    }
  }
}

/// A sealed piece that does not open. Carries no key or content.
class QueueSealError implements Exception {
  const QueueSealError();
  @override
  String toString() => 'QueueSealError(the queue does not open with this key)';
}

/// Where the 32 byte key is kept.
abstract class QueueKeys {
  Future<Uint8List> key();
}

/// The key in the secure storage of the phone (the Android Keystore wraps it). Made once, on first use, and never leaves the app.
class SecureQueueKeys implements QueueKeys {
  SecureQueueKeys({FlutterSecureStorage? storage, Random? random})
      : _storage = storage ?? const FlutterSecureStorage(),
        _random = random ?? Random.secure();

  static const _name = 'texzelQueueKey';

  final FlutterSecureStorage _storage;
  final Random _random;
  Future<Uint8List>? _loading;

  @override
  Future<Uint8List> key() => _loading ??= _load();

  Future<Uint8List> _load() async {
    final stored = await _storage.read(key: _name);
    if (stored != null && stored.length == 64) return Uint8List.fromList(List<int>.generate(32, (i) => int.parse(stored.substring(i * 2, i * 2 + 2), radix: 16)));
    final fresh = Uint8List.fromList(List<int>.generate(32, (_) => _random.nextInt(256)));
    await _storage.write(key: _name, value: fresh.map((b) => b.toRadixString(16).padLeft(2, '0')).join());
    return fresh;
  }
}

/// A key held in memory, for tests.
class MemoryQueueKeys implements QueueKeys {
  MemoryQueueKeys([Uint8List? key]) : _key = key ?? Uint8List.fromList(List<int>.generate(32, (i) => i + 1));
  final Uint8List _key;

  @override
  Future<Uint8List> key() async => _key;
}
