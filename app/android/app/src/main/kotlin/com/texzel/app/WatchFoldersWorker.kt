package com.texzel.app

import android.content.Context
import android.util.Log
import androidx.work.*
import kotlinx.coroutines.delay
import kotlinx.coroutines.suspendCancellableCoroutine
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume

/**
 * The periodic scan of the phone's watch folders. WorkManager runs it every 30 minutes
 * and, in a second job, whenever the phone is charging, both only with a network (an unmetered
 * one when the owner chose Wi-Fi only). The work itself is Dart's: this asks the app's Dart
 * side to scan and waits for its answer, so the process lives until the scan is over.
 *
 * A cold start is the usual case: the process was started because this job fired, the Flutter
 * engine is coming up, and Dart is not listening yet. The worker waits for it (up to 30 s)
 * and asks again a few times, then gives up and lets WorkManager retry. Dart also scans by
 * itself the moment it starts, so a missed hand-over costs time, not a file.
 *
 * Charging only is a constraint of the main job, so it never runs on battery then; the
 * charging job is only added when the owner did not ask for that.
 */
class WatchFoldersWorker(ctx: Context, params: WorkerParameters) : CoroutineWorker(ctx, params) {

    companion object {
        private const val TAG = "OmiWatchFolders"
        private const val PERIODIC = "texzel.watchFolders"
        private const val ON_CHARGE = "texzel.watchFolders.charging"

        fun schedule(context: Context, enabled: Boolean, wifiOnly: Boolean, chargingOnly: Boolean) {
            val wm = WorkManager.getInstance(context.applicationContext)
            LegacyWorkNames.cancel(wm, "watchFolders")
            LegacyWorkNames.cancel(wm, "watchFolders.charging")
            if (!enabled) {
                wm.cancelUniqueWork(PERIODIC)
                wm.cancelUniqueWork(ON_CHARGE)
                Log.d(TAG, "schedule: cancelled (no folder to watch)")
                return
            }
            val network = if (wifiOnly) NetworkType.UNMETERED else NetworkType.CONNECTED
            val main = PeriodicWorkRequestBuilder<WatchFoldersWorker>(30, TimeUnit.MINUTES)
                .setConstraints(Constraints.Builder().setRequiredNetworkType(network).setRequiresCharging(chargingOnly).build())
                .build()
            wm.enqueueUniquePeriodicWork(PERIODIC, ExistingPeriodicWorkPolicy.UPDATE, main)

            if (chargingOnly) {
                wm.cancelUniqueWork(ON_CHARGE)
            } else {
                val charging = PeriodicWorkRequestBuilder<WatchFoldersWorker>(15, TimeUnit.MINUTES)
                    .setConstraints(Constraints.Builder().setRequiredNetworkType(network).setRequiresCharging(true).build())
                    .build()
                wm.enqueueUniquePeriodicWork(ON_CHARGE, ExistingPeriodicWorkPolicy.UPDATE, charging)
            }
            Log.d(TAG, "schedule: every 30 min and on charge (wifiOnly=$wifiOnly chargingOnly=$chargingOnly)")
        }
    }

    override suspend fun doWork(): Result {
        // Dart is not listening until its service has started: wait for the engine.
        var waited = 0
        while (waited < 30 && (WatchFoldersChannel.instance == null || !OmiBleManager.isFlutterAlive)) {
            delay(1000)
            waited++
        }
        val channel = WatchFoldersChannel.instance ?: return Result.retry()

        repeat(5) { attempt ->
            val finished = suspendCancellableCoroutine<Boolean> { cont ->
                channel.requestScan { done -> if (cont.isActive) cont.resume(done) }
            }
            if (finished) {
                Log.d(TAG, "doWork: Dart scanned the watch folders")
                return Result.success()
            }
            Log.d(TAG, "doWork: Dart was not ready for the scan (try ${attempt + 1})")
            delay(3000)
        }
        return Result.retry()
    }
}
