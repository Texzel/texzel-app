import 'package:omi/integrations/connectors/texzel_server/texzel_server_api.dart';

/// The server could not be read. [message] is fit for the screen.
class ReviewException implements Exception {
  const ReviewException(this.message, {this.unauthorized = false});
  final String message;
  final bool unauthorized;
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
  String get shownTitle => title.isNotEmpty ? title : '${kind == 'memo' ? 'Memo' : 'Recording'} at ${_hm(startedAt)}';
}

String _hm(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

class ReviewTask {
  const ReviewTask(this.id, this.text, this.owner, this.due, this.done);
  final int id;
  final String text;
  final String owner;
  final String due;
  final bool done;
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
  ReviewClient(this.api);
  final TexzelServerApi api;

  Future<ApiResponse> _guard(Future<ApiResponse> Function() call) async {
    try {
      final res = await call();
      if (res.status == 401) throw const ReviewException('The server did not accept your token. Set up the server connector again.', unauthorized: true);
      if (res.status == 404) throw const ReviewException('The server does not have that.');
      if (res.isServerFailure) throw ReviewException(res.error.isEmpty ? 'The server had a problem (${res.status}).' : res.error);
      if (!res.ok && res.status != 303) throw ReviewException(res.error.isEmpty ? 'The server refused (${res.status}).' : res.error);
      return res;
    } on NetworkFailure {
      throw const ReviewException('Cannot reach the server.');
    }
  }

  Future<ReviewDay> day(DateTime day) async {
    final date = '${day.year.toString().padLeft(4, '0')}-${day.month.toString().padLeft(2, '0')}-${day.day.toString().padLeft(2, '0')}';
    final j = (await _guard(() => api.getJson('/api/v1/days/$date'))).json;
    return ReviewDay(date, _i(j['duration_ms']), [for (final r in _maps(j['recordings'])) ReviewRecording.fromJson(r)], _tasks(j['tasks']));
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
