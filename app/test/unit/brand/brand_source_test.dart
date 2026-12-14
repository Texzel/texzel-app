import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omi/brand/brand.dart';
import 'package:omi/pages/texzel/texzel_ui.dart';

import '../../support/brand_scan.dart';

/// The places Dart cannot read (Gradle, the Android manifest, the iOS display name) are checked
/// here against the brand source, so a change of the name in one place fails until the others follow.
void main() {
  final root = repoRoot();
  String read(String path) => File('${root.path}/$path').readAsStringSync();

  tearDown(Brand.resetForTest);

  test('the brand source holds the name, the short name, the slug, the domain and a placeholder mark', () {
    const b = Brand.current;
    expect(b.name, isNotEmpty);
    expect(b.shortName, isNotEmpty);
    expect(b.slug, matches(RegExp(r'^[a-z0-9]+$')), reason: 'the slug is one lower case token');
    expect(b.slug, b.name.toLowerCase());
    expect(b.domain, 'texzel.com');
    expect(b.markGlyph, isNotEmpty);
    expect(Brand.name, b.name, reason: 'with no test brand active, the shipped brand is read');
  });

  test('the test hook swaps every value and resetForTest puts the shipped brand back', () {
    Brand.useForTest(const BrandIdentity(name: 'Zorbix', shortName: 'Zorbix', slug: 'zorbix', domain: 'zorbix.example', markGlyph: 'z'));
    expect([Brand.name, Brand.shortName, Brand.slug, Brand.domain, Brand.markGlyph], ['Zorbix', 'Zorbix', 'zorbix', 'zorbix.example', 'z']);
    Brand.resetForTest();
    expect(Brand.name, Brand.current.name);
  });

  test('the colour tokens of the brand are the ones the screens use', () {
    expect(MC.app, BrandColors.app);
    expect(MC.main, BrandColors.main);
    expect(MC.text, BrandColors.text);
    expect(MC.accent, BrandColors.accent);
    expect(MC.accentDeep, BrandColors.accentDeep);
  });

  test('the Android app label (resValue app_name, both flavors) is the brand name', () {
    final labels = RegExp(r'resValue "string", "app_name", "([^"]*)"').allMatches(read('android/app/build.gradle')).map((m) => m.group(1)).toList();
    expect(labels, [Brand.current.name, '${Brand.current.name} dev'], reason: 'prod flavor, then dev flavor, in android/app/build.gradle');
  });

  test('the flavor names in flavorizr.yaml are the brand name', () {
    final names = RegExp(r'^\s+name: "([^"]*)"', multiLine: true).allMatches(read('flavorizr.yaml')).map((m) => m.group(1)).toList();
    expect(names, [Brand.current.name, '${Brand.current.name} dev']);
  });

  test('the manifests take the label from app_name and write no label of their own', () {
    final main = read('android/app/src/main/AndroidManifest.xml');
    expect(RegExp(r'android:label="([^"]*)"').allMatches(main).map((m) => m.group(1)).toSet(), {'@string/app_name'});
    for (final flavor in ['debug', 'profile']) {
      expect(read('android/app/src/$flavor/AndroidManifest.xml'), isNot(contains('android:label')), reason: flavor);
    }
  });

  test('the Android resources define no app name of their own: there is no strings.xml to drift', () {
    final strings = Directory('${root.path}/android/app/src/main/res').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('strings.xml'));
    expect(strings, isEmpty, reason: 'app_name comes from build.gradle resValue; a strings.xml would duplicate it');
  });

  test('the foreground service notification title reads the app name resource', () {
    final kt = read('android/app/src/main/kotlin/com/texzel/app/OmiBleForegroundService.kt');
    expect(kt, contains('getString(R.string.app_name)'));
  });

  test('the iOS display name, when an iOS project exists, is the brand name', () {
    final plist = File('${root.path}/ios/Runner/Info.plist');
    if (!plist.existsSync()) {
      // This repo is Android only: ios_native/ holds a channel stub, with no Info.plist and no display name.
      expect(Directory('${root.path}/ios').existsSync(), isFalse);
      return;
    }
    final match = RegExp(r'<key>CFBundleDisplayName</key>\s*<string>([^<]*)</string>').firstMatch(plist.readAsStringSync());
    expect(match?.group(1), Brand.current.name);
  });
}
