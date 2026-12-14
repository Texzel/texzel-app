import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/integrations/texzel/relay/recorder_bond.dart';
import 'package:omi/integrations/texzel/seal/sec10_service.dart';
import 'package:omi/pages/texzel/device_security.dart';
import 'package:omi/pages/texzel/recorder_pair_page.dart';

class _Calls implements BondCalls {
  @override
  Future<bool> requestBond(String uuid) async => true;

  var _bonded = false;

  @override
  Future<Set<String>> bondedIds() async => _bonded ? {'r1'} : {};

  @override
  Future<void> removeBond(String uuid) async {}

  void bond() => _bonded = true;
}

void main() {
  group('the security line', () {
    testWidgets('says the audio is sealed for a Secure or SEC10 recorder', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: SecurityLine(sealed: true))));
      expect(find.text('Audio sealed on the recorder'), findsOneWidget);
    });

    testWidgets('says Standard protection otherwise', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: SecurityLine(sealed: false))));
      expect(find.text('Standard protection'), findsOneWidget);
      expect(find.text('Audio sealed on the recorder'), findsNothing);
    });
  });

  group('forget this phone', () {
    Widget app(Future<ForgetResult> Function() forget) => MaterialApp(home: ForgetPhonePage(recorderName: 'Clip', forget: forget));

    testWidgets('shows what it does and does nothing until the owner confirms', (tester) async {
      var calls = 0;
      await tester.pumpWidget(app(() async {
        calls++;
        return ForgetResult.done;
      }));
      expect(find.textContaining('stops sealing new audio for this phone'), findsOneWidget);
      expect(find.textContaining('can already open stay open'), findsOneWidget);
      expect(find.text('Clip'), findsOneWidget);
      expect(calls, 0);
      await tester.tap(find.byKey(const Key('forget-confirm')));
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(find.textContaining('This phone is forgotten.'), findsOneWidget);
      expect(find.byKey(const Key('forget-confirm')), findsNothing);
    });

    testWidgets('says what to do when the recorder does not answer, and lets the owner try again', (tester) async {
      var n = 0;
      await tester.pumpWidget(app(() async => n++ == 0 ? ForgetResult.notInRange : ForgetResult.done));
      await tester.tap(find.byKey(const Key('forget-confirm')));
      await tester.pumpAndSettle();
      expect(find.text('The recorder did not answer. Bring it close to this phone and try again.'), findsOneWidget);
      await tester.tap(find.byKey(const Key('forget-confirm')));
      await tester.pumpAndSettle();
      expect(find.textContaining('This phone is forgotten.'), findsOneWidget);
    });

    testWidgets('a refusal is shown as a refusal', (tester) async {
      await tester.pumpWidget(app(() async => ForgetResult.refused));
      await tester.tap(find.byKey(const Key('forget-confirm')));
      await tester.pumpAndSettle();
      expect(find.textContaining('The recorder refused.'), findsOneWidget);
    });

    testWidgets('Cancel leaves without sending anything', (tester) async {
      var calls = 0;
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (c) => TextButton(
            onPressed: () => Navigator.of(c).push(MaterialPageRoute(builder: (_) => ForgetPhonePage(recorderName: 'Clip', forget: () async => ++calls == 0 ? ForgetResult.done : ForgetResult.done))),
            child: const Text('open'),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('forget-cancel')));
      await tester.pumpAndSettle();
      expect(find.text('open'), findsOneWidget);
      expect(calls, 0);
    });
  });

  group('pairing seals the recorder', () {
    testWidgets('after the bond the page enrolls the phone key and says so', (tester) async {
      final calls = _Calls();
      final c = RecorderBondController(calls, timeout: const Duration(seconds: 3), delay: (d) async {});
      final asked = <String>[];
      await tester.pumpWidget(MaterialApp(
        home: RecorderPairPage(
          recorderId: 'r1',
          controller: c,
          enroll: (id) async {
            asked.add(id);
            return EnrollResult.done;
          },
        ),
      ));
      calls.bond();
      await tester.tap(find.byKey(const Key('bond-pair')));
      await tester.pumpAndSettle();
      expect(asked, ['r1']);
      expect(find.text('Audio is sealed on the recorder. This phone can preview it.'), findsOneWidget);
      c.dispose();
    });

    testWidgets('a server with no sealing key leaves the recorder as it was, and the page says so', (tester) async {
      final calls = _Calls()..bond();
      final c = RecorderBondController(calls, timeout: const Duration(seconds: 3), delay: (d) async {});
      await tester.pumpWidget(MaterialApp(home: RecorderPairPage(recorderId: 'r1', controller: c, enroll: (_) async => EnrollResult.serverKeyMissing)));
      await tester.tap(find.byKey(const Key('bond-pair')));
      await tester.pumpAndSettle();
      expect(find.text('Your server gave no sealing key. Audio is not sealed yet.'), findsOneWidget);
      c.dispose();
    });
  });
}
