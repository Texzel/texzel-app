import 'package:flutter_test/flutter_test.dart';
import 'package:omi/integrations/texzel/update/tuf/texzel_target.dart';
import 'package:omi/integrations/texzel/update/tuf/tuf_metadata.dart';

TargetFileInfo target(String path, Map<String, Object?>? texzel, {int length = 10}) =>
    TargetFileInfo(path: path, length: length, hashes: const {'sha256': 'aa'}, custom: texzel == null ? null : {'texzel': texzel});

Map<String, Object?> fields(String version, {String part = 'app', String? channel, Map<String, Object?> requires = const {}, String notes = 'https://example.invalid/n'}) =>
    {'part': part, 'version': version, 'channel': channel ?? channelOf(version) ?? 'stable', 'released': '2026-12-01', 'security': false, 'requires': requires, 'commit': 'abc1234', 'notes': notes};

Map<String, TargetFileInfo> listOf(Map<String, Map<String, Object?>?> entries) => {for (final e in entries.entries) e.key: target(e.key, e.value)};

void main() {
  group('versions', () {
    test('numbers compare as numbers, and a missing number is 0', () {
      expect(compareTexzelVersions('0.10.0', '0.9.9'), greaterThan(0));
      expect(compareTexzelVersions('0.2.4', '0.2.10'), lessThan(0));
      expect(compareTexzelVersions('1.2', '1.2.0'), 0);
      expect(compareTexzelVersions('v1.2.3', '1.2.3'), 0);
      expect(compareTexzelVersions('0.3.0+12', '0.3.0'), 0);
    });

    test('a dev build comes before a beta and a beta before its release', () {
      expect(compareTexzelVersions('0.3.0-beta.1', '0.3.0'), lessThan(0));
      expect(compareTexzelVersions('0.3.0-dev.9', '0.3.0-beta.1'), lessThan(0));
      expect(compareTexzelVersions('0.3.0-beta.2', '0.3.0-beta.10'), lessThan(0));
      expect(compareTexzelVersions('0.4.0-beta.1', '0.3.0'), greaterThan(0));
    });

    test('the channel of a version', () {
      expect(channelOf('1.2.3'), 'stable');
      expect(channelOf('1.2.3-beta.2'), 'beta');
      expect(channelOf('1.2.3-dev.1'), 'dev');
      expect(channelOf('1.2'), isNull);
      expect(channelOf('1.2.3-rc1'), isNull);
      expect(channelOf('v1.2.3'), isNull);
    });

    test('the tests of a requires field', () {
      expect(satisfies('1.3', '>=1.2'), isTrue);
      expect(satisfies('1.2', '>=1.2'), isTrue);
      expect(satisfies('1.1', '>=1.2'), isFalse);
      expect(satisfies('1.2', '1.2'), isTrue);
      expect(satisfies('2.0', '<2'), isFalse);
      expect(satisfies('1.2', 'newer'), isFalse);
      expect(satisfies('x', '>=1'), isFalse);
    });

    test('compat tests only what it knows', () {
      expect(const Compat().problem({'proto': 9, 'server_api': '>=9.0'}), '');
      const known = Compat(serverApi: '1.2', protos: {1});
      expect(known.problem({'proto': 1, 'server_api': '>=1.2'}), '');
      expect(known.problem({'proto': 2}), contains('wire protocol 2'));
      expect(known.problem({'server_api': '>=1.3'}), contains('server API >=1.3'));
    });
  });

  group('which targets are app releases', () {
    test('a clean release is read with its fields', () {
      final r = appReleases(listOf({'app/stable/texzel-0.3.0.apk': fields('0.3.0')}), 'stable').single;
      expect(r.version, '0.3.0');
      expect(r.channel, 'stable');
      expect(r.notes, 'https://example.invalid/n');
      expect(r.security, isFalse);
    });

    final bad = <String, Map<String, Map<String, Object?>?>>{
      'another part': {'app/stable/texzel-0.3.0.apk': fields('0.3.0', part: 'tray')},
      'no texzel fields': {'app/stable/texzel-0.3.0.apk': null},
      'a path outside app/': {'fw/cv1/stable/texzel-0.3.0.apk': fields('0.3.0')},
      'a label that disagrees with the folder': {'app/stable/texzel-0.3.0.apk': fields('0.3.0', channel: 'beta')},
      'a beta version in the stable folder': {'app/stable/texzel-0.3.0-beta.1.apk': fields('0.3.0-beta.1', channel: 'stable')},
      'a file name that does not carry the version': {'app/stable/texzel-0.3.1.apk': fields('0.3.0')},
      'another file name': {'app/stable/other-0.3.0.apk': fields('0.3.0')},
      'a version that is not X.Y.Z': {'app/stable/texzel-0.3.apk': fields('0.3', channel: 'stable')},
      'a path with no folder': {'texzel-0.3.0.apk': fields('0.3.0')},
    };
    bad.forEach((name, targets) {
      test('passed over: $name', () => expect(appReleases(listOf(targets), 'stable'), isEmpty));
    });

    test('stable takes only stable, beta takes stable and beta, dev takes all', () {
      final all = listOf({
        'app/stable/texzel-0.3.0.apk': fields('0.3.0'),
        'app/beta/texzel-0.4.0-beta.1.apk': fields('0.4.0-beta.1'),
        'app/dev/texzel-0.5.0-dev.1.apk': fields('0.5.0-dev.1'),
      });
      expect(appReleases(all, 'stable').map((r) => r.version), ['0.3.0']);
      expect(appReleases(all, 'beta').map((r) => r.version), unorderedEquals(['0.3.0', '0.4.0-beta.1']));
      expect(appReleases(all, 'dev').length, 3);
      expect(appReleases(all, 'anything else').map((r) => r.version), ['0.3.0']);
    });
  });

  group('the newest release that fits', () {
    final list = listOf({
      'app/stable/texzel-0.2.0.apk': fields('0.2.0'),
      'app/stable/texzel-0.3.0.apk': fields('0.3.0', requires: {'server_api': '>=1.2'}),
      'app/stable/texzel-0.10.0.apk': fields('0.10.0', requires: {'server_api': '>=2.0'}),
      'app/beta/texzel-0.11.0-beta.1.apk': fields('0.11.0-beta.1'),
    });

    test('ten is newer than nine, and a release that needs a newer server is held back with the reason', () {
      final pick = bestAppRelease(list, 'stable', const Compat(serverApi: '1.2'), '0.2.0');
      expect(pick.release?.version, '0.3.0');
      expect(pick.held, 'Version 0.10.0 is not offered yet: it needs server API >=2.0, and your server has 1.2.');
    });

    test('an unknown server is not tested', () {
      expect(bestAppRelease(list, 'stable', const Compat(), '0.2.0').release?.version, '0.10.0');
    });

    test('never the same version or an older one', () {
      expect(bestAppRelease(list, 'stable', const Compat(serverApi: '2.0'), '0.10.0').release, isNull);
      expect(bestAppRelease(list, 'stable', const Compat(serverApi: '2.0'), '0.11.0').release, isNull);
    });

    test('a stable app is never offered a beta, and a beta app takes the highest of both', () {
      expect(bestAppRelease(list, 'stable', const Compat(), '0.2.0').release?.channel, 'stable');
      expect(bestAppRelease(list, 'beta', const Compat(), '0.2.0').release?.version, '0.11.0-beta.1');
    });

    test('a beta is older than its own release', () {
      final both = listOf({'app/stable/texzel-0.4.0.apk': fields('0.4.0'), 'app/beta/texzel-0.4.0-beta.1.apk': fields('0.4.0-beta.1')});
      expect(bestAppRelease(both, 'beta', const Compat(), '0.3.0').release?.version, '0.4.0');
      expect(bestAppRelease(both, 'beta', const Compat(), '0.4.0-beta.1').release?.version, '0.4.0');
    });
  });
}
