import 'package:omi/backend/preferences.dart';
import 'package:omi/integrations/connectors/texzel_server/texzel_server_api.dart';
import 'package:omi/integrations/texzel/offline_list.dart';

/// The server could not be read. [message] is fit for the screen.
class ReviewException implements Exception {
  const ReviewException(this.message, {this.unauthorized = false, this.unreachable = false});
  final String message;
  final bool unauthorized;

  /// The server did not answer (no network) or answered with a 5xx. The saved list may stand in for it.
  final bool unreachable;
  @override
  String toString() => message;
}

String _s(Object? v) => v is String ? v : '';
int _i(Object? v) => v is num ? v.toInt() : 0;
List<Map<String, dynamic>> _maps(Object? v) =>
    v is List ? [for (final e in v) if (e is Map<String, dynamic>) e] : const [];

class ReviewRecording {
  const ReviewRecording({
    required this.id,
    required this.startedAt,
    required this.durationMs,
    required this.state,
    required this.title,
    required this.summary,
    required this.tags,
    required this.kind,
    required this.openTasks,
  });

  factory ReviewRecording.fromJson(Map<String, dynamic> j) => ReviewRecording(
        id: _s(j['id']),
        startedAt: DateTime.tryParse(_s(j['started_at']))?.toLocal() ?? DateTime.fromMillisecondsSinceEpoch(0),
        durationMs: _i(j['duration_ms']),
        state: _s(j['state']),
        title: _s(j['title']),
        summary: _s(j['summary']),
        tags: [for (final t in (j['tags'] is List ? j['tags'] as List : const [])) '$t'],
        kind: _s(j['kind']),
        openTasks: _i(j['open_tasks']),
      );

  final String id;
  final DateTime startedAt;
  final int durationMs;

  /// `open`, `closed`, `done`, `failed`... as the server names it.
  final String state;
  final String title;
  final String summary;
  final List<String> tags;
  final String kind;
  final int openTasks;

  bool get processing => state != 'done' && state != 'failed';
  bool get failed => state == 'failed';

  /// A memo is named by its time (decision 12), never by a title the server has not made yet.
  /// The title for a row that already shows the time at its left, so the time is not said twice.
  String get rowTitle => title.isNotEmpty ? title : (kind == 'memo' ? 'Memo' : 'Recording');

  String get shownTitle => titleWith(_hm);

  /// The same, with the time written by [clock] (the app uses its one time format).
  String titleWith(String Function(DateTime) clock) => title.isNotEmpty ? title : '${kind == 'memo' ? 'Memo' : 'Recording'} at ${clock(startedAt)}';
}

String _hm(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

class ReviewTask {
  const ReviewTask(this.id, this.text, this.owner, this.due, this.done, {this.recordingId = '', this.recordingTitle = '', this.needsReview = false});
  final int id;
  final String text;
  final String owner;
  final String due;
  final bool done;

  /// The recording the task came from. Empty when the server did not say.
  final String recordingId;
  final String recordingTitle;

  /// The server suggested it and the owner has not confirmed it.
  final bool needsReview;
}

/// One chat in the list.
class ChatSummary {
  const ChatSummary(this.id, this.title, this.pinned, this.updatedAt);
  final String id;
  final String title;
  final bool pinned;
  final DateTime updatedAt;
}

/// One message of a chat. [fromOwner] is true for the owner's question.
class ChatLine {
  const ChatLine(this.fromOwner, this.text);
  final bool fromOwner;
  final String text;
}

/// The server's answer to a question in a chat, and the chat it went to.
class ChatReply {
  const ChatReply(this.answer, this.conversationId);
  final String answer;
  final String conversationId;
}

class ReviewDay {
  const ReviewDay(this.date, this.durationMs, this.recordings, this.tasks);
  final String date;
  final int durationMs;
  final List<ReviewRecording> recordings;
  final List<ReviewTask> tasks;
}

class ReviewLine {
  const ReviewLine(this.id, this.tMs, this.speaker, this.language, this.text);
  final int id;
  final int tMs;
  final String speaker;
  final String language;
  final String text;
}

class ReviewPoint {
  const ReviewPoint(this.tMs, this.text);
  final int tMs;
  final String text;
}

class ReviewDetail {
  const ReviewDetail(this.recording, this.points, this.tasks, this.lines, this.markers);
  final ReviewRecording recording;
  final List<ReviewPoint> points;
  final List<ReviewTask> tasks;
  final List<ReviewLine> lines;

  /// Marker times in ms.
  final List<int> markers;
}

class ReviewTranslation {
  const ReviewTranslation(this.lang, this.name, this.state, this.title, this.summary, this.lines, this.error);
  final String lang;
  final String name;
  final String state;
  final String title;
  final String summary;

  /// Transcript line id (as text) to its translation.
  final Map<String, String> lines;
  final String error;
}

class SearchHit {
  const SearchHit(this.recordingId, this.title, this.startedAt, this.tMs, this.speaker, this.line);
  final String recordingId;
  final String title;
  final DateTime startedAt;
  final int tMs;
  final String speaker;
  final String line;
}

class MarkResult {
  const MarkResult(this.markers, this.opId);

  /// Marker times in ms, after the mark.
  final List<int> markers;
  final int? opId;
}

class AskSource {
  const AskSource(this.n, this.recordingId, this.tMs, this.head);
  final int n;
  final String recordingId;
  final int? tMs;
  final String head;
}

class AskAnswer {
  const AskAnswer(this.answer, this.sources);
  final String answer;
  final List<AskSource> sources;
}

/// Reads the server's JSON API for the phone review screens. Every call turns a
/// refusal or a dead network into a [ReviewException] the screen can show.
class ReviewClient {
  ReviewClient(this.api, {OfflineList? offline}) : offline = offline ?? OfflineList.shared();
  final TexzelServerApi api;

  /// The last recordings list the server sent. [day] saves to it, and a refused token clears it.
  final OfflineList offline;

  /// The saved list for this server, or null when there is none.
  Future<OfflineSnapshot?> saved() async {
    try {
      return await offline.read(api.baseUrl);
    } catch (_) {
      return null;
    }
  }

  Future<ApiResponse> _guard(Future<ApiResponse> Function() call) async {
    try {
      final res = await call();
      if (res.status == 401) {
        _forget();
        throw const ReviewException('The server did not accept your token. Set up the server connector again.', unauthorized: true);
      }
      if (res.status == 403) throw const ReviewException('The server did not allow that.');
      if (res.status == 404) throw const ReviewException('The server does not have that.');
      if (res.isServerFailure) throw ReviewException(res.error.isEmpty ? 'The server had a problem (${res.status}).' : res.error, unreachable: true);
      if (!res.ok && res.status != 303) throw ReviewException(res.error.isEmpty ? 'The server refused (${res.status}).' : res.error);
      return res;
    } on NetworkFailure {
      throw const ReviewException('Cannot reach the server.', unreachable: true);
    }
  }

  /// A refused token deletes the saved list. Never throws.
  void _forget() {
    try {
      offline.clear().ignore();
    } catch (_) {}
  }

  Future<ReviewDay> day(DateTime day) async {
    final date = '${day.year.toString().padLeft(4, '0')}-${day.month.toString().padLeft(2, '0')}-${day.day.toString().padLeft(2, '0')}';
    final epoch = offline.epoch;
    final j = (await _guard(() => api.getJson('/api/v1/days/$date'))).json;
    final format = _s(j['time_format']);  // an older server does not send it
    if (const {'24h', '12h'}.contains(format)) SharedPreferencesUtil().serverTimeFormat = format;
    final recordings = [for (final r in _maps(j['recordings'])) ReviewRecording.fromJson(r)];
    offline.saveDay(api.baseUrl, date, recordings, epoch: epoch).ignore();
    return ReviewDay(date, _i(j['duration_ms']), recordings, _tasks(j['tasks']));
  }

  List<ReviewTask> _tasks(Object? v) => [
        for (final t in _maps(v)) ReviewTask(_i(t['id']), _s(t['text']), _s(t['owner']), _s(t['due']), t['done'] == true)
      ];

  Future<ReviewDetail> recording(String id) async {
    final j = (await _guard(() => api.getJson('/api/v1/recordings/${Uri.encodeComponent(id)}'))).json;
    return ReviewDetail(
      ReviewRecording.fromJson(j),
      [for (final p in _maps(j['points'])) ReviewPoint(_i(p['t_ms']), _s(p['text']))],
      _tasks(j['tasks']),
      [
        for (final l in _maps(j['lines']))
          ReviewLine(_i(l['id']), _i(l['t_ms']), _s(l['speaker_name']).isNotEmpty ? _s(l['speaker_name']) : _s(l['speaker']),
              _s(l['language']), _s(l['text']))
      ],
      [for (final m in _maps(j['markers'])) _i(m['t_ms'])],
    );
  }

  Future<List<ReviewTranslation>> translations(String id) async {
    final res = await _guard(() => api.getJson('/api/v1/recordings/${Uri.encodeComponent(id)}/translations'));
    return [
      for (final t in _maps(res.data))
        ReviewTranslation(_s(t['lang']), _s(t['name']), _s(t['state']), _s(t['title']), _s(t['summary']),
            {for (final e in ((t['lines'] is Map ? t['lines'] as Map : const {}).entries)) '${e.key}': '${e.value}'}, _s(t['error']))
    ];
  }

  /// Asks the server to translate (queues it; the Translation tab shows it when it is done).
  Future<void> translate(String id, String lang) =>
      _guard(() => api.postJson('/api/v1/recordings/${Uri.encodeComponent(id)}/translate', {'lang': lang}));

  Future<List<({String code, String name})>> languages() async {
    final j = (await _guard(() => api.getJson('/api/v1/languages'))).json;
    return [for (final l in _maps(j['detected'])) (code: _s(l['code']), name: _s(l['name']))];
  }

  Future<List<SearchHit>> search(String q) async {
    final res = await _guard(() => api.getJson('/api/v1/search?q=${Uri.encodeQueryComponent(q)}'));
    final list = res.data is List ? res.data as List : const [];
    return [
      for (final h in list)
        if (h is Map<String, dynamic>)
          SearchHit(_s(h['recording_id']), _s(h['title']), DateTime.tryParse(_s(h['started_at']))?.toLocal() ?? DateTime.fromMillisecondsSinceEpoch(0),
              _i(h['t_ms']), _s(h['speaker']), _s(h['line']))
    ];
  }

  /// Marks a moment. [MarkResult.opId] is what [undoMark] takes; it is null when the moment
  /// was already marked.
  Future<MarkResult> addMarker(String id, int tMs, {String label = 'marker'}) async {
    final j = (await _guard(() => api.postJson('/api/v1/recordings/${Uri.encodeComponent(id)}/markers', {'t_ms': tMs, 'label': label}))).json;
    return MarkResult([for (final m in _maps(j['markers'])) _i(m['t_ms'])], j['op_id'] is num ? (j['op_id'] as num).toInt() : null);
  }

  /// Undo is the server's own: the mark is a step in the recording's history.
  Future<void> undoMark(int opId) => _guard(() => api.postJson('/api/v1/ops/$opId/undo', const {}));

  String audioUrl(String id) => api.audioUrl(id);
  Map<String, String> get audioHeaders => api.authHeaders;

  /// The tasks in one state: `open`, `done` or `review`.
  Future<List<ReviewTask>> tasks({String state = 'open'}) async {
    final res = await _guard(() => api.getJson('/api/v1/tasks?state=${Uri.encodeQueryComponent(state)}'));
    final list = res.data is List ? res.data as List : const [];
    return [
      for (final t in list.whereType<Map>())
        ReviewTask(_i(t['id']), _s(t['text']), _s(t['owner']), _s(t['due']), t['done'] == true,
            recordingId: _s(t['recording_id']), recordingTitle: _s(t['recording_title']), needsReview: t['needs_review'] == true)
    ];
  }

  /// Ticks a task or puts it back to open (`PATCH /api/v1/tasks/<id>`, which needs the tasks:write scope the phone token has).
  Future<void> setTaskDone(int id, bool done) => _guard(() => api.patchJson('/api/v1/tasks/$id', {'done': done}));

  /// The owner's chats, newest first.
  Future<List<ChatSummary>> chats() async {
    final res = await _guard(() => api.getJson('/api/v1/conversations'));
    final list = res.data is List ? res.data as List : const [];
    return [
      for (final c in list.whereType<Map>())
        ChatSummary(_s(c['id']), _s(c['title']), c['pinned'] == true, DateTime.tryParse(_s(c['updated_at']))?.toLocal() ?? DateTime.fromMillisecondsSinceEpoch(0))
    ];
  }

  /// The messages of one chat, oldest first.
  Future<List<ChatLine>> chatLines(String id) async {
    final j = (await _guard(() => api.getJson('/api/v1/conversations/${Uri.encodeComponent(id)}'))).json;
    return [for (final m in _maps(j['messages'])) ChatLine(_s(m['role']) == 'user', _s(m['text']))];
  }

  /// Asks all recordings. Pass [conversationId] to add to a chat. The answer comes back whole, not streamed.
  Future<ChatReply> askAll(String question, {String? conversationId}) async {
    final j = (await _guard(() => api.postJson('/api/v1/ask', {
          'question': question,
          'scope': {'kind': 'all'},
          if (conversationId != null) 'conversation_id': conversationId,
        }))).json;
    return ChatReply(_s(j['answer']), _s(j['conversation_id']));
  }

  Future<AskAnswer> ask(String recordingId, String question) async {
    final j = (await _guard(() => api.postJson('/api/v1/ask', {
          'question': question,
          'scope': {'kind': 'recording', 'id': recordingId},
        }))).json;
    return AskAnswer(_s(j['answer']), [
      for (final s in _maps(j['sources']))
        AskSource(_i(s['n']), _s(s['recording_id']), s['t_ms'] is num ? (s['t_ms'] as num).toInt() : null, _s(s['head']))
    ]);
  }
}
