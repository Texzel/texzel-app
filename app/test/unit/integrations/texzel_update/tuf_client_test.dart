import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omi/integrations/texzel/update/tuf/tuf_client.dart';
import 'package:omi/integrations/texzel/update/tuf/tuf_errors.dart';
import 'package:omi/integrations/texzel/update/tuf/tuf_metadata.dart';
import 'package:omi/integrations/texzel/update/tuf/tuf_updates.dart';
import 'package:omi/integrations/texzel/update/tuf/update_root.dart';

import '../../../support/tuf_vectors.dart';

/// Changes the bytes of one file on the way, to make a fault that the vectors do not have.
class PatchFetcher implements TufFetcher {
  PatchFetcher(this.inner, this.patch);
  final TufFetcher inner;
  final Uint8List Function(String url, Uint8List bytes) patch;

  @override
  Future<Stream<List<int>>> open(String url) async {
    final all = BytesBuilder();
    await for (final c in await inner.open(url)) {
      all.add(c);
    }
    return Stream.value(patch(url, all.takeBytes()));
  }
}

final DateTime day1 = DateTime.utc(2026, 12, 2);
final List<Map<String, dynamic>> oneGoodMirror = [
  {'repo': 'good'}
];

Future<TufException?> refreshFault(TufFetcher fetcher, {Uint8List? root, TufStore? store, DateTime? now}) async {
  final client = TufClient(trustedRoot: root ?? vectorRoot('root.json'), store: store ?? MemoryTufStore(), fetcher: fetcher, baseUrl: mirrorUrl(0), now: () => now ?? day1);
  try {
    await client.refresh();
    return null;
  } on TufException catch (e) {
    return e;
  }
}

Uint8List reencode(Uint8List bytes, void Function(Map<String, dynamic> doc) change, {bool indent = false}) {
  final doc = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
  change(doc);
  return Uint8List.fromList(utf8.encode(indent ? const JsonEncoder.withIndent('    ').convert(doc) : jsonEncode(doc)));
}

void main() {
  group('a changed file is refused, a re-written one is not', () {
    test('the untouched repository passes', () async {
      expect(await refreshFault(VectorFetcher(oneGoodMirror)), isNull);
    });

    test('one flipped character of a signature', () async {
      final f = PatchFetcher(VectorFetcher(oneGoodMirror), (url, b) {
        if (!url.endsWith('/timestamp.json')) return b;
        return reencode(b, (d) {
          final sig = (d['signatures'] as List).first as Map<String, dynamic>;
          final s = sig['sig'] as String;
          sig['sig'] = (s[0] == '0' ? '1' : '0') + s.substring(1);
        });
      });
      expect((await refreshFault(f))?.kind, TufFailure.unsigned);
    });

    test('a signed value changed after signing (a target length)', () async {
      final f = PatchFetcher(VectorFetcher(oneGoodMirror), (url, b) {
        if (!url.endsWith('.targets.json')) return b;
        return reencode(b, (d) {
          final t = (d['signed'] as Map<String, dynamic>)['targets'] as Map<String, dynamic>;
          (t.values.first as Map<String, dynamic>)['length'] += 1;
        });
      });
      expect((await refreshFault(f))?.kind, TufFailure.unsigned);
    });

    test('the expiry of the snapshot moved forward', () async {
      final f = PatchFetcher(VectorFetcher(oneGoodMirror), (url, b) {
        if (!url.endsWith('.snapshot.json')) return b;
        return reencode(b, (d) => (d['signed'] as Map<String, dynamic>)['expires'] = '2099-01-01T00:00:00Z');
      });
      expect((await refreshFault(f))?.kind, TufFailure.unsigned);
    });

    test('the bundled root itself changed', () async {
      final root = reencode(vectorRoot('root.json'), (d) => (d['signed'] as Map<String, dynamic>)['expires'] = '2099-01-01T00:00:00Z');
      expect((await refreshFault(VectorFetcher(oneGoodMirror), root: root))?.kind, TufFailure.unsigned);
    });

    test('the same files with other key order and indentation still verify, because the signature is over the canonical form', () async {
      final f = PatchFetcher(VectorFetcher(oneGoodMirror), (url, b) {
        if (!url.endsWith('.json')) return b;
        return reencode(b, (d) {
          final reversed = Map<String, dynamic>.fromEntries(d.entries.toList().reversed);
          d
            ..clear()
            ..addAll(reversed);
        }, indent: true);
      });
      expect(await refreshFault(f), isNull);
    });

    test('a metadata file longer than its limit is refused before it is read to the end', () async {
      final f = PatchFetcher(VectorFetcher(oneGoodMirror), (url, b) => url.endsWith('/timestamp.json') ? Uint8List.fromList([...b, ...List.filled(20000, 0x20)]) : b);
      expect((await refreshFault(f))?.kind, TufFailure.hash);
    });

    test('a file that is not JSON is unreadable, not a refusal', () async {
      final f = PatchFetcher(VectorFetcher(oneGoodMirror), (url, b) => url.endsWith('/timestamp.json') ? Uint8List.fromList(utf8.encode('<html>captive portal</html>')) : b);
      final fault = await refreshFault(f);
      expect(fault?.kind, TufFailure.malformed);
      expect(fault!.kind.isRefusal, isFalse);
    });
  });

  group('what is kept between checks', () {
    test('a client that starts again from the same folder still refuses a rollback', () async {
      final dir = Directory.systemTemp.createTempSync('tufstore');
      addTearDown(() => dir.deleteSync(recursive: true));
      expect(await refreshFault(VectorFetcher(oneGoodMirror), store: DirTufStore(dir)), isNull);
      expect(File('${dir.path}/timestamp.json').existsSync(), isTrue);
      final older = VectorFetcher([
        {'repo': 'old'}
      ]);
      expect((await refreshFault(older, store: DirTufStore(dir)))?.kind, TufFailure.rollback);
    });

    test('a refused list leaves the saved state as it was', () async {
      final store = MemoryTufStore();
      expect(await refreshFault(VectorFetcher(oneGoodMirror), store: store), isNull);
      final before = Map.of(store.files);
      final older = VectorFetcher([
        {'repo': 'old'}
      ]);
      expect((await refreshFault(older, store: store))?.kind, TufFailure.rollback);
      expect(store.files.keys, before.keys);
      for (final e in before.entries) {
        expect(store.files[e.key], e.value, reason: e.key);
      }
    });

    test('an expired timestamp is not saved as the newest', () async {
      final store = MemoryTufStore();
      expect((await refreshFault(VectorFetcher(oneGoodMirror), store: store, now: DateTime.utc(2026, 12, 9)))?.kind, TufFailure.expired);
      expect(store.files.containsKey('timestamp.json'), isFalse);
    });

    test('the clock is read for every check: a list that was fine yesterday is expired today', () async {
      final store = MemoryTufStore();
      expect(await refreshFault(VectorFetcher(oneGoodMirror), store: store, now: DateTime.utc(2026, 12, 7)), isNull);
      expect((await refreshFault(VectorFetcher(oneGoodMirror), store: store, now: DateTime.utc(2026, 12, 9)))?.kind, TufFailure.expired);
    });
  });

  group('the mirrors', () {
    Future<TufUpdateSource> source(VectorFetcher f) async => TufUpdateSource(trustedRoot: vectorRoot('root.json'), store: MemoryTufStore(), fetcher: f, now: () => day1);

    test('the first mirror is asked first and the second is not asked when the first answers', () async {
      final f = VectorFetcher([
        {'repo': 'good'},
        {'repo': 'good'}
      ]);
      final check = await (await source(f)).look([mirrorUrl(0), mirrorUrl(1)], installed: '0.2.0');
      expect(check.release?.version, '0.3.0');
      expect(f.asked.first, startsWith('https://mirror0.test'));
      expect(f.asked.any((u) => u.contains('mirror1.test')), isFalse);
    });

    test('the second mirror is asked when the first is down, and then the signed list is the same', () async {
      final f = VectorFetcher([
        {'repo': 'good', 'down': true},
        {'repo': 'good'}
      ]);
      final check = await (await source(f)).look([mirrorUrl(0), mirrorUrl(1)], installed: '0.2.0');
      expect(check.release?.version, '0.3.0');
      expect(f.asked.where((u) => u.contains('mirror1.test')), isNotEmpty);
    });

    test('with the most serious reason when none works: a refusal beats an unreachable mirror', () async {
      final f = VectorFetcher([
        {'repo': 'good', 'down': true},
        {'repo': 'timestamp_other_key'}
      ]);
      await expectLater((await source(f)).look([mirrorUrl(0), mirrorUrl(1)], installed: '0.2.0'), throwsA(isA<TufException>().having((e) => e.kind, 'kind', TufFailure.unsigned)));
    });

    test('with no mirror at all there is no network call', () async {
      final f = VectorFetcher(const []);
      await expectLater((await source(f)).look(['', '  '], installed: '0.2.0'), throwsA(isA<TufException>().having((e) => e.kind, 'kind', TufFailure.unreachable)));
      expect(f.asked, isEmpty);
    });

    test('the file comes from the mirror that has the real bytes', () async {
      final f = VectorFetcher([
        {'repo': 'forged_target'},
        {'repo': 'good'}
      ]);
      final s = await source(f);
      final check = await s.look([mirrorUrl(0), mirrorUrl(1)], installed: '0.2.0');
      final dir = Directory.systemTemp.createTempSync('tufdl');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/texzel-0.3.0.apk');
      final hash = await s.download([mirrorUrl(0), mirrorUrl(1)], check.release!, file);
      expect(hash, check.release!.info.sha256);
      expect(file.readAsStringSync(), 'pretend app 0.3.0 bytes\n' * 5);
      expect(File('${file.path}.part').existsSync(), isFalse);
    });

    test('a changed file leaves nothing behind, not even the part file', () async {
      final f = VectorFetcher([
        {'repo': 'forged_target'}
      ]);
      final s = await source(f);
      final check = await s.look([mirrorUrl(0)], installed: '0.2.0');
      final dir = Directory.systemTemp.createTempSync('tufdl');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/texzel-0.3.0.apk');
      await expectLater(s.download([mirrorUrl(0)], check.release!, file), throwsA(isA<TufException>().having((e) => e.kind, 'kind', TufFailure.hash)));
      expect(dir.listSync(), isEmpty);
    });

    test('a file that is too large for the limit is not downloaded', () async {
      final f = VectorFetcher([
        {'repo': 'good'}
      ]);
      final s = TufUpdateSource(trustedRoot: vectorRoot('root.json'), store: MemoryTufStore(), fetcher: f, now: () => day1, maxFileBytes: 10);
      final check = await s.look([mirrorUrl(0)], installed: '0.2.0');
      await expectLater(s.download([mirrorUrl(0)], check.release!, File('${Directory.systemTemp.path}/never.apk')), throwsA(isA<TufException>()));
      expect(f.asked.any((u) => u.contains('/targets/')), isFalse);
    });
  });

  group('the shipped root', () {
    test('is a valid TUF root that signs itself, so the check runs end to end', () async {
      final doc = TufDocument.parse(texzelRoot());
      final root = doc.read<RootMeta>(rootRole);
      await verifyThreshold(root.keys, root.roles[rootRole]!, doc, 'root');
      expect(root.version, 1);
      expect(root.roles[rootRole]!.threshold, 2);
      expect(root.consistentSnapshot, isTrue);
      expect(root.roles[rootRole]!.keyids.length, 3);
    });

    test('trusts no other repository: against another root every check fails closed', () async {
      final fault = await refreshFault(VectorFetcher(oneGoodMirror), root: texzelRoot());
      expect(fault?.kind, TufFailure.unsigned);
    });

    test('is the Texzel root of the key ceremony, not the old placeholder', () {
      final src = File('lib/integrations/texzel/update/tuf/update_root.dart').readAsStringSync();
      expect(src, isNot(contains('PLACEHOLDER')));
      expect(src, contains('key ceremony of 2026-12-11'));
    });
  });

  group('a target path is only ever a plain relative path', () {
    final client = TufClient(trustedRoot: vectorRoot('root.json'), store: MemoryTufStore(), fetcher: VectorFetcher(const []), baseUrl: mirrorUrl(0));
    for (final path in ['../x', 'app/../../x', '/etc/passwd', 'app//x', 'app\\x', '', './x']) {
      test('refused: "$path"', () {
        expect(() => client.targetUrl(TargetFileInfo(path: path, length: 1, hashes: const {'sha256': 'aa'})), throwsA(isA<TufException>()));
      });
    }
  });
}
