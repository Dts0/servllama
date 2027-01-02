package com.arkanefans.servllama

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Message
import android.os.Messenger
import android.os.RemoteException
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

/** Owned by AppHost so an Activity recreation does not unload a running model. */
internal class MobiInferChannel(private val app: Context, messenger: BinaryMessenger) {
    private val main = Handler(Looper.getMainLooper())
    private var active: Session? = null

    init {
        MethodChannel(messenger, "servllama/mobiinfer").setMethodCallHandler { call, result ->
            when (call.method) {
                "soc" -> result.success(if (Build.VERSION.SDK_INT >= 31) Build.SOC_MODEL else "")
                "supported" -> result.success(supported())
                "start" -> start(call, result)
                "stop" -> active?.stop(result) ?: result.success(null)
                "isRunning" -> result.success(active?.running == true)
                else -> result.notImplemented()
            }
        }
    }

    // This is a preflight check only. The actual FastRPC probe runs inside
    // the helper process at startup and must report NPU_HEXAGON.
    private fun supported(): Boolean {
        if (Build.VERSION.SDK_INT < 31 ||
            !Regex("(?i)(?<![A-Z0-9])SM8850(?![0-9])").containsMatchIn(Build.SOC_MODEL)) return false
        val lib = app.applicationInfo.nativeLibraryDir
        return listOf("libmobiinfer.so", "libggml-htp-v81.so", "libmobi_ggml-hexagon.so")
            .all { File(lib, it).isFile }
    }

    private fun start(call: MethodCall, result: MethodChannel.Result) {
        if (active != null) {
            result.error("busy", "Stop the existing MobiInfer session first", null)
            return
        }
        if (!supported()) {
            result.error("unsupported_soc", "MobiInfer requires SM8850 and its bundled Hexagon runtime", null)
            return
        }
        val host = call.argument<String>("host") ?: "127.0.0.1"
        val port = call.argument<Int>("port") ?: 0
        val model = call.argument<String>("modelDir")
        val key = call.argument<String>("apiKey").orEmpty()
        val contextSize = call.argument<Int>("contextSize") ?: 4096
        val memoryBudgetMb = call.argument<Int>("memoryBudgetMb") ?: 10200
        val kvPrecision = call.argument<String>("kvPrecision") ?: "auto"
        val speculativeMode = call.argument<String>("speculativeMode") ?: "auto"
        val draftPath = call.argument<String>("draftPath").orEmpty()
        val draftMax = call.argument<Int>("draftMax") ?: 0
        if (!MobiInferSpeculation.valid(speculativeMode, draftPath, draftMax)) {
            result.error("spec_setup_failed", "Invalid MobiInfer speculative options", null)
            return
        }
        if (!MobiInferOptions.valid(contextSize, memoryBudgetMb, kvPrecision)) {
            result.error("invalid_args", "Invalid MobiInfer context, memory budget or KV precision", null)
            return
        }
        if (host != "127.0.0.1" || port !in 1024..65535 || model.isNullOrBlank() ||
            key.any { it.isISOControl() }) {
            result.error("invalid_args", "MobiInfer requires a model directory and a loopback port", null)
            return
        }
        // Pass credentials only over the private, bound service's Binder, never
        // as Intent data or command-line arguments.
        val request = Bundle().apply {
            putString("modelDir", model)
            putString("apiKey", key)
            putInt("port", port)
            putInt("contextSize", contextSize)
            putString("kvPrecision", kvPrecision)
            putString("speculativeMode", speculativeMode)
            putString("draftPath", draftPath)
            putInt("draftMax", draftMax)
            putInt("cpuThreads", (call.argument<Int>("cpuThreads") ?: 8).coerceIn(1, 16))
            putInt("memoryBudgetMb", memoryBudgetMb)
        }
        val session = Session(request, result)
        active = session
        session.bind()
    }

    private inner class Session(
        private var request: Bundle?,
        private var startReply: MethodChannel.Result?,
    ) : ServiceConnection {
        private var service: Messenger? = null
        private var startupError: Pair<String, String>? = null
        private val stops = mutableListOf<MethodChannel.Result>()
        val running: Boolean
            get() = startReply == null && stops.isEmpty() && service?.binder?.isBinderAlive == true

        private val timeout = Runnable { finish("timeout", "MobiInfer did not respond in time") }
        private val receiver = Messenger(Handler(Looper.getMainLooper()) { message ->
            if (active === this && stops.isEmpty() && startReply != null) {
                val data = message.data
                if (message.what == MobiInferService.READY) {
                    main.removeCallbacks(timeout)
                    startReply?.success(mapOf(
                        "modelId" to data.getString("modelId"),
                        "port" to data.getInt("port"),
                        "contextSize" to data.getInt("contextSize"),
                        "startupBudgetMb" to data.getInt("startupBudgetMb"),
                        "kvPaged" to data.getBoolean("kvPaged"),
                        "activeDraftFamily" to data.getString("activeDraftFamily"),
                    ))
                    startReply = null
                } else {
                    startupError = data.getString("code", "mobiinfer_failed") to
                        data.getString("error", "MobiInfer startup failed")
                    requestStop()
                }
            }
            true
        })

        fun bind() {
            val bound = try {
                app.bindService(Intent(app, MobiInferService::class.java), this, Context.BIND_AUTO_CREATE)
            } catch (_: SecurityException) {
                false
            }
            if (bound) main.postDelayed(timeout, 240_000)
            else finish("bind_failed", "Unable to bind the MobiInfer service")
        }

        override fun onServiceConnected(name: ComponentName, binder: IBinder) {
            if (active !== this) return
            if (service != null || request == null) {
                // Never reload a model automatically after native process death.
                died()
                return
            }
            service = Messenger(binder)
            try {
                service?.send(Message.obtain(null, MobiInferService.START).apply {
                    data = requireNotNull(request)
                    replyTo = receiver
                })
                request = null
            } catch (_: RemoteException) {
                died()
            }
        }

        fun stop(result: MethodChannel.Result) {
            stops.add(result)
            if (stops.size == 1 && startupError == null) requestStop()
        }

        private fun requestStop() {
            main.removeCallbacks(timeout)
            val current = service
            if (current == null) {
                finish("cancelled", "MobiInfer startup cancelled")
                return
            }
            try {
                // Wait for process death so the next engine can reuse its port.
                current.send(Message.obtain(null, MobiInferService.STOP))
                main.postDelayed(timeout, 6_000)
            } catch (_: RemoteException) {
                died()
            }
        }

        override fun onServiceDisconnected(name: ComponentName) = died()
        override fun onBindingDied(name: ComponentName) = died()
        override fun onNullBinding(name: ComponentName) = died()

        private fun died() {
            val failure = startupError
            if (failure == null) finish("disconnected", "MobiInfer process exited")
            else finish(failure.first, failure.second)
        }

        private fun finish(code: String, reason: String) {
            if (active !== this) return
            active = null
            main.removeCallbacks(timeout)
            request = null
            service = null
            try {
                app.unbindService(this)
            } catch (_: IllegalArgumentException) {
                // Binding itself may have failed.
            }
            startReply?.error(code, reason, null)
            startReply = null
            stops.forEach {
                if (code == "timeout") it.error(code, reason, null) else it.success(null)
            }
            stops.clear()
        }
    }
}
