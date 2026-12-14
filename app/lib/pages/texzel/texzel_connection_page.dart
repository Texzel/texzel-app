import 'package:flutter/material.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/integrations/texzel/texzel_access.dart';
import 'package:omi/integrations/texzel/relay/relay_service.dart';
import 'package:omi/integrations/texzel/update/update_service.dart';
import 'package:omi/integrations/texzel/watch/watch_service.dart';
import 'package:omi/pages/texzel/app_update_page.dart';
import 'package:omi/pages/texzel/meetings_section.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';
import 'package:omi/pages/texzel/recorders_page.dart';
import 'package:omi/pages/texzel/relay_pair_page.dart';
import 'package:omi/pages/texzel/update_card.dart';
import 'package:omi/pages/texzel/watch_folders_page.dart';
import 'package:omi/brand/brand.dart';
import 'package:omi/brand/texzel_mark.dart';

/// The connection page (mock 1): address, token, Test, the two switches and the Memo gesture,
/// and the memos that are waiting for the server.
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
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: const BorderSide(color: MC.borderStrong)),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: const BorderSide(color: MC.borderStrong)),
      );

  Widget _label(String t) => Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 4), child: Text(t, style: MC.meta));

  Widget _switch(String title, String sub, bool value, ValueChanged<bool> onChanged, {Key? key}) => Container(
        constraints: const BoxConstraints(minHeight: 48),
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
    final update = UpdateService.current;
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: !widget.embedded,
        title: TexzelTitle('${Brand.name} server'),
        actions: [if (enabled) const Padding(padding: EdgeInsets.only(right: 16), child: Center(child: MChip('Enabled', kind: ChipKind.ok)))],
      ),
      body: ListView(children: [
        if (update != null) UpdateCard(service: update),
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
            MButton(_testing ? 'Testing' : 'Test', onPressed: _testing ? null : _test),
            const SizedBox(width: 8),
            MButton('Save', primary: true, onPressed: _save),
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
        _switch('Enabled', 'Use this server for uploads and the review screens', enabled, (v) async {
          if (v) {
            _prefs.texzelServerEnabled = true;
          } else {
            _prefs.texzelServerEnabled = false;
          }
          setState(() {});
        }, key: const Key('texzel-enabled')),
        _switch('Send automatically', 'Send new recordings as they finish', _prefs.texzelServerAutoUpload, (v) {
          _prefs.texzelServerAutoUpload = v;
          setState(() {});
        }, key: const Key('texzel-auto')),
        const SizedBox(height: 12),
        const SectionHeader('Memo'),
        _switch('Record a memo button', 'On the Recordings page', _prefs.memoButton, (v) {
          _prefs.memoButton = v;
          setState(() {});
        }, key: const Key('texzel-memo-button')),
        _label('Memo gesture'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: SegmentedButton<String>(
            key: const Key('texzel-gesture'),
            showSelectedIcon: false,
            style: SegmentedButton.styleFrom(
              backgroundColor: Colors.transparent,
              foregroundColor: MC.text2,
              selectedBackgroundColor: MC.selected,
              selectedForegroundColor: MC.text,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
              visualDensity: VisualDensity.compact,
            ),
            segments: const [
              ButtonSegment(value: 'tap', label: Text('Tap to talk')),
              ButtonSegment(value: 'ptt', label: Text('Push to talk')),
            ],
            selected: {_prefs.memoGesture},
            onSelectionChanged: (s) => setState(() => _prefs.memoGesture = s.first),
          ),
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: Text('Tap to talk: tap, speak, tap. Push to talk: hold while speaking.', style: MC.meta),
        ),
        const SizedBox(height: 12),
        SectionHeader('Watch folders', count: WatchService.current?.folders.length ?? 0),
        InkWell(
          key: const Key('texzel-watch-folders'),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const WatchFoldersPage())).then((_) {
            if (mounted) setState(() {});
          }),
          child: Container(
            constraints: const BoxConstraints(minHeight: 48),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: MC.border))),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('Folders to import from', style: MC.body),
                  Text(
                    (WatchService.current?.folders.isEmpty ?? true) ? 'None yet' : WatchService.current!.folders.map((f) => f.label).join(', '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: MC.meta,
                  ),
                ]),
              ),
              const Icon(Icons.chevron_right, color: MC.text2),
            ]),
          ),
        ),
        const MeetingsSection(),
        const SizedBox(height: 12),
        const SectionHeader('Phone relay'),
        InkWell(
          key: const Key('texzel-phone-relay'),
          onTap: () {
            final paired = RelayService.current?.paired ?? false;
            Navigator.of(context).push(MaterialPageRoute(builder: (_) => paired ? const RecordersPage() : const RelayPairPage())).then((_) {
              if (mounted) setState(() {});
            });
          },
          child: Container(
            constraints: const BoxConstraints(minHeight: 48),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: MC.border))),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text((RelayService.current?.paired ?? false) ? 'Recorders' : 'Use this phone as a relay', style: MC.body),
                  Text((RelayService.current?.paired ?? false) ? 'What this phone holds and sees' : 'Pair it with a code from the server', style: MC.meta),
                ]),
              ),
              const Icon(Icons.chevron_right, color: MC.text2),
            ]),
          ),
        ),
        const SizedBox(height: 12),
        const SectionHeader('App updates'),
        InkWell(
          key: const Key('texzel-app-updates'),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AppUpdatePage())).then((_) {
            if (mounted) setState(() {});
          }),
          child: Container(
            constraints: const BoxConstraints(minHeight: 48),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: MC.border))),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(update == null || update.installedVersion.isEmpty ? 'Check for updates' : 'Version ${update.installedVersion}', style: MC.body),
                  Text(update?.ready == null ? 'Look for a new version, and set where ${Brand.name} looks' : 'Update ready: ${update!.ready!.version}', style: MC.meta),
                ]),
              ),
              const Icon(Icons.chevron_right, color: MC.text2),
            ]),
          ),
        ),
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
