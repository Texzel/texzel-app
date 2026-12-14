import 'package:flutter_test/flutter_test.dart';
import 'package:omi/integrations/texzel/watch/watch_rules.dart';
import 'package:omi/integrations/texzel/watch/watch_store.dart';

/// The shared watch folder rules (the import contract of the Texzel server) and the
/// two small pieces of state a relay keeps.
void main() {
  group('temp names (W-AC4)', () {
    test('a leading dot or tilde and the partial endings are ignored', () {
      for (final name in ['.pending-123-rec.m4a', '~rec.m4a', 'rec.m4a.tmp', 'rec.m4a.part', 'rec.m4a.crdownload', 'REC.M4A.PART', '.trashed-9-a.mp3']) {
        expect(WatchRules.isTempName(name), isTrue, reason: name);
      }
      for (final name in ['rec.m4a', 'part1.m4a', 'my.tmp.notes.wav', 'a~b.mp3']) {
        expect(WatchRules.isTempName(name), isFalse, reason: name);
      }
    });
  });

  group('formats', () {
    test('the ten audio formats and the four video formats are taken, in any letter case', () {
      for (final ext in ['wav', 'mp3', 'm4a', 'aac', 'ogg', 'opus', 'flac', 'webm', 'amr', '3gp', 'mp4', 'mov', 'mkv', 'm4v']) {
        expect(WatchRules.isSupported('Voice.${ext.toUpperCase()}'), isTrue, reason: ext);
      }
      for (final name in ['clip.avi', 'movie.wmv', 'notes.txt', 'noextension', '.m4a', 'trailingdot.']) {
        expect(WatchRules.isSupported(name), isFalse, reason: name);
      }
    });

    test('the reason names the extension', () {
      expect(WatchRules.unsupportedReason('clip.avi'), 'Not an audio format Texzel reads (.avi)');
      expect(WatchRules.unsupportedReason('noextension'), contains('no extension'));
    });
  });

  group('recording time order', () {
    final now = DateTime(2026, 11, 24, 12);
    final modified = DateTime(2026, 11, 20, 8);

    DateTime guess(String name) => RecordingTime.guess(name, modified, now: now);

    test('the date in the name wins over the modified time', () {
      expect(guess('Voice 20241125_143012.m4a'), DateTime(2024, 11, 25, 14, 30, 12));
      expect(guess('2024-11-25 14.30.12.wav'), DateTime(2024, 11, 25, 14, 30, 12));
      expect(guess('Recording_2024-11-25T14:30:12.m4a'), DateTime(2024, 11, 25, 14, 30, 12));
    });

    test('call recorder names with a two digit year', () {
      expect(guess('Voice 241125_143012.m4a'), DateTime(2024, 11, 25, 14, 30, 12));
    });

    test('a Unix time in seconds or milliseconds', () {
      final t = DateTime.fromMillisecondsSinceEpoch(1732545012345);
      expect(guess('recording_1732545012345.opus'), t);
      expect(guess('recording_1732545012.opus'), DateTime.fromMillisecondsSinceEpoch(1732545012000));
    });

    test('a date alone is local midnight', () {
      expect(guess('Meeting 2025-03-04.m4a'), DateTime(2025, 3, 4));
    });

    test('a name with no date, an impossible date or a future date falls back to the modified time', () {
      expect(guess('rec_0034.amr'), modified);
      expect(guess('20241345_143012.m4a'), modified, reason: 'month 13');
      expect(guess('20301125_143012.m4a'), modified, reason: 'after tomorrow');
      expect(guess('19800101_000000.m4a'), modified, reason: 'before 1995');
    });

    test('sorted by this guess, files come oldest first whatever their modified time', () {
      final files = {
        'Voice 20261124_090000.m4a': DateTime(2026, 11, 24, 9, 30),
        'Voice 20261123_220000.m4a': DateTime(2026, 11, 24, 9, 31),
        'rec_old.amr': DateTime(2026, 11, 22),
      };
      final names = files.keys.toList()..sort((a, b) => RecordingTime.guess(a, files[a]!, now: now).compareTo(RecordingTime.guess(b, files[b]!, now: now)));
      expect(names, ['rec_old.amr', 'Voice 20261123_220000.m4a', 'Voice 20261124_090000.m4a']);
    });
  });

  group('the dedupe cache', () {
    test('a hash is found again by path, size and modified time, and not when any of them changes', () async {
      final store = WatchStore(MemoryWatchKeyValue());
      await store.cacheSha('/a/rec.m4a', 100, 5000, 'aa');
      expect(store.cachedSha('/a/rec.m4a', 100, 5000), 'aa');
      expect(store.cachedSha('/a/rec.m4a', 101, 5000), isNull);
      expect(store.cachedSha('/a/rec.m4a', 100, 5001), isNull);
      expect(store.cachedSha('/b/rec.m4a', 100, 5000), isNull);
    });

    test('a changed file replaces its old line, and the cache survives a restart', () async {
      final kv = MemoryWatchKeyValue();
      final store = WatchStore(kv);
      await store.cacheSha('/a/rec.m4a', 100, 5000, 'aa');
      await store.cacheSha('/a/rec.m4a', 200, 6000, 'bb');
      expect(store.cachedSha('/a/rec.m4a', 100, 5000), isNull);

      final again = WatchStore(kv);
      expect(again.cachedSha('/a/rec.m4a', 200, 6000), 'bb');
    });

    test('what the server answered is remembered, and forgotten when the server changes', () async {
      final kv = MemoryWatchKeyValue();
      final store = WatchStore(kv);
      await store.rememberKnown('sha1', const KnownImport(recordingId: 'i1', where: 'trash', title: 'Call'));
      expect(WatchStore(kv).known('sha1')?.where, 'trash');
      await store.forgetServerAnswers();
      expect(WatchStore(kv).known('sha1'), isNull);
    });

    test('the cache is bounded, oldest lines first', () async {
      final store = WatchStore(MemoryWatchKeyValue());
      for (var i = 0; i < WatchStore.maxHashes + 5; i++) {
        await store.cacheSha('/f/$i', 1, i, 'h$i');
      }
      expect(store.cachedSha('/f/0', 1, 0), isNull);
      expect(store.cachedSha('/f/${WatchStore.maxHashes + 4}', 1, WatchStore.maxHashes + 4), isNotNull);
    });
  });
}
