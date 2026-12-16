import 'package:flutter/material.dart';
import 'package:omi/integrations/texzel/offline_list.dart';
import 'package:omi/integrations/texzel/texzel_access.dart';
import 'package:omi/brand/texzel_mark.dart';
import 'package:omi/integrations/texzel/review_client.dart';
import 'package:omi/pages/shell/when.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';
import 'package:omi/pages/texzel/recording_review_page.dart';
import 'package:omi/pages/texzel/task_row.dart';

/// Opens Search. Without a server there is nothing to search, so the icon that calls this is not shown.
void openSearch(BuildContext context, {ReviewClient? client}) {
  Navigator.of(context).push(MaterialPageRoute<void>(
    builder: (_) => Theme(data: MC.theme(context), child: SearchView(client: client ?? ReviewClient(TexzelAccess.api()))),
  ));
}

/// What the server has for today: the open tasks and the recordings. Read from the owner's Texzel server each time. The phone keeps only
/// the short list of the last recordings (see [OfflineList]); the tasks are never kept. A token that was refused says "Connect again".
/// A server that does not answer says so, offers Try again, and shows the saved list under the line "Offline. Last updated 14:05".
class ServerDayView extends StatefulWidget {
  const ServerDayView({super.key, required this.client, this.now, this.limit = 5, this.phoneIds = const {}, this.onAllRecordings, this.onUnauthorized, this.onFailed, this.onLoaded});
  final ReviewClient client;
  final DateTime Function()? now;

  /// The server ids of the recordings that are on this phone. A saved row with one of these ids is left out, since the phone row shows it.
  final Set<String> phoneIds;

  /// How many recordings to list.
  final int limit;

  /// "All recordings" at the end of the list.
  final VoidCallback? onAllRecordings;

  /// Told once when the server refused the token.
  final VoidCallback? onUnauthorized;

  /// The server did not answer or had a problem. Home then shows the phone's own recordings too.
  final VoidCallback? onFailed;

  /// The day was read. Home then stops showing the phone's own recordings as a stand-in.
  final VoidCallback? onLoaded;

  @override
  State<ServerDayView> createState() => ServerDayViewState();
}

class ServerDayViewState extends State<ServerDayView> {
  late Future<ReviewDay> _day;
  Future<OfflineSnapshot?>? _saved;
  DateTime get _today => (widget.now ?? DateTime.now)();

  @override
  void initState() {
    super.initState();
    _day = widget.client.day(_today);
  }

  /// Reads the day again.
  Future<void> reload() async {
    final next = widget.client.day(_today);
    setState(() {
      _day = next;
      _saved = null;
    });
    try {
      await next;
    } catch (_) {}
  }

  /// One recording row. A saved row from an earlier day says the day, since the time alone would not.
  Widget _row(ReviewRecording r, {bool saved = false}) => RecordingRow(
        key: ValueKey('${saved ? 'saved' : 'live'}-${r.id}'),
        time: MC.clock(r.startedAt),
        title: r.rowTitle,
        facts: [
          Text(MC.length(r.durationMs), style: MC.meta),
          if (saved && dayWord(r.startedAt, _today) != 'Today') Text(dayWord(r.startedAt, _today), style: MC.meta),
          if (r.kind == 'memo') const MChip('Memo', kind: ChipKind.ok),
          for (final tag in r.tags) MChip(tag),
          if (r.failed) const MChip('Transcript failed', kind: ChipKind.err) else if (r.processing) const MChip('Processing', kind: ChipKind.proc),
        ],
        detail: r.failed ? 'The server could not make the transcript. Open it for the reason.' : null,
        onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => RecordingReviewPage(id: r.id, client: widget.client))),
      );

  @override
  Widget build(BuildContext context) => FutureBuilder<ReviewDay>(
        future: _day,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Padding(padding: EdgeInsets.all(24), child: Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: MC.accent))));
          }
          if (snap.hasError) {
            final e = snap.error;
            if (e is ReviewException && e.unauthorized) {
              WidgetsBinding.instance.addPostFrameCallback((_) => widget.onUnauthorized?.call());
              // Home says it once, as a line that needs the owner.
              return const SizedBox.shrink();
            }
            WidgetsBinding.instance.addPostFrameCallback((_) => widget.onFailed?.call());
            final retry = ErrorLine('$e', onRetry: reload);
            if (e is! ReviewException || !e.unreachable) return retry;
            return FutureBuilder<OfflineSnapshot?>(
              future: _saved ??= widget.client.saved(),
              builder: (context, saved) {
                final list = saved.data;
                if (list == null) return retry;
                final rows = list.rows.where((r) => !widget.phoneIds.contains(r.id)).take(widget.limit).toList();
                return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  retry,
                  OfflineLine(savedAt: list.savedAt, now: _today),
                  if (rows.isNotEmpty) SectionHeader('On the server', count: rows.length),
                  for (final r in rows) _row(r, saved: true),
                ]);
              },
            );
          }
          final day = snap.data!;
          WidgetsBinding.instance.addPostFrameCallback((_) => widget.onLoaded?.call());
          final open = day.tasks.where((x) => !x.done).toList();
          final shown = ([...day.recordings]..sort((a, b) => b.startedAt.compareTo(a.startedAt))).take(widget.limit).toList();
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (open.isNotEmpty) ...[
              SectionHeader('Tasks', count: open.length),
              for (final task in open) TaskRow(key: ValueKey('task-${task.id}'), task: task, client: widget.client, now: () => _today),
            ],
            SectionHeader('Latest', count: day.recordings.length),
            if (day.recordings.isEmpty) const MarkEmpty('Nothing recorded yet today.'),
            for (final r in shown) _row(r),
            if (widget.onAllRecordings != null && day.recordings.isNotEmpty)
              Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 8), child: Align(alignment: Alignment.centerLeft, child: MButton('All recordings', height: 48, onPressed: widget.onAllRecordings))),
          ]);
        },
      );
}

class SearchView extends StatefulWidget {
  const SearchView({super.key, required this.client});
  final ReviewClient client;

  @override
  State<SearchView> createState() => _SearchViewState();
}

class _SearchViewState extends State<SearchView> {
  final _controller = TextEditingController();
  Future<List<SearchHit>>? _hits;
  String _query = '';

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _run(String q) {
    final query = q.trim();
    setState(() {
      _query = query;
      _hits = query.isEmpty ? null : widget.client.search(query);
    });
  }


  List<TextSpan> _highlight(String line) {
    final lower = line.toLowerCase();
    final at = lower.indexOf(_query.toLowerCase());
    if (_query.isEmpty || at < 0) return [TextSpan(text: line)];
    return [
      TextSpan(text: line.substring(0, at)),
      TextSpan(text: line.substring(at, at + _query.length), style: const TextStyle(backgroundColor: Color(0x47F0745F))),
      TextSpan(text: line.substring(at + _query.length)),
    ];
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Search')),
        body: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: TextField(
              controller: _controller,
              onSubmitted: _run,
              autofocus: true,
              textInputAction: TextInputAction.search,
              style: MC.body,
              decoration: InputDecoration(
                isDense: true,
                hintText: 'Search what was said',
                hintStyle: const TextStyle(color: MC.text3),
                filled: true,
                fillColor: MC.inset,
                contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: const BorderSide(color: MC.borderStrong)),
                enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: const BorderSide(color: MC.borderStrong)),
                focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: const BorderSide(color: Color(0x33FFFFFF))),
              ),
            ),
          ),
          Expanded(
            child: _hits == null
                ? const Align(alignment: Alignment.topLeft, child: Padding(padding: EdgeInsets.all(16), child: Text('Type a word and press search.', style: MC.meta)))
                : FutureBuilder<List<SearchHit>>(
                    future: _hits,
                    builder: (context, snap) {
                      if (snap.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator(strokeWidth: 2, color: MC.accent));
                      if (snap.hasError) return ErrorLine('${snap.error}', onRetry: () => _run(_query));
                      final hits = snap.data!;
                      return ListView(children: [
                        SectionHeader('Results', count: hits.length),
                        if (hits.isEmpty) const MarkEmpty('Nothing matches.'),
                        for (final h in hits)
                          RecordingRow(
                            time: MC.clock(h.startedAt),
                            title: h.title.isEmpty ? 'Recording at ${MC.clock(h.startedAt)}' : h.title,
                            facts: const [],
                            detail: null,
                            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => RecordingReviewPage(id: h.recordingId, client: widget.client, startAtMs: h.tMs))),
                          ).withLine(h, _highlight(h.line), '${dayWord(h.startedAt, DateTime.now())}, at ${MC.hms(h.tMs)}'),
                      ]);
                    },
                  ),
          ),
        ]),
      );
}

extension on RecordingRow {
  /// A search row shows the matched line under the title, then where it is.
  Widget withLine(SearchHit hit, List<TextSpan> line, String where) => InkWell(
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 52),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: MC.border))),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: 72, child: Padding(padding: const EdgeInsets.only(top: 2), child: Text(time, softWrap: false, style: MC.metaNum))),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: MC.title),
                const SizedBox(height: 2),
                Text.rich(TextSpan(children: [if (hit.speaker.isNotEmpty) TextSpan(text: '${hit.speaker}: '), ...line]), style: MC.meta),
                Text(where, style: MC.meta),
              ]),
            ),
          ]),
        ),
      );
}
