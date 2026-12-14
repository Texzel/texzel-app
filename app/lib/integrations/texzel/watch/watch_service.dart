import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/integrations/automation/automation_policy.dart';
import 'package:omi/integrations/connectors/texzel_server/server_pins.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_api.dart';
import 'package:omi/integrations/texzel/watch/watch_scanner.dart';
import 'package:omi/integrations/texzel/watch/watch_source.dart';
import 'package:omi/integrations/texzel/watch/watch_store.dart';
import 'package:omi/utils/logger.dart';

/// The folder the system picker returned: [ref] is what the platform needs to open it again.
class PickedFolder {
  const PickedFolder(this.ref, this.label);
  final String ref;
  final String label;
}

/// Picking and giving back a folder. Android uses the system folder picker that keeps its
/// grant across restarts; iOS keeps a security scoped bookmark.
abstract class WatchFolderPicker {
  Future<PickedFolder?> pick();
  Future<void> release(String ref);
}

class PlatformFolderPicker implements WatchFolderPicker {
  PlatformFolderPicker(this._prefs, {MethodChannel? pickerChannel, MethodChannel? watchChannel})
      : _picker = pickerChannel ?? const MethodChannel('com.texzel.app/folderExport'),
        _watch = watchChannel ?? const MethodChannel(PlatformWatchSource.name);

  final SharedPreferencesUtil _prefs;
  final MethodChannel _picker;
  final MethodChannel _watch;

  @override
  Future<PickedFolder?> pick() async {
    if (Platform.isIOS) {
      final r = await _watch.invokeMethod<Map<Object?, Object?>>('pickFolder');
      return r == null ? null : PickedFolder('${r['ref']}', '${r['label']}');
    }
    // The same picker Save to Folder uses: it asks for a read and write grant and keeps it.
    final r = await _picker.invokeMethod<Map<Object?, Object?>>('pickFolder');
    return r == null ? null : PickedFolder('${r['treeUri']}', '${r['label']}');
  }

  @override
  Future<void> release(String ref) async {
    try {
      if (Platform.isIOS) {
        await _watch.invokeMethod<void>('releaseFolder', {'ref': ref});
      } else if (ref != _prefs.folderExportTreeUri) {
        // Not while Save to Folder holds the same folder.
        await _picker.invokeMethod<void>('releaseFolder', {'treeUri': ref});
      }
    } catch (_) {}
  }
}

class PlatformWatchEnvironment implements WatchEnvironment {
  PlatformWatchEnvironment({MethodChannel? channel}) : _channel = channel ?? const MethodChannel(PlatformWatchSource.name);
  final MethodChannel _channel;

  @override
  Future<bool> onWifi() async => (await Connectivity().checkConnectivity()).contains(ConnectivityResult.wifi);

  @override
  Future<bool> charging() async {
    try {
      return await _channel.invokeMethod<bool>('isCharging') ?? false;
    } catch (_) {
      return false;
    }
  }
}

class _PrefsKeyValue implements WatchKeyValue {
  _PrefsKeyValue(this._prefs);
  final SharedPreferencesUtil _prefs;
  @override
  String read(String key) => _prefs.getString(key);
  @override
  Future<void> write(String key, String value) async => _prefs.saveString(key, value);
}

/// Watch folders on the phone: the owner names folders, and any audio file that lands
/// in one is sent to texzel-server and processed like a recording.
///
/// What starts a scan, and what does not:
///  * Android: the app opening, WorkManager (every 30 minutes, and while charging), a content
///    observer on each folder while the app runs, a network change, and Scan now.
///  * iOS: the app opening, background refresh when iOS grants it, and Scan now. iOS cannot
///    watch a folder in the background, and the screen says so.
class WatchService extends ChangeNotifier {
  WatchService({
    required SharedPreferencesUtil prefs,
    WatchStore? store,
    WatchSource? source,
    WatchEnvironment? environment,
    WatchFolderPicker? picker,
    TexzelServerApi Function()? apiFactory,
    DateTime Function()? now,
    MethodChannel? channel,
    Stream<Object?>? networkChanges,
    this.periodic = const Duration(minutes: 5),
    this.quiet = const Duration(seconds: 3),
  })  : _prefs = prefs,
        _networkChanges = networkChanges,
        _channel = channel ?? const MethodChannel(PlatformWatchSource.name),
        store = store ?? WatchStore(_PrefsKeyValue(prefs)),
        _picker = picker ?? PlatformFolderPicker(prefs) {
    final platform = source ?? PlatformWatchSource(channel: _channel);
    _source = platform;
    scanner = WatchScanner(
      store: this.store,
      source: platform,
      apiFactory: apiFactory ?? () => TexzelServerApi(baseUrl: prefs.texzelServerUrl, token: prefs.texzelServerToken, pins: ServerPins.parse(prefs.texzelServerPins)),
      environment: environment ?? PlatformWatchEnvironment(channel: _channel),
      conditions: () => conditions,
      now: now,
    );
  }

  static WatchService? _instance;
  static WatchService? get current => _instance;

  /// Starts once, and again is harmless. Scans at once: the app has just opened.
  static Future<WatchService> start([SharedPreferencesUtil? prefs]) async {
    final existing = _instance;
    if (existing != null) return existing;
    final service = WatchService(prefs: prefs ?? SharedPreferencesUtil());
    _instance = service;
    await service.begin();
    return service;
  }

  final SharedPreferencesUtil _prefs;
  final Stream<Object?>? _networkChanges;
  final MethodChannel _channel;
  final WatchFolderPicker _picker;
  final WatchStore store;
  late final WatchSource _source;
  late final WatchScanner scanner;
  final Duration periodic;
  final Duration quiet;

  Timer? _every;
  Timer? _soon;
  Timer? _debounce;
  StreamSubscription<Object?>? _network;
  final Map<String, void Function()> _unwatch = {};
  Future<ScanReport>? _scanning;
  bool _missed = false;
  bool _begun = false;
  bool _disposed = false;

  /// What the last scan found, and the owner-facing reason when it stopped.
  ScanReport? lastReport;
  bool scanning = false;

  WatchConditions get conditions {
    final s = AutomationSettings(_prefs, 'texzelServer');
    return WatchConditions(wifiOnly: s.wifiOnly, chargingOnly: s.chargingOnly);
  }

  /// The connection is set up and switched on: without it nothing is sent.
  bool get connected =>
      _prefs.texzelServerEnabled &&
      TexzelServerApi.normalizeBase(_prefs.texzelServerUrl).isNotEmpty &&
      _prefs.texzelServerToken.isNotEmpty;

  List<WatchFolder> get folders => List.unmodifiable(store.folders);

  /// For a screen that changed a setting this service only reads.
  void refresh() {
    if (!_disposed) notifyListeners();
  }

  Future<void> begin() async {
    if (_begun) return;
    _begun = true;
    _channel.setMethodCallHandler(_fromNative);
    _every = Timer.periodic(periodic, (_) => unawaited(scan()));
    try {
      _network = (_networkChanges ?? Connectivity().onConnectivityChanged).listen((_) => unawaited(scan()));
    } catch (_) {}
    await _watchAll();
    await syncNative();
    unawaited(scan());
  }

  Future<Object?> _fromNative(MethodCall call) async {
    switch (call.method) {
      case 'scanDue':
        // WorkManager or iOS background refresh: answer when the scan is done, so the
        // platform keeps the process alive for it.
        await scan();
        return true;
      case 'changed':
        final ref = call.arguments is Map ? (call.arguments as Map)['ref'] : null;
        final source = _source;
        if (source is PlatformWatchSource && ref is String) source.changed(ref);
        return null;
    }
    return null;
  }

  /// One scan of every folder that is not paused. Scans never overlap: a second call waits
  /// for the one in flight and gets its answer.
  Future<ScanReport> scan({bool manual = false}) {
    final running = _scanning;
    if (running != null) {
      // Something changed while a scan was listing: that scan may have missed it, so one more
      // follows it. (A file pushed during a scan was lost here before.)
      _missed = true;
      return running;
    }
    if (!connected || store.folders.isEmpty) return Future.value(ScanReport());
    scanning = true;
    notifyListeners();
    final run = scanner.scanAll(manual: manual).then((report) {
      lastReport = report;
      if (report.stopped != null) Logger.error('Watch folders: ${report.stopped}');
      _again(report);
      return report;
    }).catchError((Object e) {
      Logger.error('Watch folders: the scan failed: $e');
      return ScanReport();
    }).whenComplete(() {
      _scanning = null;
      scanning = false;
      if (!_disposed) notifyListeners();
      if (_missed && !_disposed) {
        _missed = false;
        unawaited(scan());
      }
    });
    _scanning = run;
    return run;
  }

  /// A file that is still inside its 10 seconds is looked at again as soon as they are over.
  void _again(ScanReport report) {
    _soon?.cancel();
    final wait = report.retryIn;
    if (wait != null && !_disposed) {
      _soon = Timer(wait + const Duration(seconds: 1), () => unawaited(scan()));
    }
  }

  Future<ScanReport> scanFolder(String id) async {
    if (!connected) return ScanReport();
    final running = _scanning;
    if (running != null) await running;
    scanning = true;
    notifyListeners();
    try {
      final report = await scanner.scanOne(id);
      lastReport = report;
      _again(report);
      return report;
    } finally {
      scanning = false;
      notifyListeners();
    }
  }

  // --- the owner's folder list ---

  /// Asks the system for a folder and starts watching it. Null when the owner cancelled, and
  /// the same folder twice is one folder.
  Future<WatchFolder?> addFolder() async {
    final picked = await _picker.pick();
    if (picked == null) return null;
    final existing = store.folders.where((f) => f.ref == picked.ref);
    if (existing.isNotEmpty) return existing.first;
    final folder = WatchFolder(id: 'w${DateTime.now().microsecondsSinceEpoch}', ref: picked.ref, label: picked.label);
    await store.putFolder(folder);
    await _watch(folder);
    notifyListeners();
    await syncNative();
    unawaited(scan(manual: true));
    return folder;
  }

  Future<void> setMoveAfterImport(String id, bool value) async {
    final f = store.folder(id);
    if (f == null) return;
    await store.putFolder(f.copyWith(moveAfterImport: value));
    notifyListeners();
  }

  Future<void> setPaused(String id, bool value) async {
    final f = store.folder(id);
    if (f == null) return;
    await store.putFolder(f.copyWith(paused: value));
    if (value) {
      _unwatch.remove(id)?.call();
    } else {
      await _watch(f);
      unawaited(scan());
    }
    notifyListeners();
    await syncNative();
  }

  Future<void> removeFolder(String id) async {
    final f = store.folder(id);
    if (f == null) return;
    _unwatch.remove(id)?.call();
    await store.removeFolder(id);
    await _picker.release(f.ref);
    notifyListeners();
    await syncNative();
  }

  /// The owner asked for a file that stopped after three tries to be looked at again.
  Future<void> retry(String key) async {
    await scanner.retry(key);
    notifyListeners();
    unawaited(scan(manual: true));
  }

  /// A different server has none of what the last one said: ask again about every file.
  Future<void> serverChanged() async {
    await store.forgetServerAnswers();
    await store.clearItems();
    scanner.reset();
    notifyListeners();
  }

  // --- changes while the app runs, and the platform's own schedule ---

  Future<void> _watchAll() async {
    for (final f in store.folders) {
      if (!f.paused) await _watch(f);
    }
  }

  Future<void> _watch(WatchFolder folder) async {
    if (_unwatch.containsKey(folder.id)) return;
    try {
      _unwatch[folder.id] = await _source.watch(folder, () {
        // A recorder writes in bursts; scan once it has been quiet for a moment.
        _debounce?.cancel();
        _debounce = Timer(quiet, () => unawaited(scan()));
      });
    } catch (e) {
      Logger.error('Watch folders: cannot watch ${folder.label}: $e');
    }
  }

  /// Tells the platform what to schedule: nothing when there is no folder to look at.
  Future<void> syncNative() async {
    final active = connected && store.folders.any((f) => !f.paused);
    final c = conditions;
    try {
      await _channel.invokeMethod<void>('schedule', {'enabled': active, 'wifiOnly': c.wifiOnly, 'chargingOnly': c.chargingOnly});
    } on MissingPluginException {
      // A platform with no native half (a test, a desktop): the in-app timer is all there is.
    } catch (e) {
      Logger.error('Watch folders: could not schedule the background scan: $e');
    }
  }

  /// The platform has no way to look at a folder in the background (iPhone).
  static bool get cannotWatchInBackground => !kIsWeb && Platform.isIOS;

  @override
  void dispose() {
    _disposed = true;
    _every?.cancel();
    _soon?.cancel();
    _debounce?.cancel();
    unawaited(_network?.cancel());
    for (final stop in _unwatch.values) {
      stop();
    }
    _unwatch.clear();
    super.dispose();
  }
}
