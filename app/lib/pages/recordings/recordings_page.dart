import 'dart:async';
import 'package:flutter/material.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart' show SharePlus, ShareParams, XFile;
import 'package:omi/providers/device_provider.dart';
import 'package:omi/services/recordings_manager.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/pages/settings/find_devices_page.dart';
import 'package:omi/pages/recordings/marker_conversation_player_page.dart';
import 'package:omi/integrations/connector_registry.dart';
import 'package:omi/pages/recordings/recordings_types.dart';
import 'package:omi/pages/recordings/batch_card.dart';
import 'package:omi/pages/recordings/recording_player_page.dart';
import 'package:omi/pages/recordings/recordings_controller.dart';
import 'package:omi/pages/recordings/recordings_view_toggles.dart';
import 'package:omi/widgets/dialog.dart';
import 'package:omi/integrations/texzel/review_client.dart';
import 'package:omi/integrations/texzel/texzel_access.dart';
import 'package:omi/pages/shell/recorder_pill.dart';
import 'package:omi/pages/shell/row_state.dart';
import 'package:omi/pages/shell/when.dart';
import 'package:omi/pages/texzel/recording_review_page.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';
import 'package:omi/pages/texzel/memo_button.dart';
import 'package:omi/pages/texzel/memo_not_sent.dart';

// ─── Page ───────────────────────────────────────────────────────────────────
class RecordingsPage extends StatefulWidget {
  const RecordingsPage({super.key, this.controller, this.reviewClient});

  final RecordingsController? controller;

  /// The server client for the row states. Tests give a fake one. By default it is made from the saved address and token.
  final ReviewClient? reviewClient;

  @override
  State<RecordingsPage> createState() => _RecordingsPageState();
}

class _RecordingsPageState extends State<RecordingsPage> with SingleTickerProviderStateMixin {
  final _prefs = SharedPreferencesUtil();
  late final RecordingsController _controller;

  late bool _showMarkersOnly = _prefs.showMarkersOnly;
  RecordingFilterMode _filterMode = RecordingFilterMode.visible;
  // Persisted app-bar toggle: when true, ghost (discard) rows are dropped from
  // the conversations list. Only suppresses rows — the discards stay on disk.
  late bool _hideGhosts = _prefs.hideGhosts;

  // ─── Multi-select state ─────────────────────────────────────────────────
  // Selection is scoped to one day (_selDate) and one type (_selType) so a
  // selection never mixes recordings and discards. Null _selDate == off.
  String? _selDate;
  RecordingRowType? _selType;
  final Set<String> _selIds = {};
  bool get _inSelectionMode => _selDate != null;

  // Drives the action bar sliding up from / down to the bottom edge.
  late final AnimationController _selBarAnim;
  late final Animation<double> _selBarCurve;

  // Back-to-top FAB: appears once scrolled ~1.5 viewports down the day list.
  final ScrollController _scrollController = ScrollController();
  bool _showBackToTop = false;

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    final show = pos.pixels > pos.viewportDimension * 1.5;
    if (show != _showBackToTop) setState(() => _showBackToTop = show);
  }

  // ─── Selection scroll anchor ────────────────────────────────────────────
  // Entering selection mode collapses the list to the active day and drops both
  // the Unorganized section and every marker sub-row, so the row just
  // long-pressed would otherwise jump — usually far up the page, often out of
  // view. Leaving selection mode puts it all back and jumps it a second time.
  // Both transitions measure the pressed row's top edge before the rebuild and
  // scroll it back to that same y afterwards, so it stays under the finger.
  // Only the anchored row wears _anchorRowKey (see BatchCard.anchorId); it is
  // left set after a transition so the exit half can measure the same row.
  String? _anchorId;
  final GlobalKey _anchorRowKey = GlobalKey();

  double? _anchorDy() {
    final box = _anchorRowKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero).dy;
  }

  /// Puts the anchored row's top edge back on [targetDy] after the relayout.
  ///
  /// "If possible": the collapsed list can be shorter than the scroll offset it
  /// inherits, which both clamps the offset and can leave the row unbuilt — so
  /// an out-of-range offset is pulled back in first and the measurement retried
  /// on the next frame. A row that simply cannot reach [targetDy] (a short day
  /// at the top of the list) lands as close as the scroll extents allow.
  void _restoreAnchor(double targetDy, {bool retry = true}) {
    // scheduleFrame because a post-frame callback only runs if a frame is
    // actually coming: the retry below can follow a pass that changed nothing,
    // and nothing else would ask for one.
    WidgetsBinding.instance.scheduleFrame();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final pos = _scrollController.position;
      if (pos.pixels < pos.minScrollExtent || pos.pixels > pos.maxScrollExtent) {
        _scrollController.jumpTo(pos.pixels.clamp(pos.minScrollExtent, pos.maxScrollExtent));
        if (retry) _restoreAnchor(targetDy, retry: false);
        return;
      }
      final dy = _anchorDy();
      if (dy == null) {
        if (retry) _restoreAnchor(targetDy, retry: false);
        return;
      }
      final target = (pos.pixels + (dy - targetDy)).clamp(pos.minScrollExtent, pos.maxScrollExtent);
      if ((target - pos.pixels).abs() < 0.5) return;
      _scrollController.jumpTo(target);
    });
  }

  void _enterSelection(String date, RecordingRowType type, String id, double? anchorDy) {
    _anchorId = id;
    setState(() {
      _selDate = date;
      _selType = type;
      _selIds
        ..clear()
        ..add(id);
    });
    _selBarAnim.forward(from: 0);
    if (anchorDy != null) _restoreAnchor(anchorDy);
  }

  void _toggleSelection(String id) {
    setState(() {
      if (!_selIds.remove(id)) _selIds.add(id);
    });
  }

  void _selectAll(Iterable<String> ids) => setState(() => _selIds
    ..clear()
    ..addAll(ids));

  void _selectNone() => setState(_selIds.clear);

  void _exitSelection() {
    if (_selDate == null) return;
    // Slide the bar back down first, then clear state (which re-expands the
    // list) once it's fully off-screen.
    _selBarAnim.reverse().whenComplete(() {
      if (mounted && _selBarAnim.status == AnimationStatus.dismissed) {
        // Where the pinned row sits now; re-expanding puts every other day back
        // above it, so it has to be scrolled back to this same spot after.
        final anchorDy = _anchorDy();
        setState(() {
          _selDate = null;
          _selType = null;
          _selIds.clear();
        });
        if (anchorDy != null) _restoreAnchor(anchorDy);
      }
    });
  }

  Batch? _activeBatch(RecordingsController controller) {
    for (final b in controller.batches) {
      if (b.dateString == _selDate) return b;
    }
    return null;
  }

  /// The on-screen recordings/discards for the active selection day, filtered
  /// identically to [BatchCard] so "Select All" matches what's visible.
  ({List<Conversation> recordings, List<DiscardRecord> discards})? _activeRows(RecordingsController controller) {
    final b = _activeBatch(controller);
    if (b == null) return null;
    return filterBatchRows(
      b,
      _filterMode,
      _prefs.filterMinDurationSeconds,
      foldWindow: Duration(seconds: _prefs.vadSplitSeconds),
      openDrafts: controller.batches.expand((batch) => batch.draftRecordings).toList(),
      hideGhosts: _hideGhosts,
      markersOnly: _showMarkersOnly,
      markerMap: _buildMarkerMap(),
    );
  }

  Future<void> _deleteSelectedRecordings(RecordingsController controller) async {
    final rows = _activeRows(controller);
    if (rows == null) return;
    final sel = rows.recordings.where((r) => _selIds.contains(r.file.path)).toList();
    if (sel.isEmpty) return;
    final messenger = ScaffoldMessenger.of(context);
    final n = sel.length;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (c) => getDialog(
        c,
        () => Navigator.of(c).pop(false),
        () => Navigator.of(c).pop(true),
        'Delete ${n == 1 ? 'Recording' : 'Recordings'}',
        'This will permanently delete $n recording${n == 1 ? '' : 's'}. This cannot be undone.',
        confirmText: 'Delete',
      ),
    );
    if (confirm != true) return;
    try {
      await controller.deleteConversations(sel);
      _exitSelection();
      if (mounted) messenger.showSnackBar(SnackBar(content: Text('Deleted $n recording${n == 1 ? '' : 's'}')));
    } catch (e) {
      if (mounted) messenger.showSnackBar(SnackBar(content: Text('Error deleting: $e')));
    }
  }

  Future<void> _deleteSelectedDiscards(RecordingsController controller) async {
    final rows = _activeRows(controller);
    if (rows == null) return;
    final sel = rows.discards.where((d) => _selIds.contains(d.id)).toList();
    if (sel.isEmpty) return;
    final messenger = ScaffoldMessenger.of(context);
    final n = sel.length;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (c) => getDialog(
        c,
        () => Navigator.of(c).pop(false),
        () => Navigator.of(c).pop(true),
        'Delete ${n == 1 ? 'Discard' : 'Discards'}',
        'This will permanently delete $n discarded ${n == 1 ? 'segment' : 'segments'}, including their audio. '
            'They can no longer be recovered. This cannot be undone.',
        confirmText: 'Delete',
      ),
    );
    if (confirm != true) return;
    try {
      await controller.deleteDiscards(sel);
      _exitSelection();
      if (mounted) messenger.showSnackBar(SnackBar(content: Text('Deleted $n discard${n == 1 ? '' : 's'}')));
    } catch (e) {
      if (mounted) messenger.showSnackBar(SnackBar(content: Text('Error deleting: $e')));
    }
  }

  Future<void> _recoverSelectedDiscards(RecordingsController controller) async {
    final rows = _activeRows(controller);
    if (rows == null) return;
    final sel = rows.discards.where((d) => _selIds.contains(d.id)).toList();
    if (sel.isEmpty) return;
    final messenger = ScaffoldMessenger.of(context);
    if (controller.isPipelineBusy) {
      messenger.showSnackBar(const SnackBar(content: Text('Finishing sync — try recovering again in a moment.')));
      return;
    }
    final n = sel.length;
    _exitSelection();
    if (mounted) messenger.showSnackBar(SnackBar(content: Text('Recovering $n discard${n == 1 ? '' : 's'}…')));
    // One pass over all selected discards → each recovered standalone, then a
    // single "Completed" banner (instead of one ~10s banner per item).
    await controller.recoverDiscards(sel);
  }

  /// Per-row Recover. The controller clears a lingering "Completed" banner and
  /// proceeds, so the only no-op case left is a genuinely busy pipeline — show a
  /// hint there instead of silently dropping the tap.
  Future<void> _recoverDiscard(RecordingsController controller, DiscardRecord d) async {
    if (controller.isPipelineBusy) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Finishing sync — try recovering again in a moment.')));
      return;
    }
    await controller.recoverDiscard(d);
  }

  Future<void> _exportSelectedRecordings(RecordingsController controller) async {
    final rows = _activeRows(controller);
    if (rows == null) return;
    final sel = rows.recordings.where((r) => _selIds.contains(r.file.path)).toList();
    if (sel.isEmpty) return;
    final date = _selDate;
    _exitSelection();
    final files = sel.map((r) => XFile(r.file.path)).toList();
    await SharePlus.instance.share(
      ShareParams(files: files, subject: 'Recordings – $date'),
    );
  }

  Widget _buildSelectionBar(RecordingsController controller) {
    final rows = _activeRows(controller);
    final type = _selType;
    if (rows == null || type == null) return const SizedBox.shrink();
    final isRec = type == RecordingRowType.recording;
    final allIds = isRec ? rows.recordings.map((r) => r.file.path).toList() : rows.discards.map((d) => d.id).toList();
    final count = _selIds.length;
    final hasSel = count > 0;
    Color actionColor(Color enabled) => hasSel ? enabled : Colors.grey.shade700;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 6, 16, 12),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: const Color(0xFF2C2C2E),
        borderRadius: BorderRadius.circular(28),
        boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 12, offset: Offset(0, 4))],
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                icon: const Icon(Icons.close, color: Colors.white, size: 22),
                tooltip: 'Cancel',
                onPressed: _exitSelection,
              ),
              Text('$count', style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w600)),
            ],
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                icon: const Icon(Icons.checklist, color: Colors.white, size: 20),
                tooltip: 'Select all',
                onPressed: () => _selectAll(allIds),
              ),
              IconButton(
                icon: Icon(Icons.remove_done, color: hasSel ? Colors.white : Colors.grey.shade700, size: 20),
                tooltip: 'Select none',
                onPressed: hasSel ? _selectNone : null,
              ),
              if (isRec)
                IconButton(
                  icon: FaIcon(FontAwesomeIcons.shareFromSquare, color: actionColor(Colors.grey.shade300), size: 18),
                  tooltip: 'Export selected',
                  onPressed: hasSel ? () => _exportSelectedRecordings(controller) : null,
                )
              else
                IconButton(
                  icon: FaIcon(FontAwesomeIcons.rotateLeft, color: actionColor(MC.accent), size: 18),
                  tooltip: 'Recover selected',
                  onPressed: hasSel ? () => _recoverSelectedDiscards(controller) : null,
                ),
              IconButton(
                icon: FaIcon(FontAwesomeIcons.trashCan, color: actionColor(Colors.red.shade400), size: 18),
                tooltip: 'Delete selected',
                onPressed: hasSel
                    ? (isRec ? () => _deleteSelectedRecordings(controller) : () => _deleteSelectedDiscards(controller))
                    : null,
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _controller = widget.controller ?? (RecordingsController()..init());
    _selBarAnim = AnimationController(vsync: this, duration: const Duration(milliseconds: 220));
    _selBarCurve = CurvedAnimation(parent: _selBarAnim, curve: Curves.easeOutCubic, reverseCurve: Curves.easeInCubic);
    _scrollController.addListener(_onScroll);
    _controller.addListener(_readServerWhenDaysChange);
    _readServerWhenDaysChange();
    TexzelAccess.changes.addListener(_serverChanged);
  }

  @override
  void dispose() {
    _controller.removeListener(_readServerWhenDaysChange);
    TexzelAccess.changes.removeListener(_serverChanged);
    _server?.dispose();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _selBarAnim.dispose();
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  Widget _buildBackToTop() {
    final visible = _showBackToTop;
    return AnimatedSlide(
      offset: visible ? Offset.zero : const Offset(0, 1.5),
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
      child: AnimatedOpacity(
        opacity: visible ? 1 : 0,
        duration: const Duration(milliseconds: 200),
        child: IgnorePointer(
          ignoring: !visible,
          child: FloatingActionButton.small(
            heroTag: null,
            backgroundColor: const Color(0xFF2C2C2E),
            foregroundColor: Colors.white,
            elevation: 4,
            onPressed: () => _scrollController.animateTo(
              0,
              duration: const Duration(milliseconds: 400),
              curve: Curves.easeOutCubic,
            ),
            child: const Icon(Icons.keyboard_arrow_up),
          ),
        ),
      ),
    );
  }

  void _uploadAllDay(List<Conversation> filtered) {
    if (filtered.isEmpty) return;

    // Sort oldest-to-newest so they queue and upload in chronological order
    final sorted = List<Conversation>.from(filtered)..sort((a, b) => a.startTime.compareTo(b.startTime));

    int queued = 0;
    for (final c in sorted) {
      if (_controller.uploadStatus(c) != UploadStatus.all && _controller.uploadStatus(c) != UploadStatus.unavailable) {
        _controller.uploadConversation(c).ignore();
        queued++;
      }
    }
    if (queued > 0 && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Queued $queued recording${queued == 1 ? '' : 's'} for upload')),
      );
    }
  }

  /// "Delete Day" is a whole-day action: it removes everything for the date —
  /// recordings of any length, priority recordings, markers and discards
  /// (ghosts) — regardless of the active filter tab or the hide-ghosts toggle.
  /// (Partial deletes go through multi-select or the "Delete Discards" action.)
  Future<void> _deleteDayConversations(Batch batch) async {
    final messenger = ScaffoldMessenger.of(context);
    bool? confirm = await showDialog<bool>(
      context: context,
      builder: (c) => getDialog(
        c,
        () => Navigator.of(c).pop(false),
        () => Navigator.of(c).pop(true),
        'Delete Day',
        'This will permanently delete everything for ${batch.dateString} — recordings, priority recordings, '
            'markers and discards. This cannot be undone.',
        confirmText: 'Delete',
      ),
    );
    if (confirm != true) return;
    try {
      await _controller.deleteDay(batch);
    } catch (e) {
      if (mounted) {
        messenger.showSnackBar(
          SnackBar(content: Text('Error deleting day: $e')),
        );
      }
    }
  }

  Future<void> _deleteAllDiscards(Batch batch, List<DiscardRecord> discards) async {
    if (discards.isEmpty) return;
    final messenger = ScaffoldMessenger.of(context);
    final count = discards.length;

    bool? confirm = await showDialog<bool>(
      context: context,
      builder: (c) => getDialog(
        c,
        () => Navigator.of(c).pop(false),
        () => Navigator.of(c).pop(true),
        'Delete Discards',
        'This will permanently delete $count discarded ${count == 1 ? 'segment' : 'segments'} for ${batch.dateString}, '
            'including their audio. They can no longer be recovered. This cannot be undone.',
        confirmText: 'Delete',
      ),
    );
    if (confirm != true) return;
    try {
      await _controller.deleteDiscards(discards);
    } catch (e) {
      if (mounted) {
        messenger.showSnackBar(
          SnackBar(content: Text('Error deleting discards: $e')),
        );
      }
    }
  }

  PopupMenuItem<RecordingFilterMode> _buildFilterMenuItem(String label, RecordingFilterMode mode) {
    final selected = _filterMode == mode;
    return PopupMenuItem<RecordingFilterMode>(
      value: mode,
      child: Row(
        children: [
          SizedBox(
            width: 24,
            child: selected ? const Icon(Icons.check, size: 16, color: MC.accent) : null,
          ),
          Text(
            label,
            style: TextStyle(
              color: selected ? Colors.white : Colors.grey.shade300,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ],
      ),
    );
  }

  /// Right-aligned list-view controls for the Conversations header. The
  /// marker, ghost and duration filters compose on the same list. Their glyphs share a
  /// size and sit in a tight cluster; the filter funnel carries a tiny corner
  /// letter badge (M/H/A) naming the active tab.
  List<Widget> _buildListControls() {
    // One glyph size for all three so their top/bottom pixels align; a tight
    // symmetric tap pad keeps them clustered with only a small gap.
    const double iconSize = 18;
    const EdgeInsets tapPad = EdgeInsets.symmetric(horizontal: 12, vertical: 10);

    Widget noSplash(Widget child) => Theme(
          data: Theme.of(context).copyWith(
            splashColor: Colors.transparent,
            highlightColor: Colors.transparent,
            hoverColor: Colors.transparent,
          ),
          child: child,
        );

    final controls = <Widget>[];

    // Both preferences remain visible without matching rows and compose as filters.
    controls.add(RecordingsViewToggles(
      markersOnly: _showMarkersOnly,
      hideGhosts: _hideGhosts,
      showGhostToggle: !(_inSelectionMode && _selType == RecordingRowType.ghost),
      onMarkersOnlyChanged: (value) => setState(() {
        _showMarkersOnly = value;
        _prefs.showMarkersOnly = value;
      }),
      onHideGhostsChanged: (value) => setState(() {
        _hideGhosts = value;
        _prefs.hideGhosts = value;
      }),
    ));

    // Duration filter — only meaningful when short conversations are hidden
    // (filterMinDurationSeconds > 0). A tiny letter badge in the funnel's
    // bottom-right corner names the active tab (M=Main, H=Hidden, A=All) so the
    // funnel never shifts as the tab changes: grey for Main (no filtering),
    // purple for Hidden/All.
    if (_prefs.filterMinDurationSeconds > 0) {
      final (String badge, Color tint) = switch (_filterMode) {
        RecordingFilterMode.visible => ('M', Colors.grey.shade500),
        RecordingFilterMode.hidden => ('H', MC.accent),
        RecordingFilterMode.all => ('A', MC.accent),
      };
      final funnel = Padding(
        padding: tapPad,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            FaIcon(FontAwesomeIcons.filter, size: iconSize, color: tint),
            Positioned(
              right: -3,
              bottom: -3,
              child: Text(
                badge,
                style: TextStyle(
                  color: tint,
                  fontSize: 9,
                  height: 1,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
      );
      controls.add(noSplash(PopupMenuButton<RecordingFilterMode>(
        tooltip: 'Filter recordings',
        color: const Color(0xFF2C2C2E),
        position: PopupMenuPosition.under,
        initialValue: _filterMode,
        padding: EdgeInsets.zero,
        onSelected: (mode) => setState(() => _filterMode = mode),
        itemBuilder: (context) => [
          _buildFilterMenuItem('Main', RecordingFilterMode.visible),
          _buildFilterMenuItem('Hidden', RecordingFilterMode.hidden),
          _buildFilterMenuItem('All', RecordingFilterMode.all),
        ],
        child: funnel,
      )));
    }

    // Tight, even spacing so the group reads as one cluster of controls.
    return [
      for (int i = 0; i < controls.length; i++) ...[
        if (i > 0) const SizedBox(width: 2),
        controls[i],
      ],
    ];
  }

  Future<void> _deleteConversation(Conversation conversation) async {
    final messenger = ScaffoldMessenger.of(context);
    bool? confirm = await showDialog<bool>(
      context: context,
      builder: (c) => getDialog(
        c,
        () => Navigator.of(c).pop(false),
        () => Navigator.of(c).pop(true),
        'Delete Conversation',
        'This will permanently delete this recording. This cannot be undone.',
        confirmText: 'Delete',
      ),
    );
    if (confirm != true) return;
    try {
      await _controller.deleteConversation(conversation);
      if (mounted) {
        messenger.showSnackBar(
          SnackBar(content: Text('Deleted recording from ${conversation.timeRangeLabel}')),
        );
      }
    } catch (e) {
      if (mounted) {
        messenger.showSnackBar(
          SnackBar(content: Text('Error deleting recording: $e')),
        );
      }
    }
  }

  Future<void> _deleteMarkerConversation(MarkerConversation mc) async {
    final messenger = ScaffoldMessenger.of(context);
    bool? confirm = await showDialog<bool>(
      context: context,
      builder: (c) => getDialog(
        c,
        () => Navigator.of(c).pop(false),
        () => Navigator.of(c).pop(true),
        'Delete Marker',
        'This will permanently delete this marker.',
        confirmText: 'Delete',
      ),
    );
    if (confirm != true) return;
    try {
      await _controller.deleteMarkerConversation(mc);
      if (mounted) {
        messenger.showSnackBar(
          SnackBar(content: Text('Deleted Marker at ${mc.markerTimeLabel}')),
        );
      }
    } catch (e) {
      if (mounted) {
        messenger.showSnackBar(
          SnackBar(content: Text('Error deleting marker: $e')),
        );
      }
    }
  }

  Future<void> _exportAll(Batch batch, List<Conversation> conversations) async {
    if (conversations.isEmpty) return;
    final files = conversations.map((r) => XFile(r.file.path)).toList();
    await SharePlus.instance.share(
      ShareParams(files: files, subject: 'Recordings – ${batch.dateString}'),
    );
  }

  Map<String, List<MarkerConversation>> _buildMarkerMap() {
    final map = <String, List<MarkerConversation>>{};
    for (final mc in _controller.markerConversations) {
      if (mc.segment == null) continue;
      final key = mc.segment!.uri.pathSegments.last;
      map.putIfAbsent(key, () => []).add(mc);
    }
    return map;
  }

  Future<void> _openMarkerConversation(MarkerConversation mc) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => MarkerConversationPlayerPage(markerConversation: mc, controller: _controller),
      ),
    );
    await _controller.reloadBatchesSilently();
  }

  ServerIndex? _server;
  String _serverDays = '';

  void _serverChanged() {
    _serverDays = '';
    _readServerWhenDaysChange();
    if (mounted) setState(() {});
  }

  /// Reads the server again only when the list shows other days than the last read.
  void _readServerWhenDaysChange() {
    final key = _daysToRead().map((d) => d.toIso8601String()).join(',');
    if (key == _serverDays) return;
    _serverDays = key;
    _readServer();
  }

  /// The days the list shows. A phone with no recordings of its own (only memos, or a new phone) reads today and the 6 days before it.
  Set<DateTime> _daysToRead() {
    final days = <DateTime>{
      for (final b in _controller.batches.take(14)) DateTime(b.date.year, b.date.month, b.date.day),
    };
    if (days.isNotEmpty || !TexzelAccess.isSetUp(_prefs)) return days;
    final today = DateTime.now();
    return {for (var i = 0; i < 7; i++) DateTime(today.year, today.month, today.day - i)};
  }

  /// Reads the server's recordings for the days the list shows. It runs again on open and on refresh. The short saved list
  /// (see [OfflineList]) stands in when the server cannot be reached.
  Future<void> _readServer() async {
    if (!TexzelAccess.isSetUp(_prefs)) {
      _server?.dispose();
      _server = null;
      return;
    }
    final days = _daysToRead();
    final index = _server ??= ServerIndex(widget.reviewClient ?? ReviewClient(TexzelAccess.api(_prefs)))..addListener(() => mounted ? setState(() {}) : null);
    await index.load(days);
  }

  /// True when the server (or the saved list, while it cannot be reached) gave rows the phone does not have, so the page is not empty.
  bool _serverHasRows(RecordingsController controller) {
    final index = _server;
    if (index == null || (!index.loaded && index.saved == null)) return false;
    if (index.saved != null) return true;
    return index.serverOnly(phoneServerIds(controller.batches.expand((b) => b.finalizedRecordings))).isNotEmpty;
  }

  /// Recordings only the server has (another phone, a memo, a folder import). One row each, by the exact id.
  Widget _buildServerOnly(RecordingsController controller) {
    final index = _server;
    final saved = index?.saved;
    if (index == null || (!index.loaded && saved == null)) return const SizedBox.shrink();
    final ids = phoneServerIds(controller.batches.expand((b) => b.finalizedRecordings));
    final rows = index.serverOnly(ids);
    if (rows.isEmpty && saved == null) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (saved != null) OfflineLine(savedAt: saved.savedAt, now: DateTime.now()),
      if (rows.isNotEmpty) SectionHeader('On the server', count: rows.length),
      for (final r in rows)
        Builder(builder: (context) {
          final info = rowInfoOf(server: r);
          return RecordingRow(
            key: ValueKey('server-only-${r.id}'),
            time: MC.clock(r.startedAt),
            title: r.rowTitle,
            facts: [
              Text(MC.length(r.durationMs), style: MC.meta),
              // These rows stand under no day card, so a row from an earlier day says its day.
              if (dayWord(r.startedAt, DateTime.now()) != 'Today') Text(dayWord(r.startedAt, DateTime.now()), style: MC.meta),
              MChip(info.label, kind: info.kind),
            ],
            detail: info.detail.isEmpty ? null : info.detail,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => RecordingReviewPage(id: r.id, client: widget.reviewClient ?? ReviewClient(TexzelAccess.api(_prefs)))),
            ),
          );
        }),
      const SizedBox(height: 12),
    ]);
  }

  Future<void> _openConversation(Conversation conv) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ConversationPlayerPage(conversation: conv, controller: _controller),
      ),
    );
    await _controller.reloadBatchesSilently();
  }

  Widget _buildUnorganizedSection(List<Conversation> unknown) {
    if (unknown.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
          child: Row(
            children: [
              const FaIcon(
                FontAwesomeIcons.circleQuestion,
                color: Colors.amber,
                size: 13,
              ),
              const SizedBox(width: 8),
              const Text(
                'Unorganized',
                style: TextStyle(
                  color: Colors.amber,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                '· ${unknown.length} recording${unknown.length == 1 ? '' : 's'} with unknown timestamps',
                style: TextStyle(color: Colors.grey.shade500, fontSize: 12),
              ),
            ],
          ),
        ),
        ...unknown.map(
          (conv) => Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Material(
              color: Colors.grey.shade900,
              borderRadius: BorderRadius.circular(8),
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => _openConversation(conv),
                onLongPress: () => _deleteConversation(conv),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: 10,
                    horizontal: 12,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Unknown date  ·  ${MC.length(conv.duration.inMilliseconds)}',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              'Estimated: ${conv.startTime.year}-${conv.startTime.month.toString().padLeft(2, '0')}-${conv.startTime.day.toString().padLeft(2, '0')}  ·  ${conv.sizeLabel}',
                              style: TextStyle(
                                color: Colors.grey.shade500,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                      FaIcon(
                        FontAwesomeIcons.chevronRight,
                        color: Colors.grey.shade600,
                        size: 14,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 16),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final body = ChangeNotifierProvider.value(
      value: _controller,
      child: Consumer2<DeviceProvider, RecordingsController>(
        builder: (context, deviceProvider, controller, child) {
          final snack = controller.consumePendingSnack();
          if (snack != null) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) {
                ScaffoldMessenger.of(
                  context,
                ).showSnackBar(SnackBar(content: Text(snack), duration: Duration(seconds: snack.length > 80 ? 8 : 4)));
              }
            });
          }
          return Scaffold(
            backgroundColor: MC.main,
            appBar: tabAppBar(context),
            floatingActionButton: const MemoFab(),
            body: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const MemoNotSent(),
                Padding(
                  // 16 all around: a full day-gap above the title and below the
                  // "Last synced" line, matching the day-gap down to whatever
                  // sits below (the first day card, or a status card).
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          // Expanded (not a fixed Text + Spacer) so the title yields
                          // width and ellipsizes on narrow phones instead of letting
                          // the control group overflow the row — e.g. a Hidden/All
                          // filter label plus the markers + ghost toggles.
                          const Expanded(
                            child: Text(
                              'Recordings',
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 24,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          // Right-aligned list-view controls: markers-only toggle,
                          // ghost-visibility toggle, and the duration filter. Grouped
                          // here (as list controls) rather than the action-dense app
                          // bar, uniformly sized, vertically centered and evenly
                          // spaced. See [_buildListControls].
                          ..._buildListControls(),
                        ],
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      controller.isLoading
                          ? const Center(
                              child: CircularProgressIndicator(
                                color: MC.accent,
                              ),
                            )
                          : Builder(
                              builder: (context) {
                                final markerMap = _buildMarkerMap();
                                final minSeconds = _prefs.filterMinDurationSeconds;
                                // Use the same row predicate for date sections, cards and
                                // selection. Marker View only matches finalized recording
                                // rows; raw audio and unattached markers have no row yet.
                                final allOpenDrafts = controller.batches.expand((b) => b.draftRecordings).toList();
                                ({List<Conversation> recordings, List<DiscardRecord> discards}) rowsFor(Batch batch) =>
                                    filterBatchRows(
                                      batch,
                                      _filterMode,
                                      minSeconds,
                                      foldWindow: Duration(seconds: _prefs.vadSplitSeconds),
                                      openDrafts: allOpenDrafts,
                                      hideGhosts: _hideGhosts,
                                      markersOnly: _showMarkersOnly,
                                      markerMap: markerMap,
                                    );
                                final visibleBatches = controller.batches.where((b) {
                                  final rows = rowsFor(b);
                                  return rows.recordings.isNotEmpty ||
                                      rows.discards.isNotEmpty ||
                                      (!_showMarkersOnly && b.rawSegments.isNotEmpty);
                                }).toList();
                                final unknownRecordings = visibleBatches
                                    .expand((b) => rowsFor(b).recordings)
                                    .where((c) => c.isUnknown)
                                    .toList();
                                // In selection mode, collapse the list to just the
                                // active day so you can't scroll to another card and
                                // keep selecting. If the active day vanished (e.g. a
                                // background reload), drop out of selection.
                                if (_inSelectionMode && !visibleBatches.any((b) => b.dateString == _selDate)) {
                                  WidgetsBinding.instance.addPostFrameCallback((_) {
                                    if (mounted && _inSelectionMode) _exitSelection();
                                  });
                                }
                                final renderBatches = _inSelectionMode
                                    ? visibleBatches.where((b) => b.dateString == _selDate).toList()
                                    : visibleBatches;
                                return RefreshIndicator(
                                  color: MC.accent,
                                  onRefresh: () {
                                    _readServer();
                                    // syncServiceBusy as well as spState: a
                                    // background sync this controller never
                                    // started leaves spState idle, and pulling
                                    // down then produced a run that was denied
                                    // and recorded as a skip with no explanation.
                                    if ((controller.spState != SyncProcessState.idle &&
                                            controller.spState != SyncProcessState.error) ||
                                        controller.syncServiceBusy) {
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        const SnackBar(
                                          content: Text('Sync already in progress'),
                                        ),
                                      );
                                      return Future.value();
                                    }
                                    return controller.startPipeline();
                                  },
                                  child: visibleBatches.isEmpty && !_serverHasRows(controller)
                                      ? ListView(
                                          physics: const AlwaysScrollableScrollPhysics(),
                                          children: [
                                            const SizedBox(height: 100),
                                            Center(
                                              child: Column(
                                                children: [
                                                  if (_showMarkersOnly)
                                                    const Text(
                                                      'No marked recordings yet.\nPress the button on your Omi to tag a moment.',
                                                      textAlign: TextAlign.center,
                                                      style: TextStyle(color: Colors.grey, fontSize: 16),
                                                    )
                                                  else ...[
                                                    const Text('No recordings yet.', textAlign: TextAlign.center, style: MC.title),
                                                    const SizedBox(height: 4),
                                                    Text(
                                                      deviceProvider.isConnected
                                                          ? 'Pull down to get new recordings from the recorder.'
                                                          : 'Connect a recorder to get its recordings.',
                                                      textAlign: TextAlign.center,
                                                      style: MC.meta,
                                                    ),
                                                  ],
                                                  if (deviceProvider.isConnected) ...[
                                                    const SizedBox(height: 24),
                                                    MButton(
                                                      'Get new recordings',
                                                      height: 48,
                                                      onPressed: controller.spState == SyncProcessState.idle ? controller.startPipeline : null,
                                                    ),
                                                  ] else ...[
                                                    const SizedBox(height: 24),
                                                    MButton(
                                                      'Connect a recorder',
                                                      height: 48,
                                                      onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (c) => const FindDevicesPage())),
                                                    ),
                                                  ],
                                                ],
                                              ),
                                            ),
                                          ],
                                        )
                                      : ListView.builder(
                                          controller: _scrollController,
                                          physics: const AlwaysScrollableScrollPhysics(),
                                          // Top 0: the gap above the list lives
                                          // outside the scroll view — the header's
                                          // bottom padding when no status card is
                                          // shown, else the bottom-most status
                                          // card's margin — so it persists while
                                          // scrolling instead of scrolling away.
                                          padding: const EdgeInsets.only(bottom: 96),
                                          // Unorganized section hides in selection mode.
                                          itemCount: renderBatches.length + (_inSelectionMode ? 0 : 1),
                                          itemBuilder: (context, index) {
                                            if (!_inSelectionMode && index == 0) {
                                              return Column(children: [
                                                _buildServerOnly(controller),
                                                _buildUnorganizedSection(unknownRecordings),
                                              ]);
                                            }
                                            final batch = renderBatches[_inSelectionMode ? index : index - 1];
                                            final anyIntegrationEnabled = ConnectorRegistry.hasAnyConfigured(_prefs);
                                            return BatchCard(
                                              batch: batch,
                                              openDrafts: allOpenDrafts,
                                              markerMap: markerMap,
                                              anyIntegrationEnabled: anyIntegrationEnabled,
                                              filterMode: _filterMode,
                                              hideGhosts: _hideGhosts,
                                              markersOnly: _showMarkersOnly,
                                              uploadStatus: controller.uploadStatus,
                                              uploadCount: controller.actionableIntegrationCount,
                                              isUploading: controller.uploadingFiles.contains,
                                              titleFor: (c) {
                                                final t = _server?.byId(TexzelAccess.serverIdOf(c.uploadKey))?.title ?? '';
                                                return t.isEmpty ? null : t;
                                              },
                                              stateChip: TexzelAccess.isSetUp(_prefs)
                                                  ? (c) => RowStateChip(conversation: c, controller: controller, server: _server, chipOnly: true)
                                                  : null,
                                              stateAction: TexzelAccess.isSetUp(_prefs)
                                                  ? (c) => RowStateAction.of(c, controller, _server)
                                                  : null,
                                              onConversationTap: _openConversation,
                                              onMarkerTap: _openMarkerConversation,
                                              onExportAll: (conversations) => _exportAll(batch, conversations),
                                              onUploadAll: _uploadAllDay,
                                              onDeleteDay: () => _deleteDayConversations(batch),
                                              onDeleteAllDiscards: (toDeleteDiscards) => _deleteAllDiscards(
                                                batch,
                                                toDeleteDiscards,
                                              ),
                                              onDeleteMarkerConversation: _deleteMarkerConversation,
                                              onRecoverDiscard: (d) => _recoverDiscard(controller, d),
                                              onDeleteDiscard: controller.deleteDiscard,
                                              activeSelectionType:
                                                  (_inSelectionMode && batch.dateString == _selDate) ? _selType : null,
                                              selectedIds: _selIds,
                                              anchorId: _anchorId,
                                              anchorKey: _anchorRowKey,
                                              onEnterSelection: (type, id, dy) =>
                                                  _enterSelection(batch.dateString, type, id, dy),
                                              onToggleSelection: _toggleSelection,
                                            );
                                          },
                                        ),
                                );
                              },
                            ),
                      // Back-to-top FAB overlays the list (normal browse only).
                      if (!_inSelectionMode)
                        Positioned(
                          right: 16,
                          bottom: 88,
                          child: _buildBackToTop(),
                        ),
                    ],
                  ),
                ),
                // Floating action pill — in-flow below the list so it shrinks
                // the viewport (last row stays tappable) instead of overlaying.
                SafeArea(
                  top: false,
                  // axisAlignment 1.0 anchors the reveal to the bottom edge, so
                  // the bar slides up from the bottom on enter and back down on
                  // exit, while still shrinking the list as it grows.
                  child: SizeTransition(
                    sizeFactor: _selBarCurve,
                    axisAlignment: 1.0,
                    child: _buildSelectionBar(controller),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
    // Back exits selection mode first. Outside it the back press is the shell's: up inside the tab, then to Home,
    // then the app moves to the back (see AppShell), so the Bluetooth foreground service and its notification stay.
    return PopScope(
      canPop: !_inSelectionMode,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _inSelectionMode) _exitSelection();
      },
      child: body,
    );
  }
}
