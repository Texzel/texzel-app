import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/pages/texzel/recorders_page.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';

import '../../../support/relay_rig.dart';

/// The layout of the Recorders page: a status chip is as wide as its text, a row without a time keeps no empty
/// column, and the security line keeps a normal distance from the line of the row above it.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null; // the fake server is on the loopback and answers for itself

  testWidgets('a chip in a Wrap is as wide as its text, not as wide as the row', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: SizedBox(width: 300, child: Wrap(children: [MChip('Held', kind: ChipKind.ok)]))),
    ));
    expect(tester.getSize(find.byType(MChip)).width, lessThan(100));
    expect(tester.getSize(find.byType(MChip)).height, 20);
  });

  testWidgets('a row without a time starts its title at the left padding', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: RecordingRow(time: '', title: 'Omi DK2', facts: [Text('x')])),
    ));
    expect(tester.getTopLeft(find.text('Omi DK2')).dx, 16);
  });

  testWidgets('the security line sits 8 or more below the row line, and the Held chip is narrow', (tester) async {
    late RelayRig r;
    await tester.runAsync(() async {
      r = await RelayRig.make();
      final w = r.wearable();
      await r.see(w.id, -58);
      await r.tick();
    });
    await tester.pumpWidget(MaterialApp(home: RecordersPage(engine: r.engine)));
    await tester.pump(const Duration(milliseconds: 200));
    final rowBottom = tester.getBottomLeft(find.byType(RecordingRow)).dy;
    final lineTop = tester.getTopLeft(find.byKey(const Key('security-line'))).dy;
    expect(lineTop - rowBottom, greaterThanOrEqualTo(8));
    expect(tester.getSize(find.widgetWithText(MChip, 'Held')).width, lessThan(100));
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async => r.dispose());
  });
}
