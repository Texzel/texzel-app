package com.texzel.app

/**
 * Names the Android disconnect status codes that the logs and the Dart diagnostics print.
 *
 * Status 22 (0x16) means this phone ended the link. It is not a pairing problem, and the log must not
 * call it one. Codes without a name keep the plain `gatt_status_N` text.
 */
object BleDisconnectReason {
    const val ENDED_BY_PHONE = "ended_by_phone"
    const val LINK_RESPONSE_TIMEOUT = "link_response_timeout"
    const val CONNECTION_FAILED = "connection_failed_to_establish"

    /** The text for [status], or null when the link closed cleanly (status 0). */
    fun label(status: Int): String? = when (status) {
        0 -> null
        0x16 -> ENDED_BY_PHONE
        0x22 -> LINK_RESPONSE_TIMEOUT
        0x3e -> CONNECTION_FAILED
        else -> "gatt_status_$status"
    }
}
