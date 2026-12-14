import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/integrations/texzel/update/tuf/texzel_target.dart';
import 'package:omi/integrations/texzel/update/tuf/tuf_client.dart';
import 'package:omi/integrations/texzel/update/tuf/tuf_errors.dart';
import 'package:omi/integrations/texzel/update/tuf/tuf_updates.dart';

import '../../../support/tuf_vectors.dart';

/// Every case of `test/fixtures/tuf/vectors.json`. The repositories were written by the real release tool (texzel-updates) and the expected results were
/// checked against python-tuf's `ngclient` when the vectors were made, so a failure here is a difference between this client and the reference client.
void main() {
  final all = readVectors();
  final vectors = (all['vectors'] as List).cast<Map<String, dynamic>>();

  test('the vector file has the cases that the plan asks for', () {
    final names = vectors.map((v) => v['name']).toSet();
    expect(names, containsAll([
      'good',
      'forged_target_byte',
      'rollback_targets_version',
      'rollback_snapshot_version',
      'expired_timestamp',
      'rotation_chain',
      'root_v2_one_signature',
      'custom_fields_and_channels',
      'mirror_one_down',
    ]));
    expect(vectors.length, greaterThanOrEqualTo(30));
  });

  for (final vector in vectors) {
    test('${vector['name']}: ${vector['about']}', () async {
      final root = vectorRoot(vector['root'] as String);
      final store = MemoryTufStore();
      final tmp = Directory.systemTemp.createTempSync('tufvec');
      addTearDown(() => tmp.deleteSync(recursive: true));
      var number = 0;
      for (final step in (vector['steps'] as List).cast<Map<String, dynamic>>()) {
        number++;
        final mirrors = (step['mirrors'] as List).cast<Map<String, dynamic>>();
        final fetcher = VectorFetcher(mirrors);
        final source = TufUpdateSource(trustedRoot: root, store: store, fetcher: fetcher, now: () => DateTime.parse(step['now'] as String));
        final want = step['expect'] as Map<String, dynamic>;
        final label = '${vector['name']} step $number';

        Map<String, Object?> got;
        try {
          got = await source.onMirrors([for (var i = 0; i < mirrors.length; i++) mirrorUrl(i)], (client) async {
            final state = await client.refresh();
            final downloaded = <String, String>{};
            for (final path in ((step['download'] as List?) ?? const []).cast<String>()) {
              final info = state.targets.targets[path];
              if (info == null) throw TufException(TufFailure.inconsistent, '$path is not listed');
              final file = File('${tmp.path}/${path.replaceAll('/', '_')}');
              await client.downloadTarget(info, file);
              downloaded[path] = sha256.convert(file.readAsBytesSync()).toString();
            }
            for (final s in ((step['select'] as List?) ?? const []).cast<Map<String, dynamic>>()) {
              final pick = bestAppRelease(
                state.targets.targets,
                s['channel'] as String,
                Compat(serverApi: s['server_api'] as String?),
                s['installed'] as String,
              );
              final expected = s['expect'] as Map<String, dynamic>;
              expect(pick.release?.version, expected['version'], reason: '$label select ${s['channel']} installed ${s['installed']}');
              if (expected['path'] != null) expect(pick.release?.path, expected['path'], reason: label);
              if (expected['held'] != null) expect(pick.held, contains(expected['held'] as String), reason: label);
            }
            return {
              'ok': true,
              'root_version': state.root.version,
              'targets': state.targets.targets.keys.toList()..sort(),
              if (downloaded.isNotEmpty) 'downloaded': downloaded,
            };
          });
        } on TufException catch (e) {
          got = {'error': e.kind.name};
        }

        if (want.containsKey('error')) {
          expect(got['error'], want['error'], reason: '$label: ${jsonEncode(got)}');
        } else {
          expect(got['ok'], isTrue, reason: '$label: ${jsonEncode(got)}');
          expect(got['root_version'], want['root_version'], reason: label);
          expect(got['targets'], want['targets'], reason: label);
          final files = (want['downloaded'] as Map?)?.cast<String, String>() ?? const <String, String>{};
          expect(got['downloaded'] ?? const <String, String>{}, files, reason: label);
        }
      }
    });
  }
}
