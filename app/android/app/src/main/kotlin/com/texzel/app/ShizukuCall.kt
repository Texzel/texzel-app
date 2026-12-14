package com.texzel.app

import android.content.ComponentName
import android.content.Context
import android.content.ServiceConnection
import android.content.pm.PackageManager
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.util.Log
import rikka.shizuku.Shizuku

/**
 * The app side of call audio through Shizuku: is Shizuku there, does this app have its permission, and a connection to [CallCaptureUserService], which
 * Shizuku starts as the shell user. Written on the public Shizuku API (Apache-2.0, `dev.rikka.shizuku`). UNVERIFIED on a real phone, see the user service.
 *
 * Shizuku has to be running. After a restart of the phone the owner starts it again (with a computer or with wireless debugging), and the status says so.
 */
class ShizukuCall(private val context: Context) {
    companion object {
        private const val TAG = "TexzelShizuku"
        private const val MANAGER_PACKAGE = "moe.shizuku.privileged.api"
        private const val REQUEST_CODE = 7462
    }

    private val main = Handler(Looper.getMainLooper())
    private var service: ICallCaptureService? = null
    private var binding = false
    private val waiting = ArrayList<(ICallCaptureService?) -> Unit>()

    /** `not_installed`, `not_running`, `needs_permission` or `ready`. */
    fun status(): String {
        val installed = try {
            context.packageManager.getPackageInfo(MANAGER_PACKAGE, 0)
            true
        } catch (_: Throwable) {
            false
        }
        return try {
            when {
                !Shizuku.pingBinder() -> if (installed) "not_running" else "not_installed"
                Shizuku.isPreV11() -> "not_running" // too old to start a user service
                Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED -> "ready"
                else -> "needs_permission"
            }
        } catch (e: Throwable) {
            Log.w(TAG, "status", e)
            if (installed) "not_running" else "not_installed"
        }
    }

    /** Shows Shizuku's own dialog. [done] gets true when the owner allowed this app. */
    fun requestPermission(done: (Boolean) -> Unit) {
        if (status() == "ready") return done(true)
        if (status() != "needs_permission") return done(false)
        val listener = object : Shizuku.OnRequestPermissionResultListener {
            override fun onRequestPermissionResult(requestCode: Int, grantResult: Int) {
                if (requestCode != REQUEST_CODE) return
                Shizuku.removeRequestPermissionResultListener(this)
                main.post { done(grantResult == PackageManager.PERMISSION_GRANTED) }
            }
        }
        Shizuku.addRequestPermissionResultListener(listener)
        try {
            Shizuku.requestPermission(REQUEST_CODE)
        } catch (e: Throwable) {
            Shizuku.removeRequestPermissionResultListener(listener)
            done(false)
        }
    }

    /** Starts a capture of [kind] (0 far side, 1 own voice). [done] gets an empty text, or the reason in plain words. */
    fun start(kind: Int, pcmOut: (ByteArray) -> Unit, endOut: (String) -> Unit, done: (String) -> Unit) {
        if (status() != "ready") return done("Shizuku is not ready.")
        connect { svc ->
            if (svc == null) return@connect done("Shizuku did not start the call audio service.")
            val sink = object : IPcmSink.Stub() {
                override fun onPcm(data: ByteArray) = pcmOut(data)
                override fun onEnd(error: String) = endOut(error)
            }
            val reason = try {
                svc.start(kind, sink)
            } catch (e: Throwable) {
                Log.w(TAG, "start", e)
                "Shizuku lost the call audio service."
            }
            done(reason ?: "")
        }
    }

    fun stop(kind: Int) {
        try {
            service?.stop(kind)
        } catch (_: Throwable) {
        }
    }

    private fun connect(then: (ICallCaptureService?) -> Unit) {
        val current = service
        if (current != null && current.asBinder().pingBinder()) return then(current)
        waiting.add(then)
        if (binding) return
        binding = true
        val args = Shizuku.UserServiceArgs(ComponentName(context.packageName, CallCaptureUserService::class.java.name))
            .processNameSuffix("callcapture")
            .daemon(false)
            .version(1)
        val connection = object : ServiceConnection {
            override fun onServiceConnected(name: ComponentName?, binder: IBinder?) {
                service = if (binder != null && binder.pingBinder()) ICallCaptureService.Stub.asInterface(binder) else null
                finish(service)
            }

            override fun onServiceDisconnected(name: ComponentName?) {
                service = null
            }
        }
        try {
            Shizuku.bindUserService(args, connection)
        } catch (e: Throwable) {
            Log.w(TAG, "bind", e)
            finish(null)
        }
    }

    private fun finish(svc: ICallCaptureService?) {
        binding = false
        val callbacks = ArrayList(waiting)
        waiting.clear()
        main.post { callbacks.forEach { it(svc) } }
    }
}
