import 'package:flutter/material.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';

/// Memo: the button on Home and Recordings, and how it records.
class MemoSettingsPage extends StatefulWidget {
  const MemoSettingsPage({super.key, this.prefs});
  final SharedPreferencesUtil? prefs;

  @override
  State<MemoSettingsPage> createState() => _MemoSettingsPageState();
}

class _MemoSettingsPageState extends State<MemoSettingsPage> {
  late final SharedPreferencesUtil _prefs = widget.prefs ?? SharedPreferencesUtil();

  Widget _switch(String title, String sub, bool value, ValueChanged<bool> onChanged, {Key? key}) => Container(
        constraints: const BoxConstraints(minHeight: 52),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: MC.border))),
        child: Row(children: [
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(title, style: MC.body), Text(sub, style: MC.meta)])),
          Switch(key: key, value: value, onChanged: onChanged, activeThumbColor: Colors.white, activeTrackColor: MC.accentDeep),
        ]),
      );

  @override
  Widget build(BuildContext context) => Theme(
        data: MC.theme(context),
        child: Scaffold(
          appBar: AppBar(title: const Text('Memo')),
          body: ListView(children: [
            _switch('Show the Memo button', 'On Home and Recordings', _prefs.memoButton, (v) => setState(() => _prefs.memoButton = v), key: const Key('texzel-memo-button')),
            const Padding(padding: EdgeInsets.fromLTRB(16, 12, 16, 4), child: Text('How it records', style: MC.meta)),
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
                  minimumSize: const Size(0, 48),
                ),
                segments: const [
                  ButtonSegment(value: 'tap', label: Text('Tap to talk')),
                  ButtonSegment(value: 'ptt', label: Text('Push to talk')),
                ],
                selected: {_prefs.memoGesture},
                onSelectionChanged: (s) => setState(() => _prefs.memoGesture = s.first),
              ),
            ),
            const Padding(padding: EdgeInsets.fromLTRB(16, 8, 16, 8), child: Text('Tap to talk: tap, speak, tap. Push to talk: hold while speaking.', style: MC.meta)),
          ]),
        ),
      );
}
