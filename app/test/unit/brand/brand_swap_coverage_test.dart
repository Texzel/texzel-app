import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../support/brand_scan.dart';

/// The swap tests (`expectBrandSwapped` from `test/support/brand_swap.dart`) pump a page
/// with the test brand and check what it shows. This test makes sure no page that writes the brand is left out:
/// every file in `lib/pages` that reads `Brand.` (or the firmware texts that read it) has a widget class in a swap
/// test, or a reason here why a widget test cannot mount it.
void main() {
  // Files that write the brand but cannot be mounted by a widget test, with the reason.
  const notPumped = <String, String>{
    'lib/pages/settings/sync_page.dart': 'No widget test mounts SyncPage (it needs the whole BLE and storage stack). Its one brand string is the header of the '
        'diagnostics text that goes to the clipboard. The lint test covers it.',
    'lib/pages/dfuota/firmware_update.dart': 'Shows only FirmwareKinds texts. stock_firmware_guard_test.dart checks those with the test brand.',
    'lib/pages/dfuota/firmware_mixin.dart': 'A mixin. It hands FirmwareKinds texts to the screen. stock_firmware_guard_test.dart checks them with the test brand.',
    'lib/pages/texzel/memo_button.dart': 'TexzelAppBarActions needs a live MemoService and a connected server. Its one brand string is a tooltip. The lint test covers it.',
  };

  final root = repoRoot();
  String rel(File f) => f.path.substring(root.path.length + 1);

  List<File> dartFiles(String dir) =>
      Directory('${root.path}/$dir').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')).toList()..sort((a, b) => a.path.compareTo(b.path));

  test('every page that writes the brand has a swap test, or a stated reason', () {
    final swapped = <String>{};
    for (final f in dartFiles('test')) {
      for (final m in RegExp(r"expectBrandSwapped\([^)]*page:\s*'(\w+)'").allMatches(f.readAsStringSync())) {
        swapped.add(m.group(1)!);
      }
    }
    expect(swapped, isNotEmpty);

    final missing = <String>[];
    final usedReasons = <String>{};
    for (final f in dartFiles('lib/pages')) {
      final path = rel(f);
      final text = f.readAsStringSync();
      if (!RegExp(r'\bBrand\.|\bFirmwareKinds\.').hasMatch(text)) continue;
      final classes = RegExp(r'class (\w+) extends (?:StatelessWidget|StatefulWidget)').allMatches(text).map((m) => m.group(1)!);
      if (classes.any(swapped.contains)) continue;
      if (notPumped.containsKey(path)) {
        usedReasons.add(path);
        continue;
      }
      missing.add(path);
    }
    expect(missing, isEmpty,
        reason: 'These pages write the brand and no swap test pumps them. Add a test that calls useTestBrand() and '
            "expectBrandSwapped(tester, page: '<Class>'), or add the file to notPumped with a reason.\n${missing.join('\n')}");
    expect(notPumped.keys.toSet().difference(usedReasons), isEmpty, reason: 'These notPumped entries are no longer needed.');
  });

  test('the pages the swap tests name exist', () {
    final names = <String>{};
    for (final f in dartFiles('lib')) {
      for (final m in RegExp(r'class (\w+)').allMatches(f.readAsStringSync())) {
        names.add(m.group(1)!);
      }
    }
    final unknown = <String>[];
    for (final f in dartFiles('test')) {
      for (final m in RegExp(r"expectBrandSwapped\([^)]*page:\s*'(\w+)'").allMatches(f.readAsStringSync())) {
        if (!names.contains(m.group(1))) unknown.add('${rel(f)}: ${m.group(1)}');
      }
    }
    expect(unknown, isEmpty);
  });
}
