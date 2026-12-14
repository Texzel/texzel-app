package com.texzel.app

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioPlaybackCaptureConfiguration
import android.media.AudioRecord
import android.media.MediaRecorder
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ConcurrentHashMap

/**
 * The phone as a capture source: the one place where Android's audio calls live. Dart (`capture_native.dart`) starts a capture by an id and gets
 * 16 kHz, one channel, 16 bit little endian audio on the event channel, in chunks of 100 ms. Stereo is mixed down here, by Android, because the capture is
 * asked for in mono.
 *
 * Channel `com.texzel.app/capture`: `caps`, `requestShizuku`, `start` (`id`, `kind`, `device`), `stop` (`id`).
 * Channel `com.texzel.app/capture/events`: `{t: pcm, id, b}`, `{t: end, id, e}` and `{t: devices}`.
 *
 * Four kinds:
 *  - `mic`: an `AudioRecord` on the built in microphone, or on a wired, USB or Bluetooth one that [device] names.
 *  - `media`: an `AudioRecord` with the playback capture of Android (`AudioPlaybackCaptureConfiguration`) on a `MediaProjection`. Android shows its own prompt
 *    each time. It records the sound of media, games and unknown usages. Android does not give the audio of calls, and apps may keep their sound out of it.
 *  - `callFar` and `callNear`: call audio through Shizuku ([ShizukuCall], UNVERIFIED on a real phone).
 */
class CaptureChannel(private val context: Context, messenger: BinaryMessenger) : MethodChannel.MethodCallHandler, EventChannel.StreamHandler {
    companion object {
        private const val TAG = "TexzelCapture"
        private const val RATE = 16000
        private const val CHUNK_BYTES = 3200 // 100 ms

        /** Distinct from the other request codes of the app (42, 4207). */
        const val REQUEST_PROJECTION = 7461

        @Volatile var instance: CaptureChannel? = null
    }

    private val main = Handler(Looper.getMainLooper())
    private val audio = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val shizuku = ShizukuCall(context)
    private val pumps = ConcurrentHashMap<String, Pump>()
    private val calls = ConcurrentHashMap<String, Int>()
    private var events: EventChannel.EventSink? = null
    private var pending: Pending? = null

    private class Pending(val id: String, val result: MethodChannel.Result)

    init {
        MethodChannel(messenger, "com.texzel.app/capture").setMethodCallHandler(this)
        EventChannel(messenger, "com.texzel.app/capture/events").setStreamHandler(this)
        audio.registerAudioDeviceCallback(object : AudioDeviceCallback() {
            override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo>?) = emit(mapOf("t" to "devices"))
            override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>?) = emit(mapOf("t" to "devices"))
        }, main)
        instance = this
    }

    override fun onListen(arguments: Any?, sink: EventChannel.EventSink?) {
        events = sink
    }

    override fun onCancel(arguments: Any?) {
        events = null
    }

    private fun emit(event: Map<String, Any?>) {
        main.post { events?.success(event) }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "caps" -> result.success(caps())
            "requestShizuku" -> shizuku.requestPermission { result.success(it) }
            "start" -> {
                val id = call.argument<String>("id") ?: return result.error("bad", "No id.", null)
                when (call.argument<String>("kind")) {
                    "mic" -> startMic(id, call.argument<String>("device") ?: "", result)
                    "media" -> startMedia(id, result)
                    "callFar" -> startCall(id, 0, result)
                    "callNear" -> startCall(id, 1, result)
                    else -> result.error("bad", "That input is not known.", null)
                }
            }
            "stop" -> {
                stop(call.argument<String>("id") ?: "")
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    // ------------------------------------------------------------ what the phone has

    private fun caps(): Map<String, Any?> = mapOf(
        "sdk" to Build.VERSION.SDK_INT,
        "micPermission" to (context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED),
        "shizuku" to shizuku.status(),
        "mics" to audio.getDevices(AudioManager.GET_DEVICES_INPUTS).mapNotNull { d ->
            val kind = kindOf(d) ?: return@mapNotNull null
            mapOf("id" to idOf(d, kind), "label" to labelOf(d, kind))
        },
    )

    /** The microphones that can come and go. The built in one is `mic:default`. */
    private fun kindOf(d: AudioDeviceInfo): String? = when (d.type) {
        AudioDeviceInfo.TYPE_WIRED_HEADSET -> "wired"
        AudioDeviceInfo.TYPE_USB_DEVICE, AudioDeviceInfo.TYPE_USB_HEADSET -> "usb"
        AudioDeviceInfo.TYPE_BLUETOOTH_SCO -> "bluetooth"
        else -> if (Build.VERSION.SDK_INT >= 31 && d.type == AudioDeviceInfo.TYPE_BLE_HEADSET) "bluetooth" else null
    }

    /** Letters, digits and dashes only, at most 40 characters: the server takes it in an input id. */
    private fun idOf(d: AudioDeviceInfo, kind: String): String {
        val name = (if (d.address.isNullOrEmpty()) d.productName.toString() else d.address).replace(Regex("[^A-Za-z0-9]"), "")
        return "$kind-${name.ifEmpty { d.id.toString() }}".take(40)
    }

    private fun labelOf(d: AudioDeviceInfo, kind: String): String {
        val what = when (kind) {
            "wired" -> "Wired headset"
            "usb" -> "USB microphone"
            else -> "Bluetooth microphone"
        }
        val name = d.productName?.toString().orEmpty()
        return if (name.isEmpty()) what else "$what, $name"
    }

    private fun deviceFor(id: String): AudioDeviceInfo? =
        audio.getDevices(AudioManager.GET_DEVICES_INPUTS).firstOrNull { d -> kindOf(d)?.let { idOf(d, it) } == id }

    // ------------------------------------------------------------ microphone

    private fun startMic(id: String, device: String, result: MethodChannel.Result) {
        if (context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            return result.error("denied", "Allow the microphone for this app in the settings of Android.", null)
        }
        try {
            CaptureForegroundService.start(context, null, null)
            val record = AudioRecord.Builder()
                .setAudioSource(MediaRecorder.AudioSource.MIC)
                .setAudioFormat(format())
                .setBufferSizeInBytes(bufferSize())
                .build()
            var target: AudioDeviceInfo? = null
            if (device.isNotEmpty()) {
                target = deviceFor(device) ?: run {
                    record.release()
                    return result.error("gone", "That microphone is not plugged in.", null)
                }
                record.preferredDevice = target
                routeBluetooth(target, true)
            }
            begin(id, record, target)
            result.success(null)
        } catch (e: Throwable) {
            Log.w(TAG, "microphone did not start", e)
            result.error("failed", "The microphone did not start.", null)
        }
    }

    private fun routeBluetooth(d: AudioDeviceInfo, on: Boolean) {
        if (kindOf(d) != "bluetooth") return
        try {
            if (Build.VERSION.SDK_INT >= 31) {
                if (on) audio.setCommunicationDevice(d) else audio.clearCommunicationDevice()
            } else if (on) {
                @Suppress("DEPRECATION") audio.startBluetoothSco()
            } else {
                @Suppress("DEPRECATION") audio.stopBluetoothSco()
            }
        } catch (e: Throwable) {
            Log.w(TAG, "bluetooth route", e)
        }
    }

    // ------------------------------------------------------------ media only

    private fun startMedia(id: String, result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < 29) return result.error("old", "Media only needs Android 10 or later.", null)
        val held = CaptureForegroundService.projection
        if (held != null) return startMediaWith(id, held, result)
        val activity: Activity = MyApp.currentActivity ?: return result.error("no_ui", "Open the app to let Android ask you about recording media.", null)
        if (pending != null) return result.error("busy", "Android is already asking about media.", null)
        pending = Pending(id, result)
        val manager = context.getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        activity.startActivityForResult(manager.createScreenCaptureIntent(), REQUEST_PROJECTION)
    }

    /** From MainActivity: the answer of Android's prompt. */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != REQUEST_PROJECTION) return
        val ask = pending ?: return
        if (resultCode != Activity.RESULT_OK || data == null) {
            pending = null
            return ask.result.error("denied", "You did not allow Android to record media.", null)
        }
        CaptureForegroundService.onProjection = { projection ->
            pending = null
            if (projection == null) ask.result.error("failed", "Android did not give access to media.", null) else startMediaWith(ask.id, projection, ask.result)
        }
        CaptureForegroundService.start(context, resultCode, data)
    }

    private fun startMediaWith(id: String, projection: MediaProjection, result: MethodChannel.Result) {
        try {
            val config = AudioPlaybackCaptureConfiguration.Builder(projection)
                .addMatchingUsage(AudioAttributes.USAGE_MEDIA)
                .addMatchingUsage(AudioAttributes.USAGE_GAME)
                .addMatchingUsage(AudioAttributes.USAGE_UNKNOWN)
                .build()
            val record = AudioRecord.Builder()
                .setAudioPlaybackCaptureConfig(config)
                .setAudioFormat(format())
                .setBufferSizeInBytes(bufferSize())
                .build()
            begin(id, record, null)
            result.success(null)
        } catch (e: Throwable) {
            Log.w(TAG, "media did not start", e)
            result.error("failed", "Media only did not start.", null)
        }
    }

    // ------------------------------------------------------------ call audio through Shizuku

    private fun startCall(id: String, kind: Int, result: MethodChannel.Result) {
        try {
            CaptureForegroundService.start(context, null, null)
        } catch (e: Throwable) {
            Log.w(TAG, "service for call audio", e) // the capture runs in the shell process, so it can go on without the service
        }
        calls[id] = kind
        shizuku.start(kind, { bytes -> emit(mapOf("t" to "pcm", "id" to id, "b" to bytes)) }, { error ->
            calls.remove(id)
            emit(mapOf("t" to "end", "id" to id, "e" to error.ifEmpty { null }))
        }) { reason ->
            if (reason.isEmpty()) {
                result.success(null)
            } else {
                calls.remove(id)
                result.error("failed", reason, null)
            }
        }
    }

    // ------------------------------------------------------------ the read loop

    private fun format(): AudioFormat = AudioFormat.Builder()
        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
        .setSampleRate(RATE)
        .setChannelMask(AudioFormat.CHANNEL_IN_MONO)
        .build()

    private fun bufferSize(): Int =
        maxOf(AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT) * 2, CHUNK_BYTES * 4)

    private fun begin(id: String, record: AudioRecord, device: AudioDeviceInfo?) {
        if (record.state != AudioRecord.STATE_INITIALIZED) {
            record.release()
            throw IllegalStateException("not initialised")
        }
        val pump = Pump(id, record, device)
        pumps[id] = pump
        pump.start()
    }

    private inner class Pump(val id: String, val record: AudioRecord, val device: AudioDeviceInfo?) : Thread("texzel-capture-$id") {
        @Volatile var stopping = false

        override fun run() {
            var error: String? = null
            try {
                record.startRecording()
                val buffer = ByteArray(CHUNK_BYTES)
                while (!stopping) {
                    val n = record.read(buffer, 0, buffer.size)
                    if (n < 0) {
                        error = "Android stopped this input."
                        break
                    }
                    if (n > 0) emit(mapOf("t" to "pcm", "id" to id, "b" to buffer.copyOf(n)))
                }
            } catch (e: Throwable) {
                Log.w(TAG, "read loop of $id", e)
                error = "Android stopped this input."
            } finally {
                try { record.stop() } catch (_: Throwable) {}
                try { record.release() } catch (_: Throwable) {}
                device?.let { routeBluetooth(it, false) }
                pumps.remove(id)
                if (!stopping) emit(mapOf("t" to "end", "id" to id, "e" to error))
                main.post { settle() }
            }
        }
    }

    private fun stop(id: String) {
        pumps[id]?.let {
            it.stopping = true
            it.join(1500)
        }
        calls.remove(id)?.let { shizuku.stop(it) }
        main.post { settle() }
    }

    /** When nothing records any more, the projection goes and the notification with it. Android asks again the next time. */
    private fun settle() {
        if (pumps.isEmpty() && calls.isEmpty() && pending == null) CaptureForegroundService.stop(context)
    }
}
