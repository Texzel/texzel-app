import 'dart:convert';

import 'package:omi/backend/legacy_names.dart';

/// Where the watch folder state is kept: a few small JSON strings. The app keeps them in its
/// preferences; tests keep them in memory.
abstract class WatchKeyValue {
  String read(String key);
  Future<void> write(String key, String value);
}

class MemoryWatchKeyValue implements WatchKeyValue {
  final Map<String, String> values = {};
  @override
  String read(String key) => values[key] ?? '';
  @override
  Future<void> write(String key, String value) async => values[key] = value;
}

/// A folder the owner named. [ref] is what the platform needs to open it again: a persisted
/// tree address on Android, a security scoped bookmark on iOS, a path in tests and on a desktop.
class WatchFolder {
  const WatchFolder({
    required this.id,
    required this.ref,
    required this.label,
    this.moveAfterImport = false,
    this.paused = false,
    this.lostAccess = false,
    this.lastScanMs = 0,
  });

  final String id;
  final String ref;

  /// The folder's name, not its path. It becomes the source label "Imported · <label>".
  final String label;
  final bool moveAfterImport;
  final bool paused;

  /// The platform no longer lets the app open the folder (the grant was removed, the card is
  /// out, the folder was deleted).
  final bool lostAccess;
  final int lastScanMs;

  WatchFolder copyWith({bool? moveAfterImport, bool? paused, bool? lostAccess, int? lastScanMs, String? ref}) => WatchFolder(
        id: id,
        ref: ref ?? this.ref,
        label: label,
        moveAfterImport: moveAfterImport ?? this.moveAfterImport,
        paused: paused ?? this.paused,
        lostAccess: lostAccess ?? this.lostAccess,
        lastScanMs: lastScanMs ?? this.lastScanMs,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'ref': ref,
        'label': label,
        'move': moveAfterImport,
        'paused': paused,
        'lost': lostAccess,
        'scan': lastScanMs,
      };

  static WatchFolder? fromJson(Object? raw) {
    if (raw is! Map || raw['id'] is! String || raw['ref'] is! String) return null;
    return WatchFolder(
      id: raw['id'] as String,
      ref: raw['ref'] as String,
      label: raw['label'] is String ? raw['label'] as String : 'Folder',
      moveAfterImport: raw['move'] == true,
      paused: raw['paused'] == true,
      lostAccess: raw['lost'] == true,
      lastScanMs: raw['scan'] is int ? raw['scan'] as int : 0,
    );
  }
}

/// What the import list shows for a file.
enum WatchStatus {
  /// Still being written: its size or modified time changed in the last 10 seconds.
  waiting,

  /// Held back by Wi-Fi only or charging only, or because the server cannot be reached.
  queued,

  /// The server made a recording from it.
  imported,

  /// The server already had this content (`already_imported`, with a link).
  already,

  /// Not imported on purpose: not an audio format, or empty.
  skipped,

  /// Could not be read or sent; tried again at the next scan, three times in all.
  failed,
}

class WatchItem {
  const WatchItem({
    required this.key,
    required this.folderId,
    required this.name,
    required this.status,
    required this.signature,
    required this.updatedMs,
    this.reason = '',
    this.recordingId = '',
    this.title = '',
    this.where = '',
    this.sha = '',
    this.failures = 0,
    this.recordedMs = 0,
  });

  /// `<folder id>|<entry id>`.
  final String key;
  final String folderId;
  final String name;
  final WatchStatus status;

  /// `size:modified ms`. A file that changes under the same name is looked at again.
  final String signature;
  final int updatedMs;
  final String reason;
  final String recordingId;
  final String title;

  /// `recording`, `trash` or `deleted`, as the server said for an already imported file.
  final String where;
  final String sha;
  final int failures;

  /// The best guess of the recording time, used for the order and the time column.
  final int recordedMs;

  /// Nothing more to do for this signature.
  bool get isDone =>
      status == WatchStatus.imported ||
      status == WatchStatus.already ||
      status == WatchStatus.skipped ||
      (status == WatchStatus.failed && failures >= maxFailures);

  static const maxFailures = 3;

  WatchItem copyWith({WatchStatus? status, String? reason, int? failures, int? updatedMs}) => WatchItem(
        key: key,
        folderId: folderId,
        name: name,
        status: status ?? this.status,
        signature: signature,
        updatedMs: updatedMs ?? this.updatedMs,
        reason: reason ?? this.reason,
        recordingId: recordingId,
        title: title,
        where: where,
        sha: sha,
        failures: failures ?? this.failures,
        recordedMs: recordedMs,
      );

  Map<String, Object?> toJson() => {
        'key': key,
        'folder': folderId,
        'name': name,
        'status': status.name,
        'sig': signature,
        'at': updatedMs,
        'reason': reason,
        'rec': recordingId,
        'title': title,
        'where': where,
        'sha': sha,
        'fail': failures,
        'time': recordedMs,
      };

  static WatchItem? fromJson(Object? raw) {
    if (raw is! Map || raw['key'] is! String) return null;
    String s(String k) => raw[k] is String ? raw[k] as String : '';
    int i(String k) => raw[k] is int ? raw[k] as int : 0;
    return WatchItem(
      key: raw['key'] as String,
      folderId: s('folder'),
      name: s('name'),
      status: WatchStatus.values.firstWhere((v) => v.name == raw['status'], orElse: () => WatchStatus.failed),
      signature: s('sig'),
      updatedMs: i('at'),
      reason: LegacyNames.modernize(s('reason')), // an item stored before the rename can hold the previous product name
      recordingId: s('rec'),
      title: s('title'),
      where: s('where'),
      sha: s('sha'),
      failures: i('fail'),
      recordedMs: i('time'),
    );
  }
}

/// What the server said about content it already holds.
class KnownImport {
  const KnownImport({required this.recordingId, required this.where, required this.title});
  final String recordingId;
  final String where;
  final String title;

  Map<String, Object?> toJson() => {'rec': recordingId, 'where': where, 'title': title};
}

/// The folders, the import list, and the two caches of the contract (section 1): `(path, size,
/// modified time)` to sha256, so an unchanged file is not hashed again, and what the server
/// answered, so a file it already has is not asked about at every scan. Both caches are an
/// optimisation only: asking again is always correct.
class WatchStore {
  WatchStore(this._kv);

  final WatchKeyValue _kv;

  static const _folders = 'watchFolders';
  static const _items = 'watchItems';
  static const _hashes = 'watchHashCache';
  static const _known = 'watchKnownImports';

  static const maxItems = 300;
  static const maxHashes = 2000;
  static const maxKnown = 2000;

  List<WatchFolder>? _folderCache;
  Map<String, WatchItem>? _itemCache;
  Map<String, String>? _hashCache;
  Map<String, KnownImport>? _knownCache;

  Object? _decode(String key) {
    final raw = _kv.read(key);
    if (raw.isEmpty) return null;
    try {
      return jsonDecode(raw);
    } catch (_) {
      return null;
    }
  }

  // --- folders ---

  List<WatchFolder> get folders => _folderCache ??= [
        for (final raw in (_decode(_folders) as List? ?? const []))
          if (WatchFolder.fromJson(raw) case final folder?) folder,
      ];

  Future<void> _saveFolders() => _kv.write(_folders, jsonEncode([for (final f in folders) f.toJson()]));

  WatchFolder? folder(String id) {
    for (final f in folders) {
      if (f.id == id) return f;
    }
    return null;
  }

  Future<void> putFolder(WatchFolder folder) async {
    final list = folders;
    final at = list.indexWhere((f) => f.id == folder.id);
    if (at < 0) {
      list.add(folder);
    } else {
      list[at] = folder;
    }
    await _saveFolders();
  }

  /// Removes the folder and its import list. What the server imported stays on the server.
  Future<void> removeFolder(String id) async {
    folders.removeWhere((f) => f.id == id);
    items.removeWhere((key, item) => item.folderId == id);
    await _saveFolders();
    await _saveItems();
  }

  // --- the import list ---

  Map<String, WatchItem> get items => _itemCache ??= {
        for (final raw in (_decode(_items) as List? ?? const []))
          if (WatchItem.fromJson(raw) case final item?) item.key: item,
      };

  WatchItem? item(String key) => items[key];

  /// Newest first.
  List<WatchItem> itemsOf(String? folderId) {
    final list = [for (final i in items.values) if (folderId == null || i.folderId == folderId) i];
    list.sort((a, b) => b.updatedMs.compareTo(a.updatedMs));
    return list;
  }

  Future<void> putItem(WatchItem item) async {
    items[item.key] = item;
    await _saveItems();
  }

  Future<void> putItems(Iterable<WatchItem> list) async {
    for (final item in list) {
      items[item.key] = item;
    }
    await _saveItems();
  }

  Future<void> clearItems() async {
    items.clear();
    await _saveItems();
  }

  Future<void> forgetItem(String key) async {
    items.remove(key);
    await _saveItems();
  }

  Future<void> _saveItems() async {
    final map = items;
    if (map.length > maxItems) {
      final keep = map.values.toList()..sort((a, b) => b.updatedMs.compareTo(a.updatedMs));
      map
        ..clear()
        ..addEntries(keep.take(maxItems).map((i) => MapEntry(i.key, i)));
    }
    await _kv.write(_items, jsonEncode([for (final i in map.values) i.toJson()]));
  }

  // --- the hash cache ---

  Map<String, String> get _hashMap => _hashCache ??= {
        for (final e in ((_decode(_hashes) as Map?) ?? const {}).entries)
          if (e.key is String && e.value is String) e.key as String: e.value as String,
      };

  static String hashKey(String entryId, int size, int modifiedMs) => '$entryId|$size|$modifiedMs';

  String? cachedSha(String entryId, int size, int modifiedMs) => _hashMap[hashKey(entryId, size, modifiedMs)];

  Future<void> cacheSha(String entryId, int size, int modifiedMs, String sha) async {
    final map = _hashMap;
    // A file that changed leaves an old line behind; keep the newest lines only.
    map.removeWhere((k, _) => k.startsWith('$entryId|'));
    map[hashKey(entryId, size, modifiedMs)] = sha;
    while (map.length > maxHashes) {
      map.remove(map.keys.first);
    }
    await _kv.write(_hashes, jsonEncode(map));
  }

  Future<void> forgetSha(String entryId) async {
    final map = _hashMap;
    map.removeWhere((k, _) => k.startsWith('$entryId|'));
    await _kv.write(_hashes, jsonEncode(map));
  }

  // --- what the server already has ---

  Map<String, KnownImport> get _knownMap => _knownCache ??= {
        for (final e in ((_decode(_known) as Map?) ?? const {}).entries)
          if (e.key is String && e.value is Map)
            e.key as String: KnownImport(
              recordingId: '${(e.value as Map)['rec'] ?? ''}',
              where: '${(e.value as Map)['where'] ?? 'recording'}',
              title: '${(e.value as Map)['title'] ?? ''}',
            ),
      };

  KnownImport? known(String sha) => _knownMap[sha];

  Future<void> rememberKnown(String sha, KnownImport known) async {
    final map = _knownMap;
    map.remove(sha);
    map[sha] = known;
    while (map.length > maxKnown) {
      map.remove(map.keys.first);
    }
    await _kv.write(_known, jsonEncode({for (final e in map.entries) e.key: e.value.toJson()}));
  }

  /// A server that was reset or changed has none of what it said before.
  Future<void> forgetServerAnswers() async {
    _knownMap.clear();
    await _kv.write(_known, '');
  }
}
