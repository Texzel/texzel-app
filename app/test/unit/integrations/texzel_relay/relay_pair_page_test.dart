import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/integrations/texzel/relay/relay_pairing.dart';
import 'package:omi/pages/texzel/relay_pair_page.dart';

import '../../../support/brand_swap.dart';

void main() {
  testWidgets('the pairing page shows the server words on a wrong code, and does not send a code that cannot be right', (tester) async {
    var tries = 0;
    await tester.pumpWidget(MaterialApp(
      home: RelayPairPage(pair: (o) async {
        tries++;
        return const PairingResult(error: 'That code is not valid. It works one time and expires after 10 minutes.');
      }),
    ));
    await tester.enterText(find.byKey(const Key('relay-address')), 'texzel.example.com');
    await tester.enterText(find.byKey(const Key('relay-code')), 'K7M2-QXRT');
    await tester.tap(find.text('Pair this phone'));
    await tester.pumpAndSettle();
    expect(tries, 1);
    expect(find.byKey(const Key('relay-error')), findsOneWidget);
    expect(find.textContaining('not valid'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('relay-code')), 'K7M');
    await tester.tap(find.text('Pair this phone'));
    await tester.pumpAndSettle();
    expect(tries, 1);
    expect(find.textContaining('8 character'), findsOneWidget);
  });

  testWidgets('brand swap: the pairing page shows the test brand and no other name', (tester) async {
    useTestBrand();
    await tester.pumpWidget(MaterialApp(home: RelayPairPage(pair: (o) async => const PairingResult(error: 'stop'))));
    expectBrandSwapped(tester, page: 'RelayPairPage');
    expect(find.textContaining('your Zorbix server'), findsOneWidget);
    expect(tester.widget<TextField>(find.byKey(const Key('relay-address'))).decoration!.hintText, 'https://zorbix.example.com');
  });

  testWidgets('a pasted texzel:// link fills both', (tester) async {
    PairingOffer? got;
    await tester.pumpWidget(MaterialApp(
      home: RelayPairPage(pair: (o) async {
        got = o;
        return const PairingResult(error: 'stop');
      }),
    ));
    await tester.enterText(find.byKey(const Key('relay-address')), 'texzel://pair?s=https%3A%2F%2Fm.example.com&c=K7M2-QXRT');
    await tester.tap(find.text('Pair this phone'));
    await tester.pumpAndSettle();
    expect(got!.server, 'https://m.example.com');
    expect(got!.code, 'K7M2QXRT');
  });
}
