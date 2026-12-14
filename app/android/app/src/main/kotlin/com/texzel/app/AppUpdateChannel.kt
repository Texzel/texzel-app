package com.texzel.app

import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest

/** The provider that hands a downloaded update to Android's installer. Its own class, so it cannot clash with a plugin's FileProvider. */
class UpdateFileProvider : FileProvider()

/**
 * The `com.texzel.app/appUpdate` channel. It answers what Android's package manager says about the installed app and about a downloaded APK
 * (name, version, the SHA-256 of each signing certificate), and it opens Android's own installer for the file. It never installs on its own: the
 * installer asks the owner. Which file to trust is decided in Dart (`lib/integrations/texzel/update/`).
 */
class AppUpdateChannel(private val context: Context, messenger: BinaryMessenger) {
    companion object {
        const val CHANNEL = "com.texzel.app/appUpdate"
        private const val APK_MIME = "application/vnd.android.package-archive"
    }

    init {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "installedInfo" -> result.success(describe(installedPackage()))
                    "archiveInfo" -> result.success(describe(archivePackage(call.argument<String>("path")!!)))
                    "canInstall" -> result.success(context.packageManager.canRequestPackageInstalls())
                    "openInstallSettings" -> {
                        startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${context.packageName}")))
                        result.success(null)
                    }
                    "install" -> {
                        val file = File(call.argument<String>("path")!!)
                        val uri = FileProvider.getUriForFile(context, "${context.packageName}.updatefiles", file)
                        startActivity(
                            Intent(Intent.ACTION_VIEW).setDataAndType(uri, APK_MIME).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        )
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("UPDATE", e.message, null)
            }
        }
    }

    private fun startActivity(intent: Intent) {
        val activity = MyApp.currentActivity
        if (activity != null) activity.startActivity(intent) else context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }

    @Suppress("DEPRECATION")
    private val signingFlag: Int
        get() = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) PackageManager.GET_SIGNING_CERTIFICATES else PackageManager.GET_SIGNATURES

    private fun installedPackage(): PackageInfo? = context.packageManager.getPackageInfo(context.packageName, signingFlag)

    /** The file as the installer reads it. Null means Android could not read an app from it. */
    private fun archivePackage(path: String): PackageInfo? = context.packageManager.getPackageArchiveInfo(path, signingFlag)

    /** The SHA-256 of each certificate that signed the app now (a key change in the past does not count). */
    @Suppress("DEPRECATION")
    private fun certs(info: PackageInfo): List<String> {
        val signatures = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.signingInfo?.apkContentsSigners ?: return emptyList()
        } else {
            info.signatures
        } ?: return emptyList()
        return signatures.map { s -> MessageDigest.getInstance("SHA-256").digest(s.toByteArray()).joinToString("") { "%02x".format(it) } }
    }

    @Suppress("DEPRECATION")
    private fun describe(info: PackageInfo?): Map<String, Any>? {
        if (info == null) return null
        val code = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) info.longVersionCode else info.versionCode.toLong()
        return mapOf(
            "packageName" to info.packageName,
            "versionName" to (info.versionName ?: ""),
            "versionCode" to code,
            "certs" to certs(info),
        )
    }
}
