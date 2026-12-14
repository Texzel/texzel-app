import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:omi/integrations/texzel/watch/watch_rules.dart';
import 'package:omi/integrations/texzel/watch/watch_store.dart';
import 'package:path/path.dart' as p;

/// One file in a watched folder. [id] is what the source needs to open it again (a document
/// address on Android, a path elsewhere).
class WatchEntry {
  const WatchEntry({required this.id, required this.name, required this.size, required this.modified});
  final String id;
  final String name;
  final int size;
  final DateTime modified;

  String get signature => '$size:${modified.millisecondsSinceEpoch}';
}

/// The platform no longer lets the app open the folder.
class WatchAccessLost implements Exception {
  const WatchAccessLost([this.message = 'The app no longer has access to this folder']);
  final String message;
  @override
  String toString() => message;
}

/// The part of a platform a watch folder needs: list a folder (not its subfolders), read a
/// file in ranges, and move a file into the folder's `imported/` subfolder. Native events are
/// a hint only; every source lists the whole folder when asked.
abstract class WatchSource {
  /// The files directly inside [folder]. Throws [WatchAccessLost].
  Future<List<WatchEntry>> list(WatchFolder folder);

  /// The file as it is now, or null when it is gone.
  Future<WatchEntry?> stat(WatchFolder folder, WatchEntry entry);

  Future<Uint8List> readRange(WatchFolder folder, WatchEntry entry, int offset, int length);

  /// Moves the original to `imported/` (a taken name gets `-1`, `-2`). Never deletes it.
  Future<void> moveToImported(WatchFolder folder, WatchEntry entry);

  /// Calls [onChange] when something in [folder] may have changed, until the returned function
  /// is called. Only while the app runs.
  Future<void Function()> watch(WatchFolder folder, void Function() onChange);
}

/// A folder as a path: tests, and any platform that gives the app plain paths.
class DirectoryWatchSource implements WatchSource {
  @override
  Future<List<WatchEntry>> list(WatchFolder folder) async {
    final dir = Directory(folder.ref);
    if (!dir.existsSync()) throw const WatchAccessLost('The folder is gone');
    final out = <WatchEntry>[];
    await for (final e in dir.list(followLinks: false)) {
      if (e is! File) continue;
      final stat = e.statSync();
      out.add(WatchEntry(id: e.path, name: p.basename(e.path), size: stat.size, modified: stat.modified));
    }
    return out;
  }

  @override
  Future<WatchEntry?> stat(WatchFolder folder, WatchEntry entry) async {
    final file = File(entry.id);
    if (!file.existsSync()) return null;
    final stat = file.statSync();
    return WatchEntry(id: entry.id, name: entry.name, size: stat.size, modified: stat.modified);
  }

  @override
  Future<Uint8List> readRange(WatchFolder folder, WatchEntry entry, int offset, int length) async {
    final file = await File(entry.id).open();
    try {
      await file.setPosition(offset);
      return await file.read(length);
    } finally {
      await file.close();
    }
  }

  @override
  Future<void> moveToImported(WatchFolder folder, WatchEntry entry) async {
    final dir = Directory(p.join(folder.ref, WatchRules.importedFolder))..createSync();
    final stem = p.basenameWithoutExtension(entry.name);
    final ext = p.extension(entry.name);
    var target = p.join(dir.path, entry.name);
    for (var n = 1; File(target).existsSync(); n++) {
      target = p.join(dir.path, '$stem-$n$ext');
    }
    try {
      await File(entry.id).rename(target);
    } on FileSystemException {
      // Another file system: copy, then remove the original only once the copy is whole.
      final copy = await File(entry.id).copy(target);
      if (await copy.length() != entry.size) {
        await copy.delete();
        rethrow;
      }
      await File(entry.id).delete();
    }
  }

  @override
  Future<void Function()> watch(WatchFolder folder, void Function() onChange) async {
    final dir = Directory(folder.ref);
    if (!dir.existsSync()) return () {};
    final sub = dir.watch().listen((_) => onChange(), onError: (_) {});
    return () => unawaited(sub.cancel());
  }
}

/// A folder the user picked with the system: a persisted tree address on Android (the Storage
/// Access Framework), a security scoped bookmark on iOS. The native half is
/// `WatchFoldersChannel.kt` on Android and `WatchFoldersChannel.swift` on iOS.
class PlatformWatchSource implements WatchSource {
  PlatformWatchSource({MethodChannel? channel}) : channel = channel ?? const MethodChannel(name);

  static const name = 'com.texzel.app/watchFolders';
  final MethodChannel channel;

  Future<T?> _call<T>(String method, [Map<String, Object?>? args]) async {
    try {
      return await channel.invokeMethod<T>(method, args);
    } on PlatformException catch (e) {
      if (e.code == 'NO_ACCESS') throw WatchAccessLost(e.message ?? 'No access to this folder');
      rethrow;
    }
  }

  @override
  Future<List<WatchEntry>> list(WatchFolder folder) async {
    final raw = await _call<List<Object?>>('list', {'ref': folder.ref}) ?? const [];
    return [
      for (final e in raw)
        if (e is Map)
          WatchEntry(
            id: '${e['id']}',
            name: '${e['name']}',
            size: (e['size'] as num?)?.toInt() ?? 0,
            modified: DateTime.fromMillisecondsSinceEpoch((e['modified'] as num?)?.toInt() ?? 0),
          ),
    ];
  }

  @override
  Future<WatchEntry?> stat(WatchFolder folder, WatchEntry entry) async {
    final e = await _call<Map<Object?, Object?>>('stat', {'ref': folder.ref, 'id': entry.id});
    if (e == null) return null;
    return WatchEntry(
      id: entry.id,
      name: entry.name,
      size: (e['size'] as num?)?.toInt() ?? 0,
      modified: DateTime.fromMillisecondsSinceEpoch((e['modified'] as num?)?.toInt() ?? 0),
    );
  }

  @override
  Future<Uint8List> readRange(WatchFolder folder, WatchEntry entry, int offset, int length) async =>
      await _call<Uint8List>('readRange', {'ref': folder.ref, 'id': entry.id, 'offset': offset, 'length': length}) ??
      Uint8List(0);

  @override
  Future<void> moveToImported(WatchFolder folder, WatchEntry entry) =>
      _call<void>('moveToImported', {'ref': folder.ref, 'id': entry.id, 'name': entry.name});

  @override
  Future<void Function()> watch(WatchFolder folder, void Function() onChange) async {
    // One observer per folder on the native side; it calls back on this channel while the app
    // runs. The handler is set by WatchService, which owns the channel's one call back.
    await _call<void>('observe', {'ref': folder.ref});
    _observers.putIfAbsent(folder.ref, () => []).add(onChange);
    return () {
      _observers[folder.ref]?.remove(onChange);
      if (_observers[folder.ref]?.isEmpty ?? false) {
        _observers.remove(folder.ref);
        unawaited(_call<void>('unobserve', {'ref': folder.ref}).catchError((_) {}));
      }
    };
  }

  final Map<String, List<void Function()>> _observers = {};

  /// The native observer saw a change in the folder [ref].
  void changed(String ref) {
    for (final callback in [...?_observers[ref]]) {
      callback();
    }
  }
}
