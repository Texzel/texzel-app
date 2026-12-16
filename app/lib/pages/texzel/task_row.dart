import 'package:flutter/material.dart';
import 'package:omi/integrations/texzel/review_client.dart';
import 'package:omi/pages/shell/when.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';

/// One task with a box that works. The box changes at once. If the server refuses or cannot be reached, the box goes back and a line says why.
/// After a tick, Undo puts the task back.
class TaskRow extends StatefulWidget {
  const TaskRow({super.key, required this.task, required this.client, required this.now, this.sub = '', this.onTap});
  final ReviewTask task;
  final ReviewClient client;
  final DateTime Function() now;

  /// More words under the task, such as who it is for and where it came from.
  final String sub;
  final VoidCallback? onTap;

  @override
  State<TaskRow> createState() => _TaskRowState();
}

class _TaskRowState extends State<TaskRow> {
  late bool _done = widget.task.done;
  bool _busy = false;

  Future<void> _set(bool done, {bool fromUndo = false}) async {
    final before = _done;
    setState(() {
      _done = done;
      _busy = true;
    });
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      await widget.client.setTaskDone(widget.task.id, done);
      if (!mounted) return;
      setState(() => _busy = false);
      messenger
        ?..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: Text(fromUndo ? 'Back to open.' : (done ? 'Marked done.' : 'Back to open.')),
          action: fromUndo ? null : SnackBarAction(label: 'Undo', onPressed: () => _set(before, fromUndo: true)),
        ));
    } on ReviewException catch (e) {
      if (!mounted) return;
      setState(() {
        _done = before;
        _busy = false;
      });
      messenger
        ?..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('Not saved. The task is ${before ? 'still done' : 'still open'}. ${e.message}')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.task;
    final now = widget.now();
    final due = t.due.isEmpty ? '' : dueWord(t.due, now, done: _done);
    final overdue = !_done && t.due.isNotEmpty && isOverdue(t.due, now);
    final line = widget.sub;
    return InkWell(
      onTap: widget.onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 52),
        padding: const EdgeInsets.only(right: 16),
        decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: MC.border))),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Semantics(
            label: _done ? 'Done. Tap to put back to open.' : 'Open. Tap to mark done.',
            checked: _done,
            child: InkResponse(
              key: Key('tick-${t.id}'),
              onTap: _busy ? null : () => _set(!_done),
              radius: 24,
              child: SizedBox(
                width: 48,
                height: 48,
                child: Center(
                  child: Container(
                    width: 20,
                    height: 20,
                    decoration: BoxDecoration(
                      color: _done ? MC.ok : Colors.transparent,
                      border: Border.all(color: _done ? MC.ok : MC.text3, width: 1.5),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: _done ? const Icon(Icons.check, size: 14, color: Colors.black) : null,
                  ),
                ),
              ),
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(t.text, style: MC.body.copyWith(decoration: _done ? TextDecoration.lineThrough : null, color: _done ? MC.text3 : MC.text)),
                if (line.isNotEmpty || due.isNotEmpty)
                  Text.rich(
                    TextSpan(style: MC.meta, children: [
                      if (line.isNotEmpty) TextSpan(text: line),
                      if (line.isNotEmpty && due.isNotEmpty) const TextSpan(text: '  ·  '),
                      // Red is for the one thing that is late, not for the whole line.
                      if (due.isNotEmpty) TextSpan(text: due, style: TextStyle(color: overdue ? MC.err : MC.text3)),
                    ]),
                  ),
              ]),
            ),
          ),
        ]),
      ),
    );
  }
}
