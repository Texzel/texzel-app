import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:omi/integrations/texzel/queue_vault.dart';
import 'package:omi/integrations/texzel/review_client.dart';
import 'package:path_provider/path_provider.dart';

/// The recordings list as it was when the server last answered.
class OfflineSnapshot {
  const OfflineSnapshot(this.rows, this.savedAt);

  /// Newest first. Only the six saved fields are filled in; the summary, tags and tasks are empty.
  final List<ReviewRecording> rows;
  final DateTime savedAt;
}

/// The last recordings the server sent, kept on the phone so the list shows when the server cannot be reached.
/// Each recording keeps its id, start time, length, state, title and kind. Nothing else from the server is kept
/// (no summary, tags, tasks, transcript or audio). At most [limit] recordings, the newest.
///
/// The file is sealed with [QueueVault] in the private folder of the app. It belongs to one server address.
/// It is deleted when the server is disconnected, when the address changes, when the server refuses the token,
/// and when it does not open or parse. The file is small, so it is read and written without waiting for the disk.
class OfflineList {
  OfflineList({required this.folder, required QueueVault vault, DateTime Function()? now})
      : _vault = vault,
        _now = now ?? DateTime.now;

  /// Where the file lives. Called each time, so a folder that is not there yet does not fail the app start.
  final Future<Directory> Function() folder;
  final QueueVault _vault;
  final DateTime Function() _now;

  static const limit = 50;
  static const _name = 'offline_list.bin';
  static const context = 'texzel-offline-list-v1';

  static OfflineList? _shared;

  /// The list of the app. Tests put their own in with [use].
  static OfflineList shared() => _shared ??= OfflineList(folder: getApplicationDocumentsDirectory, vault: QueueVault(SecureQueueKeys()));

  @visibleForTesting
  static void use(OfflineList? list) => _shared = list;

  int _epoch = 0;
  Future<void>? _tail;

  /// Counts up on each [clear]. A read that started before a clear passes the number it saw, and its save is dropped.
  int get epoch => _epoch;

  Future<T> _queued<T>(Future<T> Function() job) {
    final done = (_tail ?? Future<void>.value()).then((_) => job());
    _tail = done.then<void>((_) {}, onError: (_) {});
    return done;
  }

  Future<File> _file() async => File('${(await folder()).path}/$_name');

  /// The saved list for [server], or null when there is none. A file that is not sealed, does not open, does not
  /// parse or belongs to another address is deleted.
  Future<OfflineSnapshot?> read(String server) => _queued(() async {
        final file = await _file();
        if (!file.existsSync()) return null;
        final data = await _load(file, server);
        if (data == null) {
          await _delete(file);
          return null;
        }
        return data.snapshot();
      });

  /// Replaces the rows of [day] (`yyyy-mm-dd`) with [rows] and keeps the newest [limit] recordings. Does nothing
  /// when [epoch] is no longer the current one (the list was cleared while the server was being read).
  Future<void> saveDay(String server, String day, List<ReviewRecording> rows, {required int epoch}) => _queued(() async {
        if (epoch != _epoch) return;
        try {
          final file = await _file();
          final data = (file.existsSync() ? await _load(file, server) : null) ?? _Data(server, {}, _now());
          data.days[day] = [for (final r in rows) _Row.of(r)];
          data.savedAt = _now();
          data.trim();
          file.parent.createSync(recursive: true);
          final blob = await _vault.seal(Uint8List.fromList(utf8.encode(jsonEncode(data.toJson()))), context);
          final tmp = File('${file.path}.tmp');
          tmp.writeAsBytesSync(blob, flush: true);
          tmp.renameSync(file.path);
        } catch (_) {
          // The list is a help for when the server is away. A save that fails costs nothing else.
        }
      });

  /// Deletes the file. Saves that started before this call write nothing.
  Future<void> clear() {
    _epoch++;
    return _queued(() async {
      try {
        final file = await _file();
        await _delete(file);
      } catch (_) {}
    });
  }

  /// [clear] for the shared list, for code that has no list of its own. It does not wait for the disk. Never throws.
  static void forget() {
    try {
      shared().clear().ignore();
    } catch (_) {}
  }

  /// Completes when every save and delete asked for so far is done.
  @visibleForTesting
  Future<void> idle() => _tail ?? Future<void>.value();

  Future<_Data?> _load(File file, String server) async {
    try {
      final blob = file.readAsBytesSync();
      if (!QueueVault.isSealed(blob)) return null;
      final json = jsonDecode(utf8.decode(await _vault.open(blob, context)));
      final data = _Data.fromJson(json);
      return data != null && data.server == server ? data : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _delete(File file) async {
    try {
      if (file.existsSync()) file.deleteSync();
      final tmp = File('${file.path}.tmp');
      if (tmp.existsSync()) tmp.deleteSync();
    } catch (_) {}
  }
}

class _Row {
  _Row(this.id, this.startedAt, this.durationMs, this.state, this.title, this.kind);
  factory _Row.of(ReviewRecording r) => _Row(r.id, r.startedAt, r.durationMs, r.state, r.title, r.kind);

  final String id;
  final DateTime startedAt;
  final int durationMs;
  final String state;
  final String title;
  final String kind;

  Map<String, Object> toJson() => {'id': id, 'startedAt': startedAt.millisecondsSinceEpoch, 'durationMs': durationMs, 'state': state, 'title': title, 'kind': kind};

  static _Row? fromJson(Object? j) {
    if (j is! Map) return null;
    final id = j['id'], at = j['startedAt'], ms = j['durationMs'], state = j['state'], title = j['title'], kind = j['kind'];
    if (id is! String || at is! int || ms is! int || state is! String || title is! String || kind is! String) return null;
    return _Row(id, DateTime.fromMillisecondsSinceEpoch(at), ms, state, title, kind);
  }

  ReviewRecording toRecording() => ReviewRecording(id: id, startedAt: startedAt, durationMs: durationMs, state: state, title: title, summary: '', tags: const [], kind: kind, openTasks: 0);
}

class _Data {
  _Data(this.server, this.days, this.savedAt);

  final String server;

  /// The rows of each day the server was read for, by its `yyyy-mm-dd`.
  final Map<String, List<_Row>> days;
  DateTime savedAt;

  /// Keeps the newest [OfflineList.limit] recordings of all days. A recording the server lists twice counts once.
  void trim() {
    final seen = <String>{};
    final all = [for (final rows in days.values) ...rows]..sort((a, b) => b.startedAt.compareTo(a.startedAt));
    final keep = <String>{for (final r in all) if (seen.add(r.id) && seen.length <= OfflineList.limit) r.id};
    for (final day in days.keys.toList()) {
      final kept = <String>{};
      days[day] = [for (final r in days[day]!) if (keep.contains(r.id) && kept.add(r.id)) r];
      if (days[day]!.isEmpty) days.remove(day);
    }
  }

  OfflineSnapshot snapshot() {
    final byId = <String, _Row>{for (final rows in days.values) for (final r in rows) r.id: r};
    final rows = byId.values.toList()..sort((a, b) => b.startedAt.compareTo(a.startedAt));
    return OfflineSnapshot([for (final r in rows) r.toRecording()], savedAt);
  }

  Map<String, Object> toJson() => {
        'v': 1,
        'server': server,
        'savedAt': savedAt.millisecondsSinceEpoch,
        'days': {for (final e in days.entries) e.key: [for (final r in e.value) r.toJson()]},
      };

  static _Data? fromJson(Object? j) {
    if (j is! Map || j['v'] != 1 || j['server'] is! String || j['savedAt'] is! int || j['days'] is! Map) return null;
    final days = <String, List<_Row>>{};
    for (final e in (j['days'] as Map).entries) {
      if (e.key is! String || e.value is! List) return null;
      final rows = <_Row>[];
      for (final r in e.value as List) {
        final row = _Row.fromJson(r);
        if (row == null) return null;
        rows.add(row);
      }
      days[e.key as String] = rows;
    }
    return _Data(j['server'] as String, days, DateTime.fromMillisecondsSinceEpoch(j['savedAt'] as int));
  }
}
