import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/integrations/texzel/update/apk_tools.dart';
import 'package:omi/integrations/texzel/update/release_feed.dart';
import 'package:omi/integrations/texzel/update/tuf/texzel_target.dart';
import 'package:omi/integrations/texzel/update/tuf/tuf_client.dart';
import 'package:omi/integrations/texzel/update/tuf/tuf_errors.dart';
import 'package:omi/integrations/texzel/update/tuf/tuf_updates.dart';
import 'package:omi/utils/debug_log_manager.dart';
import 'package:path_provider/path_provider.dart';
import 'package:omi/brand/brand.dart';

/// What the update check keeps between runs. [PrefsUpdateSettings] is the real one.
abstract class UpdateSettings {
  /// The release feed address. Empty means no update check and no network call.
  String get feedUrl;
  set feedUrl(String v);

  /// When the feed was last asked, in milliseconds since 1970.
  int get lastCheckMs;
  set lastCheckMs(int v);

  /// The update that passed every check, as JSON, so the card is there after a restart with no new network call.
  String get readyJson;
  set readyJson(String v);

  /// The feed address that applies when the owner set none.
  String get defaultFeedUrl;

  /// The owner's own server as a mirror of the signed update list (`<server>/updates`), tried before the feed. Empty when no server is paired.
  String get serverMirror;

  /// The release channel to take updates from: `stable` or `beta`.
  String get channel;
}

class PrefsUpdateSettings implements UpdateSettings {
  PrefsUpdateSettings(this._prefs);
  final SharedPreferencesUtil _prefs;

  @override
  String get defaultFeedUrl => defaultUpdateRepoUrl;
  @override
  String get feedUrl => _prefs.texzelUpdateFeedUrl ?? defaultUpdateRepoUrl;
  @override
  set feedUrl(String v) => _prefs.texzelUpdateFeedUrl = v == defaultUpdateRepoUrl ? null : v;
  @override
  String get serverMirror {
    final server = _prefs.texzelServerUrl.trim().replaceAll(RegExp(r'/+$'), '');
    return server.isEmpty ? '' : '$server/updates';
  }

  @override
  String get channel => _prefs.texzelUpdateChannel == 'beta' ? 'beta' : 'stable';
  @override
  int get lastCheckMs => _prefs.texzelUpdateLastCheck;
  @override
  set lastCheckMs(int v) => _prefs.texzelUpdateLastCheck = v;
  @override
  String get readyJson => _prefs.texzelUpdateReady;
  @override
  set readyJson(String v) => _prefs.texzelUpdateReady = v;
}

enum UpdateStage { idle, checking, upToDate, downloading, ready, refused }

/// Why a downloaded file was not offered. The words are the ones the card shows.
enum UpdateRefusal {
  checksum('The file did not match its checksum. It may be damaged or changed. {brand} deleted it.'),
  signingKey('The file is signed with a different key than this app. {brand} deleted it and will not install it.'),
  otherApp('The file is for a different app. {brand} deleted it.'),
  notNewer('The file is not newer than this app. {brand} deleted it.'),
  notAnApp('The file is not a valid app file. {brand} deleted it.'),
  listNotSigned('The signed update list is not signed by the keys this app trusts. {brand} did not use it.'),
  listOutOfTime('The signed update list has run out of time, so it may be old. {brand} offers nothing until a fresh list is published.'),
  listWentBack('The signed update list went back to an older version. {brand} did not use it.'),
  listNotValid('The signed update list does not agree with itself, so {brand} did not use it.');

  const UpdateRefusal(this._template);
  final String _template;

  /// The words for the owner, with the product name filled in from the brand source.
  String get message => _template.replaceAll('{brand}', Brand.name);
}

enum InstallResult { opened, needsPermission, notReady }

/// A ready update: a file in the cache that passed every check.
class ReadyUpdate {
  const ReadyUpdate({required this.version, required this.notes, required this.pageUrl, required this.path, required this.sha256});
  final String version;
  final String notes;
  final String pageUrl;
  final String path;
  final String sha256;

  Map<String, Object?> toJson() => {'version': version, 'notes': notes, 'pageUrl': pageUrl, 'path': path, 'sha256': sha256};

  static ReadyUpdate? fromJson(String text) {
    try {
      final m = jsonDecode(text);
      if (m is! Map) return null;
      return ReadyUpdate(version: '${m['version']}', notes: '${m['notes']}', pageUrl: '${m['pageUrl']}', path: '${m['path']}', sha256: '${m['sha256']}');
    } catch (_) {
      return null;
    }
  }
}

/// The app update check. It asks the signed update list (TUF, see `tuf/`) for a newer version, downloads the APK into the cache, and
/// offers it only when the file matches the signed length and SHA-256 of the list and its signing certificate equals the installed app's. It never
/// installs by itself: [install] runs only when the owner taps. Every error shows nothing and never throws.
///
/// Without a [tuf] source the service reads a plain release list with a checksum asset instead. The app always starts with a source;
/// only tests and the emulator script use the plain list.
class UpdateService extends ChangeNotifier {
  UpdateService({
    required this.settings,
    required this.inspector,
    required this.installer,
    ReleaseFeed? feed,
    TufUpdateSource? tuf,
    Compat Function()? compat,
    Future<Directory> Function()? cacheDir,
    DateTime Function()? now,
    void Function(String event, Map<String, Object?> fields)? log,
  })  : _feed = feed ?? ReleaseFeed(),
        _tuf = tuf,
        _compat = compat ?? (() => const Compat()),
        _cacheDir = cacheDir ?? _defaultCacheDir,
        _now = now ?? DateTime.now,
        _log = log ?? ((e, f) => unawaited(DebugLogManager.logEvent(e, f).catchError((_) {})));

  static UpdateService? _instance;
  static UpdateService? get current => _instance;

  /// Starts the one service of the process on Android. Restores a ready update from the cache and checks the feed when a day has passed.
  static Future<UpdateService?> start([SharedPreferencesUtil? prefs]) async {
    if (!PlatformApkTools.supported) return null;
    final existing = _instance;
    if (existing != null) return existing;
    final tools = PlatformApkTools();
    final support = await getApplicationSupportDirectory();
    final tuf = TufUpdateSource(store: DirTufStore(Directory('${support.path}/update_tuf')));
    final service = UpdateService(settings: PrefsUpdateSettings(prefs ?? SharedPreferencesUtil()), inspector: tools, installer: tools, tuf: tuf);
    _instance = service;
    await service.restore();
    unawaited(service.check());
    return service;
  }

  static Future<Directory> _defaultCacheDir() async => Directory('${(await getTemporaryDirectory()).path}/updates');

  static const Duration interval = Duration(hours: 24);

  final UpdateSettings settings;
  final ApkInspector inspector;
  final ApkInstaller installer;
  final ReleaseFeed _feed;
  final TufUpdateSource? _tuf;
  final Compat Function() _compat;
  final Future<Directory> Function() _cacheDir;
  final DateTime Function() _now;
  final void Function(String event, Map<String, Object?> fields) _log;

  UpdateStage _stage = UpdateStage.idle;
  UpdateRefusal? _refusal;
  ReadyUpdate? _ready;
  String _offered = '';

  UpdateStage get stage => _stage;
  UpdateRefusal? get refusal => _refusal;
  ReadyUpdate? get ready => _ready;

  /// The version being downloaded or refused, for the card's words.
  String get offeredVersion => _offered;

  /// The version of the app that is running, once it has been read.
  String get installedVersion => _installed;
  String _installed = '';

  bool get enabled => settings.feedUrl.trim().isNotEmpty;

  void _set(UpdateStage s) {
    _stage = s;
    notifyListeners();
  }

  void _event(String name, [Map<String, Object?> fields = const {}]) {
    try {
      _log('app_update.$name', fields);
    } catch (_) {}
  }

  /// Shows again a file that passed every check in an earlier run. It checks the file again, with no network.
  Future<void> restore() async {
    final saved = ReadyUpdate.fromJson(settings.readyJson);
    if (saved == null) return;
    try {
      final file = File(saved.path);
      final mine = await inspector.installed();
      if (mine != null) _installed = mine.versionName;
      if (mine == null || !file.existsSync() || await _hashOf(file) != saved.sha256) {
        await _forget(saved.path);
        return;
      }
      final why = await _verifyFile(saved.path, mine);
      if (why != null) {
        await _forget(saved.path);
        return;
      }
      _ready = saved;
      _set(UpdateStage.ready);
    } catch (_) {
      await _forget(saved.path);
    }
  }

  Future<void> _forget(String path) async {
    settings.readyJson = '';
    try {
      final f = File(path);
      if (f.existsSync()) await f.delete();
    } catch (_) {}
  }

  /// Asks the feed once a day, or at once with [force] (the Check now button). With an empty feed address it makes no network call.
  Future<void> check({bool force = false}) async {
    if (_stage == UpdateStage.checking || _stage == UpdateStage.downloading) return;
    final url = settings.feedUrl.trim();
    if (url.isEmpty) return;
    final nowMs = _now().millisecondsSinceEpoch;
    if (!force && (_stage == UpdateStage.ready || nowMs - settings.lastCheckMs < interval.inMilliseconds)) return;
    final before = _stage;
    settings.lastCheckMs = nowMs;
    _refusal = null;
    _set(UpdateStage.checking);
    try {
      await _run(url, before);
    } catch (e) {
      _event('error', {'error': '$e'});
      _set(before == UpdateStage.ready ? UpdateStage.ready : UpdateStage.idle);
    }
  }

  /// The check against the signed update list: the owner's server first, then the feed address (the public mirror, or the owner's choice). Every mirror is checked the
  /// same way, so the order is only about speed. A mirror that is down, stale or wrong is passed over; when none works the most serious reason decides
  /// what the owner sees (a refusal of the list is shown, an unreachable mirror is not).
  Future<void> _runSigned(TufUpdateSource tuf, String feedUrl, UpdateStage before) async {
    final mine = await inspector.installed();
    if (mine != null) _installed = mine.versionName;
    final mirrors = [settings.serverMirror, feedUrl];
    final AppCheck check;
    try {
      check = await tuf.look(mirrors, channel: settings.channel, compat: _compat(), installed: mine?.versionName ?? '');
    } on TufException catch (e) {
      _event('list_failed', {'reason': e.kind.name, 'detail': e.message});
      if (e.kind.isRefusal && before != UpdateStage.ready) {
        _offered = '';
        _refusal = _listRefusal(e.kind);
        _set(UpdateStage.refused);
      } else {
        _set(before == UpdateStage.ready ? UpdateStage.ready : UpdateStage.idle);
      }
      return;
    }
    final release = check.release;
    if (mine == null || release == null) {
      _event(mine == null ? 'no_release' : 'up_to_date', {'installed': mine?.versionName ?? '', if (check.held.isNotEmpty) 'held': check.held});
      if (mine == null) {
        _set(before == UpdateStage.ready ? UpdateStage.ready : UpdateStage.idle);
      } else {
        await _forget(_ready?.path ?? '');
        _ready = null;
        _set(UpdateStage.upToDate);
      }
      return;
    }
    if (_ready?.version == release.version) {
      _set(UpdateStage.ready);
      return;
    }
    _offered = release.version;
    _event('found', {'installed': mine.versionName, 'newest': release.version});
    _set(UpdateStage.downloading);
    final dir = await _cacheDir();
    await dir.create(recursive: true);
    final file = File('${dir.path}/texzel-${release.version}.apk');
    final String actual;
    try {
      actual = await tuf.download(mirrors, release, file);
    } on TufException catch (e) {
      _event('download_failed', {'version': release.version, 'reason': e.kind.name});
      await _cleanup(dir, keep: '');
      if (e.kind == TufFailure.hash) {
        await _refuse(UpdateRefusal.checksum, release.version);
      } else {
        _set(UpdateStage.idle);
      }
      return;
    }
    await _finish(dir, file, mine, release.version, notes: '', pageUrl: release.notes, actual: actual, early: null);
  }

  UpdateRefusal _listRefusal(TufFailure kind) => switch (kind) {
        TufFailure.unsigned => UpdateRefusal.listNotSigned,
        TufFailure.expired => UpdateRefusal.listOutOfTime,
        TufFailure.rollback => UpdateRefusal.listWentBack,
        TufFailure.hash => UpdateRefusal.checksum,
        _ => UpdateRefusal.listNotValid,
      };

  Future<void> _refuse(UpdateRefusal why, String version) async {
    _event('refused', {'version': version, 'reason': why.name});
    _refusal = why;
    _ready = null;
    settings.readyJson = '';
    _set(UpdateStage.refused);
  }

  /// The last steps of a check that has a file in the cache: the Android checks of the file, then the card. [early] is a refusal found before them.
  Future<void> _finish(Directory dir, File file, ApkInfo mine, String version, {required String notes, required String pageUrl, required String actual, required UpdateRefusal? early}) async {
    final UpdateRefusal? why = early ?? await _verifyFile(file.path, mine);
    if (why != null) {
      await _cleanup(dir, keep: '');
      await _refuse(why, version);
      return;
    }
    await _cleanup(dir, keep: file.path);
    _ready = ReadyUpdate(version: version, notes: notes, pageUrl: pageUrl, path: file.path, sha256: actual);
    settings.readyJson = jsonEncode(_ready!.toJson());
    _event('ready', {'version': version});
    _set(UpdateStage.ready);
  }

  Future<void> _run(String url, UpdateStage before) async {
    final tuf = _tuf;
    if (tuf != null) return _runSigned(tuf, url, before);
    final mine = await inspector.installed();
    if (mine != null) _installed = mine.versionName;
    final release = await _feed.newest(url);
    if (mine == null || release == null) {
      _event('no_release');
      _set(before == UpdateStage.ready ? UpdateStage.ready : UpdateStage.idle);
      return;
    }
    final installedParts = parseVersion(mine.versionName) ?? const [0];
    if (compareVersions(release.parts, installedParts) <= 0) {
      _event('up_to_date', {'installed': mine.versionName, 'newest': release.version});
      await _forget(_ready?.path ?? '');
      _ready = null;
      _set(UpdateStage.upToDate);
      return;
    }
    if (_ready?.version == release.version) {
      _set(UpdateStage.ready);
      return;
    }
    _offered = release.version;
    _event('found', {'installed': mine.versionName, 'newest': release.version});
    final expected = parseChecksum(await _feed.text(release.checksumUrl) ?? '');
    if (expected == null) {
      _event('no_checksum', {'version': release.version});
      _set(UpdateStage.idle);
      return;
    }
    _set(UpdateStage.downloading);
    final dir = await _cacheDir();
    await dir.create(recursive: true);
    final file = File('${dir.path}/texzel-${release.version}.apk');
    final actual = await _download(release, file);
    if (actual == null) {
      _event('download_failed', {'version': release.version});
      await _cleanup(dir, keep: '');
      _set(UpdateStage.idle);
      return;
    }
    await _finish(dir, file, mine, release.version, notes: release.notes, pageUrl: release.pageUrl, actual: actual, early: actual != expected ? UpdateRefusal.checksum : null);
  }

  /// The signing key, the app name and the version of the file against the installed app. Null when all are right.
  Future<UpdateRefusal?> _verifyFile(String path, ApkInfo mine) async {
    final info = await inspector.archive(path);
    if (info == null) return UpdateRefusal.notAnApp;
    if (info.packageName != mine.packageName) return UpdateRefusal.otherApp;
    if (info.certs.isEmpty || info.certs.length != mine.certs.length || !info.certs.containsAll(mine.certs)) return UpdateRefusal.signingKey;
    final theirs = parseVersion(info.versionName);
    final ours = parseVersion(mine.versionName);
    if (theirs == null || ours == null || compareVersions(theirs, ours) <= 0 || info.versionCode < mine.versionCode) return UpdateRefusal.notNewer;
    return null;
  }

  Future<String?> _download(ReleaseInfo release, File target) async {
    final part = File('${target.path}.part');
    IOSink? out;
    try {
      final res = await _feed.open(release.apkUrl);
      if (res == null) return null;
      out = part.openWrite();
      final digest = _DigestSink();
      final hasher = sha256.startChunkedConversion(digest);
      await for (final chunk in res.stream.timeout(const Duration(seconds: 30))) {
        out.add(chunk);
        hasher.add(chunk);
      }
      hasher.close();
      await out.close();
      out = null;
      if (target.existsSync()) await target.delete();
      await part.rename(target.path);
      return digest.value.toString();
    } catch (_) {
      try {
        await out?.close();
        if (part.existsSync()) await part.delete();
      } catch (_) {}
      return null;
    }
  }

  Future<String> _hashOf(File f) async => (await sha256.bind(f.openRead()).first).toString();

  /// Removes every file in the update folder except [keep].
  Future<void> _cleanup(Directory dir, {required String keep}) async {
    try {
      await for (final e in dir.list()) {
        if (e is File && e.path != keep) await e.delete();
      }
    } catch (_) {}
  }

  /// The owner tapped Install. Opens Android's own installer. Nothing is installed until the owner taps there.
  Future<InstallResult> install() async {
    final r = _ready;
    if (_stage != UpdateStage.ready || r == null) return InstallResult.notReady;
    if (!await installer.canInstall()) {
      _event('needs_permission');
      return InstallResult.needsPermission;
    }
    _event('installer_opened', {'version': r.version});
    await installer.install(r.path);
    return InstallResult.opened;
  }

  /// The owner agreed to open the Android screen where Install unknown apps is turned on.
  Future<void> openInstallSettings() => installer.openInstallSettings();

  /// A new feed address. An empty one turns the check off, and removes a file that is waiting.
  Future<void> setFeedUrl(String url) async {
    settings.feedUrl = url.trim();
    settings.lastCheckMs = 0;
    if (url.trim().isEmpty) {
      await _forget(_ready?.path ?? '');
      _ready = null;
      _refusal = null;
      _set(UpdateStage.idle);
    }
  }
}

class _DigestSink implements Sink<Digest> {
  late Digest value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}
