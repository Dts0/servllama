package com.mobiinfer.demo

// JNI ABI of IPADS-SAI/Mobiinfer-Android v0.5.15. The top-level function is
// exported for LlamaEngineKt. The remaining methods are instance methods.
// Keep these names in sync with the runtime pinned in the APK build.
external fun nativeSetFilesDir(filesDir: String)

class LlamaEngine {
    external fun nativeSetCacheDir(cacheDir: String)
    external fun init(nativeLibDir: String, allowHtp: Boolean, probePath: String)
    external fun nativeGetActiveBackend(): String
    external fun setElasticResizeEnabledNative(enabled: Boolean)
    external fun load(modelPath: String, expertsPath: String, memoryBudgetMb: Int, contextSize: Int): Int
    external fun prepare(): Int
    external fun nativeMoeStats(): String
    external fun startLocalApiWithHostNative(host: String, port: Int, key: String): Int
    external fun localApiBindHostNative(): String
    external fun stopLocalApiNative()
    external fun unload()
    external fun shutdown()
}
