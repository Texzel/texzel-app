import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/integrations/texzel/relay/recorder_bond.dart';
import 'package:omi/pages/texzel/recorder_pair_page.dart';

class _Calls implements BondCalls {
  _Calls({this.accept = true});
  final bool accept;
  final removed = <String>[];

  @override
  Future<bool> requestBond(String uuid) async => accept;

  @override
  Future<Set<String>> bondedIds() async => {};

  @override
  Future<void> removeBond(String uuid) async => removed.add(uuid);
}

RecorderBondController _controller(_Calls calls, {Future<void> Function(Duration)? delay}) =>
    RecorderBondController(calls, timeout: const Duration(seconds: 3), delay: delay ?? (d) async {});

void main() {
  testWidgets('shows the three steps and the 10 second line', (tester) async {
    final c = _controller(_Calls());
    await tester.pumpWidget(MaterialApp(home: RecorderPairPage(recorderId: 'r1', controller: c)));
    expect(find.textContaining('1. Hold the recorder button for 5 seconds'), findsOneWidget);
    expect(find.text('2. Tap Pair.'), findsOneWidget);
    expect(find.textContaining('3. A code shows on the phone prompt'), findsOneWidget);
    expect(find.textContaining('hold its button for 10 seconds'), findsOneWidget);
    expect(find.byKey(const Key('bond-check-code')), findsNothing);
    c.dispose();
  });

  testWidgets('shows the code instruction while pairing', (tester) async {
    final gate = _Gate();
    final c = _controller(_Calls(), delay: (d) => gate.wait());
    await tester.pumpWidget(MaterialApp(home: RecorderPairPage(recorderId: 'r1', controller: c)));
    await tester.tap(find.byKey(const Key('bond-pair')));
    await tester.pump();
    await tester.pump();
    expect(find.text('Check this code on the phone prompt, then press the recorder button once.'), findsOneWidget);
    gate.open();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('bond-check-code')), findsNothing);
    expect(find.textContaining('did not answer in time'), findsOneWidget);
    c.dispose();
  });

  testWidgets('shows a short failure and what to do next', (tester) async {
    final c = _controller(_Calls(accept: false));
    await tester.pumpWidget(MaterialApp(home: RecorderPairPage(recorderId: 'r1', controller: c)));
    await tester.tap(find.byKey(const Key('bond-pair')));
    await tester.pumpAndSettle();
    expect(find.text('The recorder did not open pairing. Hold its button for 5 seconds and try again.'), findsOneWidget);
    c.dispose();
  });

  testWidgets('forget calls removeBond', (tester) async {
    final calls = _Calls();
    final c = _controller(calls);
    await tester.pumpWidget(MaterialApp(home: RecorderPairPage(recorderId: 'r1', controller: c)));
    await tester.tap(find.byKey(const Key('bond-forget')));
    await tester.pumpAndSettle();
    expect(calls.removed, ['r1']);
    expect(find.text('This phone forgot the recorder.'), findsOneWidget);
    c.dispose();
  });

  testWidgets('says so when no recorder is in range', (tester) async {
    await tester.pumpWidget(MaterialApp(home: RecorderPairPage(controller: _controller(_Calls()))));
    expect(find.byKey(const Key('bond-none')), findsOneWidget);
    expect(find.byKey(const Key('bond-pair')), findsNothing);
  });
}

/// Holds the poll delay until the test opens it, so the pairing state stays on screen.
class _Gate {
  final _done = Completer<void>();

  Future<void> wait() => _done.future;

  void open() => _done.complete();
}
