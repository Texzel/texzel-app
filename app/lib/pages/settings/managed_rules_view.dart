import 'package:flutter/material.dart';
import 'package:omi/capture/capture_policy.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';

/// Recording Settings while the Texzel server owns the rules: the values are the server's, read only, and the version is the one
/// this phone holds. Drawn first as screen 14 of `design/phone/index.html`. With the server away the page keeps showing the copy the phone cuts by.
class ManagedRulesView extends StatelessWidget {
  const ManagedRulesView({super.key, required this.rules});

  final ManagedRules rules;

  /// "2 m", "90 s", "1 h 30 m": the way the web pane writes a length.
  static String length(int seconds) {
    if (seconds % 60 == 0 && seconds > 0) return '${seconds ~/ 60} m';
    return '$seconds s';
  }

  static String number(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toString();

  /// The rows the page lists, label and value. Manual mode has no silence, speech or detector rules (the server's pane hides them too).
  static List<(String, String)> rows(ManagedRules r) => [
        ('Mode', r.manual ? 'Manual, the recorder’s button starts and stops recording' : 'Automatic, recording starts when someone speaks'),
        if (!r.manual) ...[
          ('Silence before a new recording', length(r.silenceSeconds)),
          ('Shortest recording to keep', '${r.minSpeechSeconds} s'),
          ('Longest recording', r.maxMinutes == null ? 'No limit' : '${r.maxMinutes} m'),
          ('Speech detection on the phone', r.phoneVad ? 'On' : 'Off'),
          ('Detection threshold', number(r.threshold)),
        ],
        ('Longest priority recording', '${r.priorityMaxMinutes} m'),
      ];

  @override
  Widget build(BuildContext context) {
    final list = rows(rules);
    return Theme(
      data: MC.theme(context),
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(icon: const Icon(Icons.chevron_left), onPressed: () => Navigator.of(context).maybePop(), tooltip: 'Back'),
          title: const Text('Recording settings'),
        ),
        body: ListView(children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Row(children: [
              Icon(Icons.circle, size: 8, color: MC.ok),
              SizedBox(width: 8),
              Text('Managed by your server', key: Key('managed-title'), style: TextStyle(color: MC.text, fontSize: 14, fontWeight: FontWeight.w500)),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Text(
              'Version ${rules.version}. Change them on the server, in Settings, Recording rules. A new version reaches this phone within 2 minutes, and a recording '
              'in progress keeps the rules it started with. With the server away, this phone keeps using this copy.',
              key: const Key('managed-note'),
              style: MC.meta,
            ),
          ),
          SectionHeader('Rules', count: list.length),
          for (final (label, value) in list)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: MC.border))),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(label, style: MC.title),
                const SizedBox(height: 2),
                Text(value, style: MC.meta),
              ]),
            ),
        ]),
      ),
    );
  }
}
