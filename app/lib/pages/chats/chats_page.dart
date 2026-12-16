import 'package:flutter/material.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/integrations/texzel/review_client.dart';
import 'package:omi/integrations/texzel/texzel_access.dart';
import 'package:omi/pages/chats/chat_groups.dart';
import 'package:omi/pages/shell/recorder_pill.dart';
import 'package:omi/pages/texzel/connect_server_page.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';

/// Opens a chat over the tab bar, so the bar is not in the way of the keyboard. [id] is empty for a new chat.
Future<void> openChat(BuildContext context, {String id = '', String title = '', ReviewClient? client}) =>
    Navigator.of(context, rootNavigator: true).push(MaterialPageRoute<void>(builder: (_) => ChatPage(id: id, title: title, client: client)));

/// The Chats tab: the chats on the server, grouped by when they were last used. Read from the server each time the page opens.
class ChatsPage extends StatefulWidget {
  const ChatsPage({super.key, this.client, this.now});
  final ReviewClient? client;
  final DateTime Function()? now;

  @override
  State<ChatsPage> createState() => _ChatsPageState();
}

class _ChatsPageState extends State<ChatsPage> {
  Future<List<ChatSummary>>? _chats;
  ReviewClient? _own;

  ReviewClient get _client => widget.client ?? (_own ??= ReviewClient(TexzelAccess.api(SharedPreferencesUtil())));

  @override
  void initState() {
    super.initState();
    _chats = _client.chats();
  }

  Future<void> _open({String id = '', String title = ''}) async {
    await openChat(context, id: id, title: title, client: _client);
    if (mounted) setState(() => _chats = _client.chats());
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: MC.main,
        appBar: tabAppBar(context),
        floatingActionButton: FloatingActionButton.extended(
          key: const Key('new-chat'),
          backgroundColor: MC.selected,
          foregroundColor: MC.text,
          elevation: 0,
          heroTag: null,
          onPressed: () => _open(),
          icon: const Icon(Icons.add),
          label: const Text('New Chat'),
        ),
        body: RefreshIndicator(
          color: MC.accent,
          onRefresh: () async {
            setState(() => _chats = _client.chats());
            await _chats;
          },
          child: ListView(physics: const AlwaysScrollableScrollPhysics(), padding: const EdgeInsets.only(bottom: 96), children: [
            const Padding(padding: EdgeInsets.fromLTRB(16, 8, 16, 8), child: Text('Chats', style: TextStyle(color: MC.text, fontSize: 24, height: 32 / 24, fontWeight: FontWeight.w600))),
            FutureBuilder<List<ChatSummary>>(
              future: _chats,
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
                if (error != null) return ErrorLine('$error', onRetry: () => setState(() => _chats = _client.chats()));
                final groups = groupChats(snap.data ?? const [], (widget.now ?? DateTime.now)());
                if (groups.isEmpty) return const Padding(padding: EdgeInsets.all(16), child: Text('No chats yet. Ask a question about your recordings.', style: MC.meta));
                return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  for (final g in groups) ...[
                    SectionHeader(g.label),
                    for (final c in g.chats) NavRow(key: ValueKey('chat-${c.id}'), title: c.title.isEmpty ? 'Chat' : c.title, onTap: () => _open(id: c.id, title: c.title)),
                  ],
                ]);
              },
            ),
          ]),
        ),
      );
}

/// One chat. The answer comes back whole. If the server cannot be reached, the question stays in the box, the page says it was not sent
/// and offers Send again. Nothing is queued on the phone.
class ChatPage extends StatefulWidget {
  const ChatPage({super.key, this.id = '', this.title = '', this.client});
  final String id;
  final String title;
  final ReviewClient? client;

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  final _box = TextEditingController();
  final _lines = <ChatLine>[];
  late String _id = widget.id;
  bool _loading = false;
  bool _sending = false;
  String? _notSent;
  String? _loadError;
  ReviewClient? _own;

  ReviewClient get _client => widget.client ?? (_own ??= ReviewClient(TexzelAccess.api(SharedPreferencesUtil())));

  @override
  void initState() {
    super.initState();
    if (_id.isNotEmpty) _read();
  }

  @override
  void dispose() {
    _box.dispose();
    super.dispose();
  }

  Future<void> _read() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final lines = await _client.chatLines(_id);
      if (!mounted) return;
      setState(() {
        _lines
          ..clear()
          ..addAll(lines);
        _loading = false;
      });
    } on ReviewException catch (e) {
      if (mounted) {
        setState(() {
          _loadError = e.message;
          _loading = false;
        });
      }
    }
  }

  Future<void> _send() async {
    final question = _box.text.trim();
    if (question.isEmpty || _sending) return;
    setState(() {
      _sending = true;
      _notSent = null;
    });
    try {
      final reply = await _client.askAll(question, conversationId: _id.isEmpty ? null : _id);
      if (!mounted) return;
      setState(() {
        _id = reply.conversationId.isEmpty ? _id : reply.conversationId;
        _lines
          ..add(ChatLine(true, question))
          ..add(ChatLine(false, reply.answer));
        _box.clear();
        _sending = false;
      });
    } on ReviewException catch (e) {
      // The text stays in the box. Nothing is kept anywhere else.
      if (!mounted) return;
      setState(() {
        _notSent = e.unauthorized ? 'Not sent. The server did not accept the token.' : 'Not sent. ${e.message} Your text is still in the box.';
        _sending = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: MC.main,
        appBar: AppBar(
          backgroundColor: MC.main,
          title: Text(widget.title.isEmpty ? 'New Chat' : widget.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: MC.text, fontSize: 16, fontWeight: FontWeight.w600)),
        ),
        body: SafeArea(
          child: Column(children: [
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator(color: MC.accent))
                  : _loadError != null
                      ? ErrorLine(_loadError!, onRetry: _read)
                      : ListView(padding: const EdgeInsets.all(16), children: [
                          if (_lines.isEmpty) const Text('Ask a question about your recordings.', style: MC.meta),
                          for (final l in _lines)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 12),
                              child: Align(
                                alignment: l.fromOwner ? Alignment.centerRight : Alignment.centerLeft,
                                child: Container(
                                  constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.86),
                                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                  decoration: BoxDecoration(color: l.fromOwner ? MC.selected : Colors.transparent, border: Border.all(color: MC.border), borderRadius: BorderRadius.circular(4)),
                                  child: SelectableText(l.text, style: MC.body),
                                ),
                              ),
                            ),
                          if (_sending) const Text('Thinking', style: MC.meta),
                        ]),
            ),
            if (_notSent != null)
              Container(
                key: const Key('not-sent'),
                padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
                decoration: const BoxDecoration(border: Border(top: BorderSide(color: MC.border))),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Padding(padding: EdgeInsets.only(top: 6), child: Icon(Icons.circle, size: 8, color: MC.warn)),
                    const SizedBox(width: 8),
                    Expanded(child: Text(_notSent!, style: MC.body)),
                  ]),
                  TextButton(
                    key: const Key('send-again'),
                    style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                    onPressed: _send,
                    child: const Text('Send again', style: TextStyle(color: MC.accent, fontWeight: FontWeight.w600)),
                  ),
                ]),
              ),
            Container(
              padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
              decoration: const BoxDecoration(border: Border(top: BorderSide(color: MC.border))),
              child: Row(children: [
                Expanded(
                  child: TextField(
                    key: const Key('chat-box'),
                    controller: _box,
                    minLines: 1,
                    maxLines: 5,
                    textInputAction: TextInputAction.newline,
                    style: MC.body,
                    decoration: const InputDecoration(hintText: 'Ask about your recordings', hintStyle: TextStyle(color: MC.text3), border: InputBorder.none),
                  ),
                ),
                IconButton(
                  key: const Key('chat-send'),
                  constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                  tooltip: 'Send',
                  onPressed: _sending ? null : _send,
                  icon: const Icon(Icons.arrow_upward, color: MC.text),
                ),
              ]),
            ),
          ]),
        ),
      );
}
