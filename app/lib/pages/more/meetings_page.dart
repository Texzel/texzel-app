import 'package:flutter/material.dart';
import 'package:omi/pages/texzel/meetings_section.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';

/// Meetings: call audio, media only, the reminder, and the guide that imports the recordings meeting apps save.
class MeetingsPage extends StatelessWidget {
  const MeetingsPage({super.key});

  @override
  Widget build(BuildContext context) => Theme(
        data: MC.theme(context),
        child: Scaffold(
          appBar: AppBar(title: const Text('Meetings')),
          body: ListView(children: const [MeetingsSection()]),
        ),
      );
}
