import 'dart:io';

import 'package:flutter/services.dart';

/// What Android says about an app file or about the installed app.
class ApkInfo {
  const ApkInfo({required this.packageName, required this.versionName, required this.versionCode, required this.certs});

  final String packageName;
  final String versionName;
  final int versionCode;

  /// The SHA-256 of each signing certificate, lowercase hex.
  final Set<String> certs;
}

/// The seam for Android's package manager. Unit tests use a fake. The real one is [PlatformApkTools].
abstract class ApkInspector {
  /// The app that is running now.
  Future<ApkInfo?> installed();

  /// The app file at [path], read the way the installer reads it. Null when it is not an app file.
  Future<ApkInfo?> archive(String path);
}

/// The seam for the system installer. [install] is called only after the owner taps Install.
abstract class ApkInstaller {
  /// True when Android lets this app open its installer (Install unknown apps is on for this app).
  Future<bool> canInstall();

  /// Opens the Android screen where the owner turns that on.
  Future<void> openInstallSettings();

  /// Opens Android's own installer for the file. Nothing is installed until the owner taps there.
  Future<void> install(String path);
}

/// Android's package manager over the platform channel `com.texzel.app/appUpdate` (AppUpdateChannel.kt).
class PlatformApkTools implements ApkInspector, ApkInstaller {
  PlatformApkTools({MethodChannel? channel}) : _channel = channel ?? const MethodChannel('com.texzel.app/appUpdate');

  final MethodChannel _channel;

  static bool get supported => Platform.isAndroid;

  ApkInfo? _info(Map<Object?, Object?>? m) {
    if (m == null) return null;
    final certs = (m['certs'] as List?)?.map((e) => '$e'.toLowerCase()).toSet() ?? <String>{};
    return ApkInfo(packageName: '${m['packageName']}', versionName: '${m['versionName']}', versionCode: (m['versionCode'] as num?)?.toInt() ?? 0, certs: certs);
  }

  @override
  Future<ApkInfo?> installed() async => _info(await _channel.invokeMapMethod<Object?, Object?>('installedInfo'));

  @override
  Future<ApkInfo?> archive(String path) async => _info(await _channel.invokeMapMethod<Object?, Object?>('archiveInfo', {'path': path}));

  @override
  Future<bool> canInstall() async => await _channel.invokeMethod<bool>('canInstall') ?? false;

  @override
  Future<void> openInstallSettings() => _channel.invokeMethod<void>('openInstallSettings');

  @override
  Future<void> install(String path) => _channel.invokeMethod<void>('install', {'path': path});
}
