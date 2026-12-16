import 'package:flutter/material.dart';
import 'package:omi/brand/brand.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';

/// Short answers to the questions people ask first. Plain words, no links.
class HelpPage extends StatelessWidget {
  const HelpPage({super.key});

  List<(String, String)> get _answers => [
        ('A recording is not on the server', 'Open Recordings. A row that says Waiting is still on this phone. It goes to the server when the phone has a network.'),
        ('The server did not accept the token', 'Open More, then ${Brand.name} server. Enter a new token, or connect again with a code.'),
        ('The recorder does not connect', 'Switch Bluetooth on. Tap the recorder at the top of a page. Then tap Connect.'),
        ('Where is my data', 'The audio stays on this phone until the server has it. The phone also keeps an encrypted list of the last recordings (title, time and length), so the list shows without a connection. The texts, the tasks and the chats stay on the server. If you disconnect the server, the list is removed.'),
        ('Memo does nothing', 'Memo needs a server. Open Home and connect your server first.'),
      ];

  @override
  Widget build(BuildContext context) => Theme(
        data: MC.theme(context),
        child: Scaffold(
          appBar: AppBar(title: const Text('Help')),
          body: ListView(children: [
            for (final (q, a) in _answers)
              Container(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: MC.border))),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(q, style: MC.title),
                  const SizedBox(height: 4),
                  Text(a, style: MC.body),
                ]),
              ),
          ]),
        ),
      );
}
