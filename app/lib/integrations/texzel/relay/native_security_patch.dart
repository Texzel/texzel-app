import 'package:flutter/services.dart';

/// Reads `Build.VERSION.SECURITY_PATCH` through `SecurityPatchChannel.kt`. Empty text where the phone gives none (iOS, a test, an error).
class NativeSecurityPatch {
  NativeSecurityPatch({MethodChannel? channel}) : _c = channel ?? const MethodChannel('com.texzel.app/security_patch');
  final MethodChannel _c;

  Future<String> read() async {
    try {
      return (await _c.invokeMethod<String>('securityPatch')) ?? '';
    } on PlatformException {
      return '';
    } on MissingPluginException {
      return '';
    }
  }
}
