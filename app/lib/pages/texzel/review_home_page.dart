import 'package:flutter/material.dart';
import 'package:omi/integrations/texzel/texzel_access.dart';
import 'package:omi/integrations/texzel/review_client.dart';
import 'package:omi/pages/texzel/texzel_connection_page.dart';
import 'package:omi/brand/texzel_mark.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';
import 'package:omi/pages/texzel/recording_review_page.dart';

/// The review screens: Today and Search, with More leading to the connection.
/// Everything is read from the owner's Texzel server; nothing here is stored on the phone.
class ReviewHomePage extends StatefulWidget {
  const ReviewHomePage({super.key, this.client, this.now});
  final ReviewClient? client;
  final DateTime Function()? now;

  @override
  State<ReviewHomePage> createState() => _ReviewHomePageState();
}

class _ReviewHomePageState extends State<ReviewHomePage> {
  late final ReviewClient _client = widget.client ?? ReviewClient(TexzelAccess.api());
  int _tab = 0;

  @override
  Widget build(BuildContext context) => Theme(
        data: MC.theme(context),
        child: Scaffold(
          body: IndexedStack(index: _tab, children: [
            TodayView(client: _client, now: widget.now),
            SearchView(client: _client),
            const TexzelConnectionView(embedded: true),
          ]),
          bottomNavigationBar: NavigationBar(
            height: 52,
            backgroundColor: MC.app,
            indicatorColor: Colors.transparent,
            selectedIndex: _tab,
            onDestinationSelected: (i) => setState(() => _tab = i),
            labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
            destinations: const [
              NavigationDestination(icon: Icon(Icons.today_outlined, color: MC.text3), selectedIcon: Icon(Icons.today, color: MC.accent), label: 'Today'),
              NavigationDestination(icon: Icon(Icons.search, color: MC.text3), selectedIcon: Icon(Icons.search, color: MC.accent), label: 'Search'),
              NavigationDestination(icon: Icon(Icons.more_horiz, color: MC.text3), selectedIcon: Icon(Icons.more_horiz, color: MC.accent), label: 'More'),
            ],
          ),
        ),
      );
}

class TodayView extends StatefulWidget {
  const TodayView({super.key, required this.client, this.now});
  final ReviewClient client;
  final DateTime Function()? now;

  @override
  State<TodayView> createState() => _TodayViewState();
}

class _TodayViewState extends State<TodayView> {
  late Future<ReviewDay> _day;
  DateTime get _today => (widget.now ?? DateTime.now)();

  @override
  void initState() {
    super.initState();
    _day = widget.client.day(_today);
  }

  Future<void> _reload() async {
    final next = widget.client.day(_today);
    setState(() => _day = next);
    try {
      await next;
    } catch (_) {}
  }

  static const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  @override
  Widget build(BuildContext context) {
    final t = _today;
    return Scaffold(
      appBar: AppBar(
        title: Row(children: [
          const TexzelMark(size: 24),
          const SizedBox(width: 8),
          const Text('Today'),
          const SizedBox(width: 8),
          Text('${_days[t.weekday - 1]} ${t.day} ${_months[t.month - 1]}', style: MC.meta),
        ]),
      ),
      body: FutureBuilder<ReviewDay>(
        future: _day,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator(strokeWidth: 2, color: MC.accent));
          if (snap.hasError) return ErrorLine('${snap.error}', onRetry: _reload);
          final day = snap.data!;
          final open = day.tasks.where((x) => !x.done).toList();
          return RefreshIndicator(
            onRefresh: _reload,
            child: ListView(children: [
              if (open.isNotEmpty) ...[
                SectionHeader('Tasks', count: open.length),
                for (final task in open)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Container(width: 16, height: 16, margin: const EdgeInsets.only(top: 2, right: 10), decoration: BoxDecoration(border: Border.all(color: MC.text3, width: 1.5), borderRadius: BorderRadius.circular(4))),
                      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(task.text, style: MC.body),
                        if (task.due.isNotEmpty) Text('Due ${task.due}', style: MC.meta),
                      ])),
                    ]),
                  ),
              ],
              SectionHeader('Recordings', count: day.recordings.length, trailing: day.durationMs > 0 ? Text(MC.length(day.durationMs), style: MC.meta) : null),
              if (day.recordings.isEmpty) const MarkEmpty('Nothing recorded yet today.'),
              for (final r in day.recordings.reversed)
                RecordingRow(
                  time: MC.clock(r.startedAt),
                  title: r.shownTitle,
                  facts: [
                    Text(MC.length(r.durationMs), style: MC.meta),
                    if (r.kind == 'memo') const MChip('Memo', kind: ChipKind.ok),
                    for (final tag in r.tags) MChip(tag),
                    if (r.failed) const MChip('Failed', kind: ChipKind.err) else if (r.processing) const MChip('Processing', kind: ChipKind.proc),
                  ],
                  onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => RecordingReviewPage(id: r.id, client: widget.client))),
                ),
            ]),
          );
        },
      ),
    );
  }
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

  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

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
              textInputAction: TextInputAction.search,
              style: MC.body,
              decoration: InputDecoration(
                isDense: true,
                hintText: 'Search what was said',
                hintStyle: const TextStyle(color: MC.text3),
                filled: true,
                fillColor: MC.inset,
                contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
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
                          ).withLine(h, _highlight(h.line), '${h.startedAt.day} ${_months[h.startedAt.month - 1]}, at ${MC.hms(h.tMs)}'),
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
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: MC.border))),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: 56, child: Padding(padding: const EdgeInsets.only(top: 2), child: Text(time, style: MC.metaNum))),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: MC.title),
              const SizedBox(height: 2),
              Text.rich(TextSpan(children: [if (hit.speaker.isNotEmpty) TextSpan(text: '${hit.speaker}: '), ...line]), style: MC.meta),
              Text(where, style: MC.meta),
            ])),
          ]),
        ),
      );
}
