package com.arkanefans.servllama

import java.io.File
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.StandardCopyOption

/** Options for the single pinned Qwen4 HQ2 MoE bundle on SM8850, not dense GGUF. */
internal object MobiInferOptions {
    private val precisions = setOf("auto", "f16", "q8_0", "tq4_0")

    fun valid(context: Int, budgetMb: Int, precision: String): Boolean =
        context in 512..262144 && budgetMb in 3800..10200 && budgetMb % 100 == 0 &&
            precision in precisions && (precision != "f16" || context <= 32768)

    // Matches v0.5.15 moe_clamp_context_size, intersected with the app's 256K limit.
    fun fitsDevice(context: Int, ramBytes: Long): Boolean =
        context <= 131072 || ramBytes >= 11_000_000_000L

    class KvSetupFailed : Exception()

    private inline fun <T> preferenceIO(block: () -> T): T = try {
        block()
    } catch (_: Exception) {
        throw KvSetupFailed()
    }

    /**
     * The constructor of v0.5.15 MoeRuntime reads this file synchronously in
     * load(). Always regenerate it from the launch snapshot. A prior process
     * may have been killed, and the OS can also evict the cache between runs.
     * Keep the verified model directory (including runtime.json) untouched.
     */
    fun loadWithPreference(cacheDir: File, precision: String, load: () -> Int): Int {
        require(precision in precisions)
        val dir = cacheDir.toPath()
        val pref = dir.resolve("kv_cache_type.pref")
        val bytes = precision.toByteArray(Charsets.US_ASCII)
        preferenceIO {
            Files.createDirectories(dir)
            check(!Files.exists(pref, LinkOption.NOFOLLOW_LINKS) ||
                Files.isRegularFile(pref, LinkOption.NOFOLLOW_LINKS))
            if (precision == "auto") {
                Files.deleteIfExists(pref)
            } else {
                val temp = Files.createTempFile(dir, "kv_cache_type.", ".tmp")
                try {
                    Files.write(temp, bytes)
                    Files.move(temp, pref, StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
                } finally {
                    Files.deleteIfExists(temp)
                }
            }
        }

        try {
            val status = load()
            preferenceIO {
                // Missing/unreadable preferences silently become Auto upstream.
                if (precision == "auto") {
                    check(Files.notExists(pref, LinkOption.NOFOLLOW_LINKS))
                } else {
                    check(Files.size(pref) == bytes.size.toLong() &&
                        Files.readAllBytes(pref).contentEquals(bytes))
                }
            }
            return status
        } finally {
            if (precision != "auto") preferenceIO { Files.deleteIfExists(pref) }
        }
    }
}
