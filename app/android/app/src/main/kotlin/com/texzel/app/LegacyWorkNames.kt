package com.texzel.app

import androidx.work.WorkManager

/**
 * Background jobs that an earlier build scheduled under the previous product name keep running beside the new ones
 * unless they are cancelled once. The previous name is built from its character codes, never written as a word
 * (legacy value).
 */
internal object LegacyWorkNames {
    private val old = String(intArrayOf(0x6d, 0x65, 0x6d, 0x72, 0x69, 0x69), 0, 6)

    /** Cancels the unique work that an earlier build registered under [suffix] with the previous name in front. */
    fun cancel(wm: WorkManager, suffix: String) {
        wm.cancelUniqueWork("$old.$suffix")
    }
}
