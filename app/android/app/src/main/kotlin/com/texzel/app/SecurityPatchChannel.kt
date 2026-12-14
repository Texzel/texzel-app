package com.texzel.app

import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * The Android security patch level of this phone (`Build.VERSION.SECURITY_PATCH`, a date such as `2024-03-01`), for the relay (
 * CVE-2024-0039: an Android Bluetooth bug that runs code, fixed in the 2024-03-01 patch level). The relay holds the owner's server token and
 * phone key, and talks to a recorder over the phone's Bluetooth stack, so an old phone is told about it. Dart compares the date
 * (`security_patch.dart`); this side only reads it. The answer is an empty string when the system gives none.
 */
object SecurityPatchChannel {
    private const val NAME = "com.texzel.app/security_patch"

    /** The patch level as the system states it, or an empty string. */
    fun level(): String = Build.VERSION.SECURITY_PATCH ?: ""

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, NAME).setMethodCallHandler { call, result ->
            when (call.method) {
                "securityPatch" -> result.success(level())
                else -> result.notImplemented()
            }
        }
    }
}
