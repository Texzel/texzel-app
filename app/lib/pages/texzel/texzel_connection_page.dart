import 'package:flutter/material.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/integrations/texzel/texzel_access.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';
import 'package:omi/brand/brand.dart';
import 'package:omi/brand/texzel_mark.dart';

/// The server page: address, token, Test, the two switches, and the memos that are waiting for the server. Memo settings, watch folders,
/// meetings, recorders and updates have their own rows in More.
class TexzelConnectionPage extends StatelessWidget {
  const TexzelConnectionPage({super.key});

  @override
  Widget build(BuildContext context) => Theme(
        data: MC.theme(context),
        child: const TexzelConnectionView(),
      );
}

class TexzelConnectionView extends StatefulWidget {
  const TexzelConnectionView({super.key, this.embedded = false, this.prefs});

  /// Inside the review tabs (no back button).
  final bool embedded;
  final SharedPreferencesUtil? prefs;

  @override
  State<TexzelConnectionView> createState() => _TexzelConnectionViewState();
}

class _TexzelConnectionViewState extends State<TexzelConnectionView> {
  late final SharedPreferencesUtil _prefs = widget.prefs ?? SharedPreferencesUtil();
  late final TextEditingController _url = TextEditingController(text: _prefs.texzelServerUrl);
  late final TextEditingController _token = TextEditingController(text: _prefs.texzelServerToken);
  ConnectionCheck? _result;
  bool _testing = false;

  @override
  void dispose() {
    _url.dispose();
    _token.dispose();
    super.dispose();
  }

  Future<void> _test() async {
    setState(() {
      _testing = true;
      _result = null;
    });
    final res = await TexzelAccess.test(_url.text, _token.text.trim());
    if (mounted) {
      setState(() {
        _testing = false;
        _result = res;
      });
    }
  }

  Future<void> _save() async {
    await TexzelAccess.save(_prefs, url: _url.text, token: _token.text);
    if (!mounted) return;
    setState(() => _url.text = _prefs.texzelServerUrl);
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Saved')));
  }

  InputDecoration _field(String hint) => InputDecoration(
        isDense: true,
        hintText: hint,
        hintStyle: const TextStyle(color: MC.text3),
        filled: true,
        fillColor: MC.inset,
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: const BorderSide(color: MC.borderStrong)),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: const BorderSide(color: MC.borderStrong)),
      );

  Widget _label(String t) => Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 4), child: Text(t, style: MC.meta));

  Widget _switch(String title, String sub, bool value, ValueChanged<bool> onChanged, {Key? key}) => Container(
        constraints: const BoxConstraints(minHeight: 52),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: MC.border))),
        child: Row(children: [
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(title, style: MC.body), Text(sub, style: MC.meta)])),
          Switch(
            key: key,
            value: value,
            onChanged: onChanged,
            activeThumbColor: Colors.white,
            activeTrackColor: MC.accentDeep,
          ),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final enabled = _prefs.texzelServerEnabled;
    final lane = MemoService.current?.lane;
    final waiting = lane?.pending ?? const <String>[];
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: !widget.embedded,
        title: TexzelTitle('${Brand.name} server'),
        actions: [if (enabled) const Padding(padding: EdgeInsets.only(right: 16), child: Center(child: MChip('Enabled', kind: ChipKind.ok)))],
      ),
      body: ListView(children: [
        if (TexzelAccess.link(_prefs) == ServerLink.refused)
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Text('The server did not accept the token. Enter a new token, then tap Save.', key: Key('token-refused'), style: MC.body),
          ),
        _label('Server address'),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: TextField(key: const Key('texzel-url'), controller: _url, style: MC.body, keyboardType: TextInputType.url, autocorrect: false, decoration: _field('https://${Brand.slug}.example.com'))),
        _label('API token'),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: TextField(key: const Key('texzel-token'), controller: _token, style: MC.body, obscureText: true, autocorrect: false, enableSuggestions: false, decoration: _field('mt_...'))),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: Text('Create an API token in the web app, Settings, Security. It is kept in this phone\'s secure storage.', style: MC.meta),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(children: [
            MButton(_testing ? 'Testing' : 'Test', height: 48, onPressed: _testing ? null : _test),
            const SizedBox(width: 8),
            MButton('Save', primary: true, height: 48, onPressed: _save),
          ]),
        ),
        if (_result != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
            child: Row(children: [
              Icon(Icons.circle, size: 8, color: _result == ConnectionCheck.connected ? MC.ok : (_result == ConnectionCheck.tokenRejected ? MC.warn : MC.err)),
              const SizedBox(width: 8),
              Text(_result!.message, style: MC.title),
            ]),
          ),
        const SizedBox(height: 12),
        const SectionHeader('Sending'),
        _switch('Enabled', 'Use this server for uploads and the server screens', enabled, (v) {
          _prefs.texzelServerEnabled = v;
          setState(() {});
        }, key: const Key('texzel-enabled')),
        _switch('Send automatically', 'Send new recordings as they finish', _prefs.texzelServerAutoUpload, (v) {
          _prefs.texzelServerAutoUpload = v;
          setState(() {});
        }, key: const Key('texzel-auto')),
        if (waiting.isNotEmpty) ...[
          SectionHeader('Memos to send', count: waiting.length),
          for (final id in waiting)
            RecordingRow(
              time: '',
              title: id,
              facts: [
                lane!.stoppedMessage(id) == null ? const MChip('Waiting for the server', kind: ChipKind.warn) : const MChip('Stopped', kind: ChipKind.err),
              ],
              detail: lane.stoppedMessage(id) ?? 'Kept on this phone. Sent again on its own.',
              onTap: lane.stoppedMessage(id) == null ? null : () async {
                await lane.retry(id);
                if (mounted) setState(() {});
              },
            ),
        ],
      ]),
    );
  }
}
