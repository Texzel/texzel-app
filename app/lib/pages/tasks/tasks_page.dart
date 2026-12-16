import 'package:flutter/material.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/integrations/texzel/review_client.dart';
import 'package:omi/integrations/texzel/texzel_access.dart';
import 'package:omi/pages/shell/recorder_pill.dart';
import 'package:omi/pages/texzel/connect_server_page.dart';
import 'package:omi/pages/texzel/recording_review_page.dart';
import 'package:omi/pages/texzel/task_row.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';

/// The Tasks tab: the tasks the server found in the recordings, read from the server each time the page opens.
/// The phone keeps no copy. A tick is sent to the server at once.
class TasksPage extends StatefulWidget {
  const TasksPage({super.key, this.client, this.now});
  final ReviewClient? client;
  final DateTime Function()? now;

  @override
  State<TasksPage> createState() => _TasksPageState();
}

class _TasksPageState extends State<TasksPage> {
  static const _states = [('open', 'Open'), ('review', 'To review'), ('done', 'Done')];
  String _state = 'open';
  Future<List<ReviewTask>>? _tasks;
  ReviewClient? _own;

  ReviewClient get _client => widget.client ?? (_own ??= ReviewClient(TexzelAccess.api(SharedPreferencesUtil())));

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() => _tasks = _client.tasks(state: _state);

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: MC.main,
        appBar: tabAppBar(context),
        body: RefreshIndicator(
          color: MC.accent,
          onRefresh: () async {
            setState(_load);
            await _tasks;
          },
          child: ListView(physics: const AlwaysScrollableScrollPhysics(), children: [
            const Padding(padding: EdgeInsets.fromLTRB(16, 8, 16, 8), child: Text('Tasks', style: TextStyle(color: MC.text, fontSize: 24, height: 32 / 24, fontWeight: FontWeight.w600))),
            SizedBox(
              height: 48,
              child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12), children: [
                for (final (key, label) in _states)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                    child: ChoiceChip(
                      key: Key('tasks-$key'),
                      label: Text(label, style: TextStyle(color: _state == key ? MC.text : MC.text2, fontWeight: FontWeight.w500)),
                      selected: _state == key,
                      showCheckmark: false,
                      backgroundColor: Colors.transparent,
                      selectedColor: const Color(0xFF2C3038),
                      side: BorderSide(color: _state == key ? MC.text3 : MC.border),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
                      onSelected: (_) => setState(() {
                        _state = key;
                        _load();
                      }),
                    ),
                  ),
              ]),
            ),
            FutureBuilder<List<ReviewTask>>(
              future: _tasks,
              builder: (context, snap) {
                if (snap.connectionState != ConnectionState.done) return const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator(color: MC.accent)));
                final error = snap.error;
                if (error is ReviewException && error.unauthorized) {
                  return Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(error.message, style: MC.body),
                      const SizedBox(height: 8),
                      MButton('Connect again', key: const Key('connect-again'), primary: true, height: 48, onPressed: () => openServerPage(context)),
                    ]),
                  );
                }
                if (error != null) return ErrorLine('$error', onRetry: () => setState(_load));
                final tasks = snap.data ?? const [];
                if (tasks.isEmpty) {
                  return Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(switch (_state) { 'done' => 'No finished tasks yet.', 'review' => 'Nothing to review.', _ => 'No open tasks.' }, style: MC.meta),
                  );
                }
                return Column(children: [
                  for (final t in tasks)
                    TaskRow(
                      key: ValueKey('task-$_state-${t.id}'),
                      task: t,
                      client: _client,
                      now: widget.now ?? DateTime.now,
                      sub: [if (t.owner.isNotEmpty) t.owner, if (t.recordingTitle.isNotEmpty) t.recordingTitle].join('  ·  '),
                      onTap: t.recordingId.isEmpty
                          ? null
                          : () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => RecordingReviewPage(id: t.recordingId, client: _client))),
                    ),
                ]);
              },
            ),
          ]),
        ),
      );
}
