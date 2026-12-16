import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import '../../../support/fake_recordings_controller.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/pages/more/more_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/brand_swap.dart';

void main() {
  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (_) async => null,
    );
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
  });

  testWidgets('brand swap: More shows the test brand and no other name', (tester) async {
    useTestBrand();
    await tester.pumpWidget(inShell(const MorePage()));
    expectBrandSwapped(tester, page: 'MorePage');
  });
}
