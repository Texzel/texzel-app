import 'dart:io';
import 'dart:typed_data';

import 'package:omi/integrations/texzel/update/tuf/texzel_target.dart';
import 'package:omi/integrations/texzel/update/tuf/tuf_client.dart';
import 'package:omi/integrations/texzel/update/tuf/tuf_errors.dart';
import 'package:omi/integrations/texzel/update/tuf/tuf_metadata.dart';
import 'package:omi/integrations/texzel/update/tuf/update_root.dart';

/// The first public mirror of the signed update repository, served as raw files from GitHub.
/// `metadata/` and `targets/` sit at its root. The tray's default is the same address.
const String defaultUpdateRepoUrl = 'https://raw.githubusercontent.com/Texzel/texzel-updater/main';

/// What the signed list says about the app: the newest release that fits, and (when a newer one was held back) the reason in plain words.
class AppCheck {
  const AppCheck(this.release, this.held);
  final AppRelease? release;
  final String held;
}

/// The signed release list as the app's update path uses it: one trusted root that ships with the app,
/// the mirrors tried in the order given (the owner's server first, then the public mirror), and every mirror checked the same way, so the order is only
/// about speed. A mirror that is down, stale, or wrong is passed over. When none works, the most serious reason is reported.
///
/// The metadata seen so far is kept in [store], shared by all mirrors. That is what makes a rollback or a frozen list visible whichever mirror serves it.
class TufUpdateSource {
  TufUpdateSource({Uint8List? trustedRoot, required this.store, TufFetcher? fetcher, DateTime Function()? now, this.maxFileBytes = 500 * 1024 * 1024})
      : trustedRoot = trustedRoot ?? texzelRoot(),
        fetcher = fetcher ?? HttpTufFetcher(),
        _now = now;

  final Uint8List trustedRoot;
  final TufStore store;
  final TufFetcher fetcher;
  final int maxFileBytes;
  final DateTime Function()? _now;

  TufClient _client(String mirror) => TufClient(trustedRoot: trustedRoot, store: store, fetcher: fetcher, baseUrl: mirror, now: _now);

  /// Refreshes the signed list from the first mirror that answers and picks the newest release of [channel] that fits [compat] and is newer than [installed].
  Future<AppCheck> look(List<String> mirrors, {String channel = 'stable', Compat compat = const Compat(), required String installed}) => onMirrors(mirrors, (client) async {
        final state = await client.refresh();
        final best = bestAppRelease(state.targets.targets, channel, compat, installed);
        return AppCheck(best.release, best.held);
      });

  /// Every target of the signed list, after the same checks, for a client that asks about a file it already has (the firmware relay).
  Future<Map<String, TargetFileInfo>> listedTargets(List<String> mirrors) => onMirrors(mirrors, (client) async => (await client.refresh()).targets.targets);

  /// Downloads the file of [release] into [dest] from the first mirror that has it, with the signed length and hash checked as the bytes arrive.
  /// Returns the SHA-256 that the signed list gives for the file.
  Future<String> download(List<String> mirrors, AppRelease release, File dest) => onMirrors(mirrors, (client) async {
        final state = await client.refresh();
        final info = state.targets.targets[release.path];
        if (info == null || info.sha256 != release.info.sha256 || info.length != release.info.length) {
          throw const TufException(TufFailure.inconsistent, 'The release is no longer in the signed list.');
        }
        if (info.length > maxFileBytes) throw const TufException(TufFailure.inconsistent, 'The file is too large.');
        await client.downloadTarget(info, dest);
        return info.sha256;
      });

  /// Runs [attempt] with a client for each mirror in order. The first that works wins. Whatever a mirror does wrong is that mirror's fault: the next one may
  /// be fine. When none works, the most serious reason is thrown.
  Future<T> onMirrors<T>(List<String> mirrors, Future<T> Function(TufClient client) attempt) async {
    TufException? worst;
    for (final mirror in mirrors.map((m) => m.trim()).where((m) => m.isNotEmpty)) {
      try {
        return await attempt(_client(mirror));
      } on TufException catch (e) {
        if (worst == null || e.kind.rank > worst.kind.rank) worst = e;
      } catch (e) {
        final unknown = TufException(TufFailure.malformed, '$mirror: $e');
        if (worst == null || unknown.kind.rank > worst.kind.rank) worst = unknown;
      }
    }
    throw worst ?? const TufException(TufFailure.unreachable, 'Update checks are off. No mirror is set.');
  }
}
