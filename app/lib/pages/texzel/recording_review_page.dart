import 'package:flutter/material.dart';
import 'package:omi/integrations/texzel/review_audio.dart';
import 'package:omi/integrations/texzel/review_client.dart';
import 'package:omi/brand/brand_type.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';

/// One recording from the server (mocks 4 to 7): Summary, Transcript, Translation, Ask, and
/// the player under them. A tap on a transcript line plays from it; a long press marks that
/// moment (the mark gesture) and offers Undo.
class RecordingReviewPage extends StatefulWidget {
  const RecordingReviewPage({super.key, required this.id, required this.client, this.startAtMs, this.audioFactory});
  final String id;
  final ReviewClient client;

  /// The audio engine; tests pass a fake.
  final ReviewAudio Function()? audioFactory;

  /// Opens on the Transcript tab with the line at this time highlighted (from Search).
  final int? startAtMs;

  @override
  State<RecordingReviewPage> createState() => _RecordingReviewPageState();
}

class _RecordingReviewPageState extends State<RecordingReviewPage> {
  late Future<ReviewDetail> _detail = widget.client.recording(widget.id);
  List<int>? _markers;
  ReviewAudio? _audio;
  bool _loaded = false;
  String? _audioError;

  @override
  void dispose() {
    _audio?.dispose();
    super.dispose();
  }

  Future<bool> _ensureLoaded() async {
    if (_loaded) return true;
    try {
      _audio ??= (widget.audioFactory ?? JustReviewAudio.new)();
      await _audio!.load(widget.client.audioUrl(widget.id), widget.client.audioHeaders);
      _loaded = true;
      if (mounted) setState(() => _audioError = null);
      return true;
    } catch (_) {
      if (mounted) setState(() => _audioError = 'There is no audio to play yet.');
      return false;
    }
  }

  Future<void> _playFrom(int ms) async {
    if (!await _ensureLoaded()) return;
    await _audio!.seek(Duration(milliseconds: ms));
    await _audio!.play();
  }

  Future<void> _toggle(bool playing) async {
    if (!await _ensureLoaded()) return;
    playing ? await _audio!.pause() : await _audio!.play();
  }

  void _reload() => setState(() {
        _detail = widget.client.recording(widget.id);
        _markers = null;
      });

  @override
  Widget build(BuildContext context) => Theme(
        data: MC.theme(context),
        child: FutureBuilder<ReviewDetail>(
          future: _detail,
          builder: (context, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return Scaffold(appBar: AppBar(), body: const Center(child: CircularProgressIndicator(strokeWidth: 2, color: MC.accent)));
            }
            if (snap.hasError) return Scaffold(appBar: AppBar(), body: ErrorLine('${snap.error}', onRetry: _reload));
            final d = snap.data!;
            return DefaultTabController(
              length: 4,
              initialIndex: widget.startAtMs != null ? 1 : 0,
              child: Scaffold(
                appBar: AppBar(
                  title: Text(d.recording.shownTitle, maxLines: 1, overflow: TextOverflow.ellipsis),
                  bottom: const TabBar(
                    isScrollable: true,
                    tabAlignment: TabAlignment.start,
                    labelColor: MC.text,
                    unselectedLabelColor: MC.text2,
                    indicatorColor: MC.accent,
                    dividerColor: MC.border,
                    labelStyle: TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
                    tabs: [Tab(text: 'Summary', height: 40), Tab(text: 'Transcript', height: 40), Tab(text: 'Translation', height: 40), Tab(text: 'Ask', height: 40)],
                  ),
                ),
                bottomNavigationBar: Builder(builder: (context) {
                  final tabs = DefaultTabController.of(context);
                  return AnimatedBuilder(
                    animation: tabs.animation!,
                    builder: (context, _) => tabs.index == 3
                        ? const SizedBox.shrink()
                        : ReviewPlayer(
                            audio: _loaded ? _audio : null,
                            totalMs: d.recording.durationMs,
                            error: _audioError,
                            onToggle: _toggle,
                            onSeek: (ms) => _audio?.seek(Duration(milliseconds: ms)),
                          ),
                  );
                }),
                body: TabBarView(children: [
                  SummaryTab(detail: d),
                  TranscriptTab(
                    detail: d,
                    client: widget.client,
                    markers: _markers ?? d.markers,
                    onMarkers: (m) => setState(() => _markers = m),
                    onPlayFrom: _playFrom,
                    highlightMs: widget.startAtMs,
                  ),
                  TranslationTab(detail: d, client: widget.client),
                  AskTab(recordingId: d.recording.id, client: widget.client),
                ]),
              ),
            );
          },
        ),
      );
}

/// The player under the tabs (mock 4): play or pause, a thin progress bar you can drag, and
/// the time. Until the first play there is no engine, so it shows 00:00 and the length the
/// server reported.
class ReviewPlayer extends StatelessWidget {
  const ReviewPlayer({super.key, required this.audio, required this.totalMs, required this.error, required this.onToggle, required this.onSeek});
  final ReviewAudio? audio;
  final int totalMs;
  final String? error;
  final Future<void> Function(bool playing) onToggle;
  final void Function(int ms) onSeek;

  Widget _bar(BuildContext context, {required bool playing, required int positionMs, required int lengthMs}) {
    final length = lengthMs > 0 ? lengthMs : totalMs;
    return Container(
      key: const Key('review-player'),
      height: error == null ? 56 : 72,
      padding: const EdgeInsets.only(left: 16, right: 12),
      decoration: const BoxDecoration(color: MC.app, border: Border(top: BorderSide(color: MC.border))),
      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
        if (error != null) Padding(padding: const EdgeInsets.only(bottom: 2), child: Align(alignment: Alignment.centerLeft, child: Text(error!, style: const TextStyle(color: MC.err, fontSize: 12)))),
        Row(children: [
          GestureDetector(
            key: const Key('player-toggle'),
            onTap: () => onToggle(playing),
            child: Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(color: MC.accentDeep, borderRadius: BorderRadius.circular(6)),
              child: Icon(playing ? Icons.pause : Icons.play_arrow, color: Colors.white, size: 20),
            ),
          ),
          Expanded(
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 3,
                activeTrackColor: MC.accent,
                inactiveTrackColor: MC.pill,
                thumbColor: MC.accent,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
                overlayShape: SliderComponentShape.noOverlay,
              ),
              child: Slider(
                key: const Key('player-seek'),
                value: length <= 0 ? 0 : positionMs.clamp(0, length).toDouble(),
                max: length <= 0 ? 1 : length.toDouble(),
                onChanged: audio == null ? null : (v) => onSeek(v.round()),
              ),
            ),
          ),
          SizedBox(width: 86, child: Text('${MC.hms(positionMs)} / ${MC.hms(length)}', textAlign: TextAlign.right, style: MC.metaNum)),
        ]),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final a = audio;
    if (a == null) return _bar(context, playing: false, positionMs: 0, lengthMs: 0);
    return StreamBuilder<bool>(
      stream: a.playing,
      initialData: false,
      builder: (context, playing) => StreamBuilder<Duration?>(
        stream: a.duration,
        builder: (context, length) => StreamBuilder<Duration>(
          stream: a.position,
          initialData: Duration.zero,
          builder: (context, position) => _bar(context,
              playing: playing.data ?? false, positionMs: (position.data ?? Duration.zero).inMilliseconds, lengthMs: (length.data ?? Duration.zero).inMilliseconds),
        ),
      ),
    );
  }
}

class SummaryTab extends StatelessWidget {
  const SummaryTab({super.key, required this.detail});
  final ReviewDetail detail;

  @override
  Widget build(BuildContext context) {
    final r = detail.recording;
    final open = detail.tasks.where((t) => !t.done).toList();
    return ListView(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
        child: Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
          Text('${MC.clock(r.startedAt)}, ${MC.length(r.durationMs)}', style: MC.meta),
          for (final t in r.tags) MChip(t),
          if (r.failed) const MChip('Failed', kind: ChipKind.err) else if (r.processing) const MChip('Processing', kind: ChipKind.proc),
        ]),
      ),
      if (r.summary.isNotEmpty) Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 10), child: Text(r.summary, style: MC.body)),
      if (r.summary.isEmpty && r.processing) const Padding(padding: EdgeInsets.fromLTRB(16, 0, 16, 10), child: Text('The summary is not ready yet.', style: MC.meta)),
      if (detail.points.isNotEmpty) ...[
        SectionHeader('Key points', count: detail.points.length),
        for (final p in detail.points)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(width: 52, child: Text(MC.hms(p.tMs), style: MC.metaNum)),
              Expanded(child: Text(p.text, style: MC.body)),
            ]),
          ),
      ],
      if (open.isNotEmpty) ...[
        SectionHeader('Tasks', count: open.length),
        for (final t in open)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Container(width: 16, height: 16, margin: const EdgeInsets.only(top: 2, right: 10), decoration: BoxDecoration(border: Border.all(color: MC.text3, width: 1.5), borderRadius: BorderRadius.circular(4))),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(t.text, style: MC.body),
                if (t.owner.isNotEmpty || t.due.isNotEmpty) Text([if (t.owner.isNotEmpty) t.owner, if (t.due.isNotEmpty) 'due ${t.due}'].join(', '), style: MC.meta),
              ])),
            ]),
          ),
      ],
    ]);
  }
}

class TranscriptTab extends StatelessWidget {
  const TranscriptTab({super.key, required this.detail, required this.client, required this.markers, required this.onMarkers, required this.onPlayFrom, this.highlightMs});
  final ReviewDetail detail;
  final ReviewClient client;
  final List<int> markers;
  final ValueChanged<List<int>> onMarkers;
  final ValueChanged<int> onPlayFrom;
  final int? highlightMs;

  Future<void> _mark(BuildContext context, ReviewLine line) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final before = markers;
      final result = await client.addMarker(detail.recording.id, line.tMs);
      onMarkers(result.markers);
      final opId = result.opId;
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(SnackBar(
        content: Text('Marked at ${MC.hms(line.tMs)}'),
        action: opId == null
            ? null
            : SnackBarAction(
                label: 'Undo',
                onPressed: () async {
                  try {
                    await client.undoMark(opId);
                    onMarkers(before);
                  } on ReviewException catch (e) {
                    messenger.showSnackBar(SnackBar(content: Text(e.message)));
                  }
                },
              ),
      ));
    } on ReviewException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (detail.lines.isEmpty) {
      return const Align(alignment: Alignment.topLeft, child: Padding(padding: EdgeInsets.all(16), child: Text('There is no transcript yet.', style: MC.meta)));
    }
    return ListView(children: [
      for (final l in detail.lines) ...[
        InkWell(
          key: Key('line-${l.id}'),
          onTap: () => onPlayFrom(l.tMs),
          onLongPress: () => _mark(context, l),
          child: Container(
            color: highlightMs != null && l.tMs == highlightMs ? const Color(0x26F0745F) : null,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(width: 52, child: Padding(padding: const EdgeInsets.only(top: 1), child: Text(MC.hms(l.tMs), style: const TextStyle(color: MC.text3, fontSize: 12, fontFeatures: [FontFeature.tabularFigures()])))),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (l.speaker.isNotEmpty) Text(BrandScript.isolate(l.speaker), style: TextStyle(color: MC.speaker(l.speaker), fontSize: 12, fontWeight: FontWeight.w600)),
                SegmentText(l.text, language: l.language),
              ])),
            ]),
          ),
        ),
        if (markers.contains(l.tMs))
          Padding(padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2), child: Text('Marked at ${MC.hms(l.tMs)}', textAlign: TextAlign.center, style: const TextStyle(color: MC.accent, fontSize: 12, fontWeight: FontWeight.w500))),
      ],
      const Padding(padding: EdgeInsets.all(16), child: Text('Tap a line to play from it. Press and hold a line to mark it.', style: MC.meta)),
    ]);
  }
}

class TranslationTab extends StatefulWidget {
  const TranslationTab({super.key, required this.detail, required this.client});
  final ReviewDetail detail;
  final ReviewClient client;

  @override
  State<TranslationTab> createState() => _TranslationTabState();
}

class _TranslationTabState extends State<TranslationTab> {
  late Future<List<ReviewTranslation>> _list = widget.client.translations(widget.detail.recording.id);
  String? _shown;

  Future<void> _translateTo() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final langs = await widget.client.languages();
      if (!mounted) return;
      final pick = await showModalBottomSheet<String>(
        context: context,
        backgroundColor: MC.pop,
        shape: const RoundedRectangleBorder(),
        builder: (_) => ListView(shrinkWrap: true, children: [
          const SectionHeader('Translate to'),
          if (langs.isEmpty) const Padding(padding: EdgeInsets.all(16), child: Text('No languages yet. Add one in the web app.', style: MC.meta)),
          for (final l in langs) ListTile(dense: true, title: Text(l.name, style: MC.body), onTap: () => Navigator.of(context).pop(l.code)),
        ]),
      );
      if (pick == null) return;
      await widget.client.translate(widget.detail.recording.id, pick);
      if (!mounted) return;
      setState(() => _list = widget.client.translations(widget.detail.recording.id));
    } on ReviewException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<ReviewTranslation>>(
        future: _list,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator(strokeWidth: 2, color: MC.accent));
          if (snap.hasError) return ErrorLine('${snap.error}', onRetry: () => setState(() => _list = widget.client.translations(widget.detail.recording.id)));
          final all = snap.data!;
          final shown = all.where((t) => t.lang == _shown).firstOrNull ?? (all.isEmpty ? null : all.first);
          return ListView(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
              child: Row(children: [
                Expanded(child: Wrap(spacing: 8, runSpacing: 4, children: [
                  for (final t in all)
                    GestureDetector(onTap: () => setState(() => _shown = t.lang), child: MChip(t.name.isEmpty ? t.lang : t.name, kind: ChipKind.language, color: t.lang == shown?.lang ? MC.proc : MC.text2)),
                ])),
                MButton('Translate to', onPressed: _translateTo),
              ]),
            ),
            if (shown == null) const Padding(padding: EdgeInsets.all(16), child: Text('Not translated yet.', style: MC.meta)),
            if (shown != null && shown.state != 'done')
              Padding(padding: const EdgeInsets.all(16), child: shown.state == 'failed' ? ErrorLine(shown.error.isEmpty ? 'The translation failed.' : shown.error) : const MChip('Translating', kind: ChipKind.proc)),
            if (shown != null && shown.state == 'done') ...[
              if (shown.summary.isNotEmpty) ...[
                const SectionHeader('Summary'),
                Padding(padding: const EdgeInsets.all(16), child: Text(shown.summary, style: MC.body)),
              ],
              SectionHeader('Transcript', count: widget.detail.lines.where((l) => shown.lines.containsKey('${l.id}')).length),
              for (final l in widget.detail.lines)
                if (shown.lines.containsKey('${l.id}'))
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      SizedBox(width: 52, child: Text(MC.hms(l.tMs), style: const TextStyle(color: MC.text3, fontSize: 12, fontFeatures: [FontFeature.tabularFigures()]))),
                      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        SegmentText(l.text, language: l.language),
                        SegmentText(shown.lines['${l.id}']!, language: shown.lang, color: MC.text2),
                      ])),
                    ]),
                  ),
            ],
          ]);
        },
      );
}

class AskTab extends StatefulWidget {
  const AskTab({super.key, required this.recordingId, required this.client});
  final String recordingId;
  final ReviewClient client;

  @override
  State<AskTab> createState() => _AskTabState();
}

class _AskTabState extends State<AskTab> {
  final _controller = TextEditingController();
  final List<(String, Future<AskAnswer>)> _turns = [];

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _ask() {
    final q = _controller.text.trim();
    if (q.isEmpty) return;
    setState(() {
      _turns.add((q, widget.client.ask(widget.recordingId, q)));
      _controller.clear();
    });
  }

  @override
  Widget build(BuildContext context) => Column(children: [
        Expanded(
          child: ListView(children: [
            for (final (q, f) in _turns)
              Container(
                padding: const EdgeInsets.all(16),
                decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: MC.border))),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(q, style: MC.meta),
                  const SizedBox(height: 4),
                  FutureBuilder<AskAnswer>(
                    future: f,
                    builder: (context, snap) {
                      if (snap.connectionState != ConnectionState.done) return const MChip('Thinking', kind: ChipKind.proc);
                      if (snap.hasError) return Text('${snap.error}', style: const TextStyle(color: MC.err, fontSize: 14));
                      final a = snap.data!;
                      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(a.answer, style: MC.body),
                        for (final s in a.sources)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Row(children: [
                              MChip('${s.n}', kind: ChipKind.ok),
                              const SizedBox(width: 8),
                              Expanded(child: Text(s.tMs == null ? s.head : '${s.head} at ${MC.hms(s.tMs!)}', style: MC.meta)),
                            ]),
                          ),
                      ]);
                    },
                  ),
                ]),
              ),
          ]),
        ),
        Container(
          color: MC.app,
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: Row(children: [
            Expanded(
              child: TextField(
                key: const Key('ask-field'),
                controller: _controller,
                style: MC.body,
                onSubmitted: (_) => _ask(),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: 'Ask about this recording',
                  hintStyle: const TextStyle(color: MC.text3),
                  filled: true,
                  fillColor: MC.inset,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: const BorderSide(color: MC.borderStrong)),
                ),
              ),
            ),
            const SizedBox(width: 8),
            MButton('Ask', primary: true, onPressed: _ask),
          ]),
        ),
      ]);
}
