import 'package:flutter/material.dart';
import 'package:omi/integrations/texzel/offline_list.dart';
import 'package:omi/integrations/texzel/review_client.dart';
import 'package:omi/integrations/texzel/texzel_access.dart';
import 'package:omi/models/recordings/recordings_models.dart';
import 'package:omi/pages/recordings/recordings_controller.dart';
import 'package:omi/pages/shell/upload_wait.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';

/// What one row says about its recording. One state for each row. Each failure has its own words and its own next step.
enum RowState {
  /// The audio is only on this phone. No server is set up, or it was not sent yet.
  onPhone,

  /// Waiting for its turn or for a network.
  waiting,

  /// On its way to the server now.
  sending,

  /// The upload to the server failed. The phone still has the file. Button: Send again.
  sendFailed,

  /// The server has the audio and is making the transcript.
  processing,

  /// The transcript is ready.
  ready,

  /// The server has the audio but could not make the transcript.
  transcriptFailed,

  /// The server has it and this phone does not (a recording from another phone or a memo).
  onServer,
}

class RowInfo {
  const RowInfo(this.state, this.label, this.kind, {this.detail = '', this.action = ''});
  final RowState state;
  final String label;
  final ChipKind kind;

  /// Plain words about what happened and what to do. Empty when nothing is wrong.
  final String detail;

  /// The button words for the next step. Empty when there is no step the phone can do.
  final String action;
}

/// The one state for a row. [phone] is the phone's upload state (null for a row only the server has).
/// [server] is the server's copy, when it was found by the exact id.
RowInfo rowInfoOf({PhoneSendState? phone, ReviewRecording? server}) {
  if (server != null) {
    switch (server.state) {
      case 'done':
        return const RowInfo(RowState.ready, 'Ready', ChipKind.ok);
      case 'failed':
        return const RowInfo(
          RowState.transcriptFailed,
          'Transcript failed',
          ChipKind.err,
          detail: 'The server has the audio but could not make the transcript. Open the recording on the server to try again.',
        );
      default:
        return const RowInfo(RowState.processing, 'Processing', ChipKind.proc);
    }
  }
  if (phone == null) return const RowInfo(RowState.onServer, 'On server', ChipKind.neutral);
  return switch (phone) {
    PhoneSendState.sending => const RowInfo(RowState.sending, 'Sending', ChipKind.proc),
    PhoneSendState.waiting => const RowInfo(RowState.waiting, 'Waiting', ChipKind.neutral),
    PhoneSendState.failed => const RowInfo(
        RowState.sendFailed,
        'Send failed',
        ChipKind.err,
        detail: 'The upload to the server failed. The recording is safe on this phone.',
        action: 'Send again',
      ),
    // The server has the audio but this day was not read yet or could not be read.
    PhoneSendState.delivered => const RowInfo(RowState.onServer, 'Sent', ChipKind.ok),
    PhoneSendState.none => const RowInfo(RowState.onPhone, 'On phone', ChipKind.neutral),
  };
}

/// The server's recordings for the days the list shows, found by the exact id. It is read again when the page opens or on pull to refresh.
/// The only thing the phone keeps is the short saved list (see [OfflineList]), which stands in when the server cannot be reached.
class ServerIndex extends ChangeNotifier {
  ServerIndex(this._client);
  final ReviewClient _client;

  final Map<String, ReviewRecording> _byId = {};
  OfflineSnapshot? _saved;
  bool _loaded = false;
  bool _failed = false;
  bool _disposed = false;
  int _reads = 0;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// The saved list, when the server could not be reached and a list was saved. Null otherwise.
  OfflineSnapshot? get saved => _saved;

  /// True once a read worked. A row is only called Ready, Processing or Failed when this is true.
  bool get loaded => _loaded;

  /// True when the last read did not work (no answer, or the token was refused).
  bool get failed => _failed;

  ReviewRecording? byId(String? id) => id == null ? null : _byId[id];

  /// The server's recordings no phone row matches, newest first.
  List<ReviewRecording> serverOnly(Set<String> phoneIds) {
    final source = _saved?.rows ?? _byId.values;
    final rows = [for (final r in source) if (!phoneIds.contains(r.id)) r]..sort((a, b) => b.startedAt.compareTo(a.startedAt));
    return rows;
  }

  Future<void> load(Iterable<DateTime> days) async {
    final gen = ++_reads;
    final next = <String, ReviewRecording>{};
    try {
      for (final d in days) {
        final day = await _client.day(d);
        for (final r in day.recordings) {
          next[r.id] = r;
        }
      }
      _byId
        ..clear()
        ..addAll(next);
      _loaded = true;
      _failed = false;
      _saved = null;
    } catch (e) {
      _failed = true;
      _saved = null;
      if (e is ReviewException && e.unreachable) {
        // The disk is read after the screen has the news that the server did not answer.
        _client.saved().then((s) {
          if (_disposed || gen != _reads || s == null) return;
          _saved = s;
          notifyListeners();
        });
      }
    }
    notifyListeners();
  }
}

/// The ids of the phone's recordings as the server knows them. Joined by the exact id only, never by time.
Set<String> phoneServerIds(Iterable<Conversation> all) => {
      for (final c in all)
        if (TexzelAccess.serverIdOf(c.uploadKey) != null) TexzelAccess.serverIdOf(c.uploadKey)!,
    };

/// The state chip at the end of a phone row. With Send again beside it when that is the next step.
class RowStateChip extends StatelessWidget {
  const RowStateChip({super.key, required this.conversation, required this.controller, this.server, this.chipOnly = false});
  final Conversation conversation;
  final RecordingsController controller;
  final ServerIndex? server;

  /// True when the Send again button stands elsewhere (see [RowStateAction]).
  final bool chipOnly;

  @override
  Widget build(BuildContext context) {
    final id = TexzelAccess.serverIdOf(conversation.uploadKey);
    final found = server?.byId(id);
    final info = rowInfoOf(phone: sendStateOf(controller, conversation), server: found);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      MChip(info.label, kind: info.kind),
      if (info.action.isNotEmpty && !chipOnly)
        TextButton(
          key: const Key('row-send-again'),
          style: TextButton.styleFrom(minimumSize: const Size(48, 48), padding: const EdgeInsets.symmetric(horizontal: 8)),
          onPressed: () => controller.uploadConversation(conversation, force: true),
          child: Text(info.action, style: const TextStyle(color: MC.accent, fontSize: 13, fontWeight: FontWeight.w600)),
        ),
    ]);
  }
}

/// The Send again button of a row, alone, for the right side of the row. Nothing when the row has no action.
class RowStateAction extends StatelessWidget {
  const RowStateAction({super.key, required this.conversation, required this.controller, this.server});
  final Conversation conversation;
  final RecordingsController controller;
  final ServerIndex? server;

  /// The button when this row has an action, else nothing.
  static Widget? of(Conversation conversation, RecordingsController controller, ServerIndex? server) {
    final found = server?.byId(TexzelAccess.serverIdOf(conversation.uploadKey));
    final info = rowInfoOf(phone: sendStateOf(controller, conversation), server: found);
    if (info.action.isEmpty) return null;
    return RowStateAction(conversation: conversation, controller: controller, server: server);
  }

  @override
  Widget build(BuildContext context) {
    final found = server?.byId(TexzelAccess.serverIdOf(conversation.uploadKey));
    final info = rowInfoOf(phone: sendStateOf(controller, conversation), server: found);
    return TextButton(
      key: const Key('row-send-again'),
      style: TextButton.styleFrom(minimumSize: const Size(48, 48), padding: const EdgeInsets.symmetric(horizontal: 8), tapTargetSize: MaterialTapTargetSize.shrinkWrap),
      onPressed: () => controller.uploadConversation(conversation, force: true),
      child: Text(info.action, style: const TextStyle(color: MC.accent, fontSize: 13, fontWeight: FontWeight.w600)),
    );
  }
}
