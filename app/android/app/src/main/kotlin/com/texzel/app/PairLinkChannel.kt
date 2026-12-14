package com.texzel.app

import android.content.Intent
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Hands a `texzel://pair?s=<server>&c=<code>` link (the QR of the server's Add a phone dialog, opened by the phone's camera or any app) to Dart.
 * The manifest registers the scheme on [MainActivity]; this carries the link over `com.texzel.app/links`.
 *
 * Cold start: the engine is pre-warmed by [MyApp] and Dart may not have asked yet, so a link that arrives first waits in [pending] until Dart calls
 * `initialLink` (which also tells this side that Dart listens). Warm start: [MainActivity.onNewIntent] delivers with `link` at once. Either way a
 * link reaches Dart once.
 */
object PairLinkChannel {
    private const val NAME = "com.texzel.app/links"

    private var channel: MethodChannel? = null
    private var dartListening = false
    private var pending: String? = null

    fun register(messenger: BinaryMessenger) {
        dartListening = false
        channel = MethodChannel(messenger, NAME).apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "initialLink" -> {
                        dartListening = true
                        result.success(pending)
                        pending = null
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    /** The pairing link an intent carries, or null (a launcher start, another scheme, another host). */
    fun linkOf(intent: Intent?): String? {
        val data = intent?.data ?: return null
        return if (intent.action == Intent.ACTION_VIEW && data.scheme == "texzel" && data.host == "pair") data.toString() else null
    }

    /** Call on the main thread. */
    fun deliver(link: String) {
        val ch = channel
        if (dartListening && ch != null) ch.invokeMethod("link", link) else pending = link
    }
}
