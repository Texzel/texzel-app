package com.texzel.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.IBinder
import android.util.Log
import androidx.core.content.ContextCompat

/**
 * Keeps the app alive while it records a meeting. Android stops a microphone capture of an app that has no foreground service, and a MediaProjection
 * needs a foreground service of its own type before the app may use it (Android 14).
 *
 * The service holds nothing but the notification and the [MediaProjection] of the media only input. The audio is read by [CaptureChannel]. The notification says
 * that a meeting is recorded, so the owner always sees it.
 */
class CaptureForegroundService : Service() {
    companion object {
        private const val TAG = "TexzelCaptureService"
        private const val CHANNEL_ID = "meeting_capture"
        private const val NOTIFICATION_ID = 7461
        private const val EXTRA_RESULT = "projection_result"
        private const val EXTRA_DATA = "projection_data"

        /** The projection that Android's prompt gave, for the media only input. Null when there is none. */
        @Volatile var projection: MediaProjection? = null

        /** Called once the service holds the projection (or null when Android refused it). */
        @Volatile var onProjection: ((MediaProjection?) -> Unit)? = null

        fun start(context: Context, resultCode: Int?, data: Intent?) {
            val intent = Intent(context, CaptureForegroundService::class.java)
            if (data != null && resultCode != null) intent.putExtra(EXTRA_RESULT, resultCode).putExtra(EXTRA_DATA, data)
            ContextCompat.startForegroundService(context, intent)
        }

        fun stop(context: Context) {
            releaseProjection()
            context.stopService(Intent(context, CaptureForegroundService::class.java))
        }

        /** Android asks again for each use: the token of a projection is not kept. */
        fun releaseProjection() {
            try {
                projection?.stop()
            } catch (_: Throwable) {
            }
            projection = null
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val data = intent?.let { if (Build.VERSION.SDK_INT >= 33) it.getParcelableExtra(EXTRA_DATA, Intent::class.java) else @Suppress("DEPRECATION") it.getParcelableExtra(EXTRA_DATA) }
        val wantsProjection = data != null
        try {
            startAsForeground(wantsProjection)
        } catch (e: Throwable) {
            Log.w(TAG, "could not start in the foreground", e)
            if (wantsProjection) onProjection?.invoke(null)
            onProjection = null
            stopSelf()
            return START_NOT_STICKY
        }
        if (wantsProjection) {
            val code = intent.getIntExtra(EXTRA_RESULT, 0)
            val granted = try {
                getSystemService(MediaProjectionManager::class.java).getMediaProjection(code, data!!)
            } catch (e: Throwable) {
                Log.w(TAG, "Android refused the projection", e)
                null
            }
            projection = granted
            granted?.registerCallback(object : MediaProjection.Callback() {
                override fun onStop() {
                    if (projection === granted) projection = null
                }
            }, null)
            val callback = onProjection
            onProjection = null
            callback?.invoke(granted)
        }
        return START_NOT_STICKY
    }

    private fun startAsForeground(withProjection: Boolean) {
        val notification = notification()
        if (Build.VERSION.SDK_INT >= 30) {
            var type = ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
            if (withProjection) type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
            startForeground(NOTIFICATION_ID, notification, type)
        } else if (Build.VERSION.SDK_INT >= 29 && withProjection) {
            startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun notification(): Notification {
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel(CHANNEL_ID, "Meetings", NotificationManager.IMPORTANCE_LOW))
        val open = packageManager.getLaunchIntentForPackage(packageName)?.let {
            PendingIntent.getActivity(this, 0, it, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        }
        return Notification.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_texzel)
            .setContentTitle("Recording a meeting")
            .setContentText("The server started this meeting. Stop it from the server.")
            .setOngoing(true)
            .setContentIntent(open)
            .build()
    }

    override fun onDestroy() {
        releaseProjection()
        super.onDestroy()
    }
}
