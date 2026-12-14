package com.texzel.app

import android.content.Context
import android.content.ContextWrapper
import android.content.pm.ApplicationInfo
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Looper
import android.util.Log
import kotlin.system.exitProcess

/**
 * Call audio through Shizuku. Shizuku starts this class as a separate process with the rights of the shell user. The app talks to it through
 * [ICallCaptureService]. Nothing else in the app runs here.
 *
 * Two captures, each its own thread, each sending 16 kHz mono 16 bit audio to the app through an [IPcmSink]:
 *  - kind 0, the far side of a call: an audio policy mix that matches the playback of voice communication (`USAGE_VOICE_COMMUNICATION`) and loops it back
 *    to a recorder. The calls are the documented `AudioMixingRule`, `AudioMix` and `AudioPolicy` of Android's audio policy API. They are system APIs, so they
 *    are called by reflection, and the policy needs the `MODIFY_AUDIO_ROUTING` right that the shell user has.
 *  - kind 1, the owner's own voice: an `AudioRecord` with the `VOICE_COMMUNICATION` source. The shell user may record while a call holds the microphone.
 *
 * UNVERIFIED: this code was written from Android's documented APIs and was built, but it was NOT run on a real phone with Shizuku. The parts that only a real
 * phone can show are: the fake app context for the shell user (an AudioRecord needs a package name that Android knows), the format of the mix that the
 * phone's audio policy accepts, and whether the calling app allows its voice stream to be captured. Every failure ends in a plain text that goes back to the
 * app, and the app then falls back to media only or to the microphone. The code is original. It does not copy any call recorder.
 */
class CallCaptureUserService() : ICallCaptureService.Stub() {
    private val running = HashMap<Int, Capture>()

    override fun destroy() {
        synchronized(running) { running.values.toList() }.forEach { it.shutDown() }
        exitProcess(0)
    }

    override fun start(kind: Int, sink: IPcmSink): String {
        synchronized(running) { if (running.containsKey(kind)) return "" } // a repeat does no harm
        return try {
            prepareShellApp()
            val capture = if (kind == KIND_FAR) openFarSide(sink) else openOwnVoice(sink)
            synchronized(running) { running[kind] = capture }
            capture.start()
            ""
        } catch (e: Throwable) {
            Log.w(TAG, "call capture $kind did not start", e)
            "Call audio did not start. Shizuku could not open the audio of the call on this phone."
        }
    }

    override fun stop(kind: Int) {
        val capture = synchronized(running) { running.remove(kind) } ?: return
        capture.shutDown()
    }

    // ------------------------------------------------------------ the shell side of the app

    /**
     * A process that app_process starts has no app. The audio classes read the package name of the current app, so the process gets a bound app named
     * `com.android.shell`, which is the package of the shell user. Done by reflection on the activity thread, once.
     */
    private fun prepareShellApp() {
        if (prepared) return
        try {
            Looper.prepareMainLooper()
        } catch (_: Throwable) {
            // There is a main looper already.
        }
        val threadClass = Class.forName("android.app.ActivityThread")
        val thread = threadClass.getDeclaredConstructor().apply { isAccessible = true }.newInstance()
        threadClass.getDeclaredField("sCurrentActivityThread").apply { isAccessible = true }.set(null, thread)
        threadClass.getDeclaredField("mSystemThread").apply { isAccessible = true }.setBoolean(thread, true)
        val bindClass = Class.forName("android.app.ActivityThread\$AppBindData")
        val bind = bindClass.getDeclaredConstructor().apply { isAccessible = true }.newInstance()
        val info = ApplicationInfo().apply { packageName = SHELL_PACKAGE }
        bindClass.getDeclaredField("appInfo").apply { isAccessible = true }.set(bind, info)
        threadClass.getDeclaredField("mBoundApplication").apply { isAccessible = true }.set(thread, bind)
        systemContext = ShellContext(threadClass.getDeclaredMethod("getSystemContext").invoke(thread) as Context)
        prepared = true
    }

    /** The system context, with the package name of the shell user. */
    private class ShellContext(base: Context) : ContextWrapper(base) {
        override fun getPackageName(): String = SHELL_PACKAGE
        override fun getOpPackageName(): String = SHELL_PACKAGE
    }

    // ------------------------------------------------------------ the far side

    private fun openFarSide(sink: IPcmSink): Capture {
        val context = systemContext ?: throw IllegalStateException("no context")
        val usage = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION).build()

        val ruleBuilder = Class.forName("android.media.audiopolicy.AudioMixingRule\$Builder")
        val rules = ruleBuilder.getConstructor().newInstance()
        ruleBuilder.getMethod("addRule", AudioAttributes::class.java, Int::class.javaPrimitiveType).invoke(rules, usage, RULE_MATCH_ATTRIBUTE_USAGE)
        val ruleClass = Class.forName("android.media.audiopolicy.AudioMixingRule")
        val rule = ruleBuilder.getMethod("build").invoke(rules)

        val format = AudioFormat.Builder()
            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
            .setSampleRate(MIX_RATE)
            .setChannelMask(AudioFormat.CHANNEL_IN_STEREO)
            .build()
        val mixBuilder = Class.forName("android.media.audiopolicy.AudioMix\$Builder")
        val mixes = mixBuilder.getConstructor(ruleClass).newInstance(rule)
        mixBuilder.getMethod("setFormat", AudioFormat::class.java).invoke(mixes, format)
        mixBuilder.getMethod("setRouteFlags", Int::class.javaPrimitiveType).invoke(mixes, ROUTE_FLAG_LOOP_BACK)
        val mixClass = Class.forName("android.media.audiopolicy.AudioMix")
        val mix = mixBuilder.getMethod("build").invoke(mixes)

        val policyBuilder = Class.forName("android.media.audiopolicy.AudioPolicy\$Builder")
        val policies = policyBuilder.getConstructor(Context::class.java).newInstance(context)
        policyBuilder.getMethod("addMix", mixClass).invoke(policies, mix)
        val policyClass = Class.forName("android.media.audiopolicy.AudioPolicy")
        val policy = policyBuilder.getMethod("build").invoke(policies)

        val audio = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val code = AudioManager::class.java.getMethod("registerAudioPolicy", policyClass).invoke(audio, policy) as Int
        if (code != 0) throw IllegalStateException("registerAudioPolicy answered $code")
        val record = policyClass.getMethod("createAudioRecordSink", mixClass).invoke(policy, mix) as AudioRecord
        return Capture(KIND_FAR, record, sink, stereo48 = true) {
            try {
                AudioManager::class.java.getMethod("unregisterAudioPolicy", policyClass).invoke(audio, policy)
            } catch (_: Throwable) {
            }
        }
    }

    // ------------------------------------------------------------ the owner's voice

    private fun openOwnVoice(sink: IPcmSink): Capture {
        val format = AudioFormat.Builder()
            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
            .setSampleRate(OUT_RATE)
            .setChannelMask(AudioFormat.CHANNEL_IN_MONO)
            .build()
        val size = maxOf(AudioRecord.getMinBufferSize(OUT_RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT) * 2, CHUNK_BYTES * 4)
        val record = AudioRecord.Builder()
            .setAudioSource(MediaRecorder.AudioSource.VOICE_COMMUNICATION)
            .setAudioFormat(format)
            .setBufferSizeInBytes(size)
            .build()
        return Capture(KIND_OWN, record, sink, stereo48 = false) {}
    }

    // ------------------------------------------------------------ one capture thread

    private class Capture(
        private val kind: Int,
        private val record: AudioRecord,
        private val sink: IPcmSink,
        private val stereo48: Boolean,
        private val release: () -> Unit,
    ) : Thread("texzel-call-capture-$kind") {
        @Volatile private var stopping = false

        fun shutDown() {
            stopping = true
            join(1500)
        }

        override fun run() {
            var error = ""
            try {
                if (record.state != AudioRecord.STATE_INITIALIZED) throw IllegalStateException("not initialised")
                record.startRecording()
                val raw = ByteArray(if (stereo48) CHUNK_BYTES * 6 else CHUNK_BYTES)
                while (!stopping) {
                    val n = record.read(raw, 0, raw.size)
                    if (n < 0) {
                        error = "Android stopped the call audio."
                        break
                    }
                    if (n > 0) sink.onPcm(if (stereo48) downmix(raw, n) else raw.copyOf(n))
                }
            } catch (e: Throwable) {
                Log.w(TAG, "call capture $kind ended", e)
                error = "Android stopped the call audio."
            } finally {
                try { record.stop() } catch (_: Throwable) {}
                try { record.release() } catch (_: Throwable) {}
                release()
                try { sink.onEnd(error) } catch (_: Throwable) {}
            }
        }
    }

    companion object {
        private const val TAG = "TexzelCallCapture"
        private const val SHELL_PACKAGE = "com.android.shell"
        const val KIND_FAR = 0
        const val KIND_OWN = 1
        private const val OUT_RATE = 16000
        private const val MIX_RATE = 48000
        private const val CHUNK_BYTES = 3200 // 100 ms of 16 kHz mono 16 bit
        private const val RULE_MATCH_ATTRIBUTE_USAGE = 1
        private const val ROUTE_FLAG_LOOP_BACK = 2

        @Volatile private var prepared = false
        @Volatile private var systemContext: Context? = null

        /** 48 kHz stereo 16 bit to 16 kHz mono 16 bit: three frames make one sample, and the two channels are averaged. */
        fun downmix(stereo: ByteArray, length: Int): ByteArray {
            val frames = length / 4
            val out = ByteArray(frames / 3 * 2)
            var o = 0
            var f = 0
            while (f + 3 <= frames) {
                var sum = 0
                for (i in 0 until 3) {
                    val at = (f + i) * 4
                    val left = (stereo[at].toInt() and 0xFF) or (stereo[at + 1].toInt() shl 8)
                    val right = (stereo[at + 2].toInt() and 0xFF) or (stereo[at + 3].toInt() shl 8)
                    sum += left + right
                }
                val v = sum / 6
                out[o++] = (v and 0xFF).toByte()
                out[o++] = ((v shr 8) and 0xFF).toByte()
                f += 3
            }
            return out
        }
    }
}
