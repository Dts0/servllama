package com.arkanefans.servllama

import android.app.Application
import android.app.Service
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Message
import android.os.Messenger
import android.os.Process
import android.os.RemoteException
import android.system.Os
import android.system.OsConstants
import com.mobiinfer.demo.LlamaEngine
import com.mobiinfer.demo.nativeSetFilesDir
import java.io.File
import java.net.BindException
import java.net.HttpURLConnection
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.ServerSocket
import java.net.URL
import java.util.concurrent.Executors
import org.json.JSONObject

/**
 * Single-use bound process. The two llama.cpp forks have incompatible native
 * ABIs with identical SONAMEs, so neither can run in the other's linker scope.
 */
class MobiInferService : Service() {
    internal companion object {
        const val START = 1
        const val STOP = 2
        const val READY = 3
        const val FAILED = 4
        private const val HOST = "127.0.0.1"
    }

    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private var started = false
    private var stopping = false
    private var engine: LlamaEngine? = null // Access only on worker.
    private var specLaunch: MobiInferSpeculation.Launch? = null

    private val control = Messenger(Handler(Looper.getMainLooper()) { msg ->
        if (msg.sendingUid != Process.myUid()) return@Handler true
        when (msg.what) {
            START -> {
                val receiver = msg.replyTo ?: return@Handler true
                if (!started && !stopping) {
                    started = true
                    val options = msg.data
                    worker.execute { startEngine(options, receiver) }
                }
            }
            STOP -> terminate()
        }
        true
    })

    override fun onBind(intent: Intent): IBinder {
        check(Application.getProcessName() == "$packageName:mobiinfer")
        return control.binder
    }

    private fun startEngine(options: Bundle, receiver: Messenger) {
        // Native error text can contain full paths. Return the failed stage and
        // numeric status instead of relaying raw exception strings to logs.
        var stage = "Check the Qwen4 HQ2 model files"
        val reply = try {
            val root = File(requireNotNull(options.getString("modelDir")))
            val model = File(root, "models/qwen4-les-hexagon.gguf")
            val experts = File(root, "experts-htp-tiled")
            check(model.isFile && model.canRead() && File(experts, "manifest.json").isFile)
            val contextSize = options.getInt("contextSize")
            val memoryBudgetMb = options.getInt("memoryBudgetMb")
            val kvPrecision = requireNotNull(options.getString("kvPrecision"))
            val speculativeMode = requireNotNull(options.getString("speculativeMode"))
            val draftPath = options.getString("draftPath").orEmpty()
            val draftMax = options.getInt("draftMax")
            check(MobiInferSpeculation.valid(speculativeMode, draftPath, draftMax))
            check(MobiInferOptions.valid(contextSize, memoryBudgetMb, kvPrecision))
            stage = "Check the requested context against device RAM"
            val ramBytes = Os.sysconf(OsConstants._SC_PHYS_PAGES) * Os.sysconf(OsConstants._SC_PAGESIZE)
            if (!MobiInferOptions.fitsDevice(contextSize, ramBytes)) {
                throw ContextLimit()
            }
            val port = options.getInt("port")
            val key = options.getString("apiKey").orEmpty()
            // Avoid a multi-gigabyte load if the requested port is already in
            // use. The native bind below remains authoritative.
            stage = "Check the loopback port"
            ServerSocket().use {
                it.reuseAddress = true
                it.bind(InetSocketAddress(HOST, port))
            }
            stage = "Load MobiInfer native libraries"
            val lib = applicationInfo.nativeLibraryDir
            Os.setenv("ADSP_LIBRARY_PATH", lib, true)
            Os.setenv("OMP_NUM_THREADS", options.getInt("cpuThreads").toString(), true)
            // Preload dependencies by absolute, distinct APK filename in dependency
            // order. Android then resolves DT_NEEDED by their original SONAMEs.
            for (name in listOf(
                "mobi_omp", "mobi_ggml-base", "mobi_ggml-cpu", "mobi_ggml-hexagon",
                "mobi_ggml-vulkan", "mobi_ggml", "mobi_llama", "mobi_llama-common",
                "mobi_mtmd", "omni", "mobiinfer",
            )) {
                System.load("$lib/lib$name.so")
            }
            stage = "Initialize the Hexagon NPU"
            val runtime = LlamaEngine()
            nativeSetFilesDir(filesDir.absolutePath)
            runtime.nativeSetCacheDir(cacheDir.absolutePath)
            // The pinned runtime links its backends directly. Keep its optional
            // plugin scan away from the separate llama-server's CPU plugins.
            // init preserves our ADSP_LIBRARY_PATH entry for FastRPC.
            runtime.init("$lib/mobiinfer", true, "")
            engine = runtime
            if (runtime.nativeGetActiveBackend() != "NPU_HEXAGON") throw NpuUnavailable()
            runtime.setElasticResizeEnabledNative(true)
            stage = "Prepare the speculative model layout"
            val launch = MobiInferSpeculation.prepare(filesDir, model, speculativeMode, draftPath, draftMax)
            specLaunch = launch
            val loaded = MobiInferOptions.loadWithPreference(cacheDir, kvPrecision) {
                stage = "Load the HQ2 model and tiled experts"
                runtime.load(launch.model.absolutePath, experts.absolutePath, memoryBudgetMb, contextSize)
            }
            if (loaded != 0) {
                stage = "Load the HQ2 model and tiled experts (code $loaded)"
                error(stage)
            }
            stage = "Prepare the NPU inference context"
            check(runtime.prepare() == 0)
            if (runtime.nativeGetActiveBackend() != "NPU_HEXAGON") throw NpuUnavailable()
            stage = "Verify the loaded MobiInfer context"
            val stats = JSONObject(runtime.nativeMoeStats())
            check(stats.getBoolean("ready"))
            val actualContext = stats.getInt("context_size")
            if (actualContext != contextSize && actualContext != (contextSize + 255) / 256 * 256) {
                throw ContextLimit()
            }
            val startupBudgetMb = stats.getInt("startup_budget_mb")
            val kvPaged = stats.getBoolean("kv_paged_active")
            val activeDraftFamily = stats.optString("active_draft_family", "")
            val expectedFamily = MobiInferSpeculation.expectedFamily(speculativeMode, draftMax)
            if (expectedFamily != null &&
                (!stats.has("active_draft_family") || activeDraftFamily != expectedFamily)) {
                throw SpecUnavailable()
            }
            stage = "Bind the loopback API on port $port"
            check(runtime.startLocalApiWithHostNative(HOST, port, key) == port)
            check(runtime.localApiBindHostNative() == HOST)
            stage = "Verify MobiInfer API readiness"
            val modelId = readModelId(port, key)
            Message.obtain(null, READY).apply {
                data = Bundle().apply {
                    putString("modelId", modelId)
                    putInt("port", port)
                    putInt("contextSize", actualContext)
                    putInt("startupBudgetMb", startupBudgetMb)
                    putBoolean("kvPaged", kvPaged)
                    putString("activeDraftFamily", activeDraftFamily)
                }
            }
        } catch (_: BindException) {
            failure(stage, "port_in_use")
        } catch (_: ContextLimit) {
            failure(stage, "context_limit")
        } catch (_: MobiInferOptions.KvSetupFailed) {
            failure("Apply the target KV preference", "kv_setup_failed")
        } catch (_: MobiInferSpeculation.SetupFailed) {
            failure("Prepare the speculative model layout", "spec_setup_failed")
        } catch (_: SpecUnavailable) {
            failure("Verify the active speculative decoder", "spec_unavailable")
        } catch (_: NpuUnavailable) {
            failure(stage, "npu_unavailable")
        } catch (_: Exception) {
            failure(stage, "mobiinfer_failed")
        } catch (_: LinkageError) {
            failure(stage, "native_link_error")
        }
        try {
            receiver.send(reply)
        } catch (_: RemoteException) {
            main.post { terminate() }
        }
    }

    private fun readModelId(port: Int, key: String): String {
        val connection = URL("http://$HOST:$port/v1/models")
            .openConnection(Proxy.NO_PROXY) as HttpURLConnection
        try {
            connection.instanceFollowRedirects = false
            connection.connectTimeout = 5_000
            connection.readTimeout = 10_000
            if (key.isNotEmpty()) connection.setRequestProperty("Authorization", "Bearer $key")
            check(connection.responseCode == HttpURLConnection.HTTP_OK)
            val json = connection.inputStream.bufferedReader().use { it.readText() }
            return JSONObject(json).getJSONArray("data").getJSONObject(0).getString("id")
                .also { check(it.isNotBlank()) }
        } finally {
            connection.disconnect()
        }
    }

    private class ContextLimit : Exception()
    private class NpuUnavailable : Exception()
    private class SpecUnavailable : Exception()

    private fun failure(stage: String, code: String): Message = Message.obtain(null, FAILED).apply {
        data = Bundle().apply {
            putString("code", code)
            putString("error", "MobiInfer failed at stage [$stage]")
        }
    }

    override fun onUnbind(intent: Intent): Boolean {
        terminate()
        return false
    }

    override fun onDestroy() {
        terminate()
        super.onDestroy()
    }

    private fun terminate() {
        if (stopping) return
        stopping = true
        // A crashed or blocked DSP driver must not stall the UI or retain the
        // port. Only exit our dedicated helper, never the UI or another app.
        main.postDelayed({ exitHelper() }, 3_000)
        worker.execute {
            try {
                engine?.stopLocalApiNative()
                engine?.unload()
                engine?.shutdown()
            } finally {
                runCatching { specLaunch?.cleanup() }
                exitHelper()
            }
        }
    }

    private fun exitHelper() {
        if (Application.getProcessName() == "$packageName:mobiinfer") {
            Process.killProcess(Process.myPid())
        }
    }
}
