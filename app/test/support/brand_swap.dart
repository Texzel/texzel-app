import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/brand/brand.dart';

/// The test brand of the swap tests. It is not the old name and not the new name, so any screen that
/// still shows one of those, or shows nothing where the name belongs, fails.
const testBrand = BrandIdentity(name: 'Zorbix', shortName: 'Zorbix', slug: 'zorbix', domain: 'zorbix.example', markGlyph: '■');

/// Makes [testBrand] the active brand for the rest of the test and puts the shipped brand back afterwards.
/// Call it first in a swap test, before the page is built.
void useTestBrand() {
  Brand.useForTest(testBrand);
  addTearDown(Brand.resetForTest);
}

/// Every string the owner can see or hear on the screen: text, hints and labels of fields, tooltips, the screen
/// reader labels (semantics), icon and image labels, and the app title.
List<String> visibleStrings(WidgetTester tester) {
  final out = <String>[];
  void add(String? s) {
    if (s != null && s.isNotEmpty) out.add(s);
  }

  for (final w in tester.allWidgets) {
    if (w is Text) {
      add(w.data ?? w.textSpan?.toPlainText());
      add(w.semanticsLabel);
    } else if (w is RichText) {
      add(w.text.toPlainText());
    } else if (w is TextField) {
      final d = w.decoration;
      add(d?.hintText);
      add(d?.labelText);
      add(d?.helperText);
      add(d?.errorText);
      add(d?.prefixText);
      add(d?.suffixText);
    } else if (w is Tooltip) {
      add(w.message);
      add(w.richMessage?.toPlainText());
    } else if (w is Semantics) {
      add(w.properties.label);
      add(w.properties.hint);
      add(w.properties.value);
      add(w.properties.tooltip);
    } else if (w is Icon) {
      add(w.semanticLabel);
    } else if (w is Image) {
      add(w.semanticLabel);
    } else if (w is Title) {
      add(w.title);
    }
  }
  return out;
}

/// The check of every swap test. With [testBrand] active and the page on screen: no visible string holds the old
/// name or the new name, and (when [showsName]) at least one shows the test brand.
///
/// [page] names the page class. `brand_swap_coverage_test.dart` reads these names from the test sources and
/// fails when a page that writes the brand has none.
void expectBrandSwapped(WidgetTester tester, {required String page, bool showsName = true}) {
  final strings = visibleStrings(tester);
  // A web address is an address, not the name: the default update feed and example links keep the repository
  // name.
  final leaks = strings.where((s) => !RegExp(r'^https?://').hasMatch(s) && RegExp('texzel', caseSensitive: false).hasMatch(s)).toList();
  expect(leaks, isEmpty, reason: '$page still shows the old or the new name with the test brand active: $leaks');
  if (showsName) {
    expect(strings.any((s) => s.contains(testBrand.name)), isTrue, reason: '$page shows no ${testBrand.name}. Its strings: $strings');
  }
}
