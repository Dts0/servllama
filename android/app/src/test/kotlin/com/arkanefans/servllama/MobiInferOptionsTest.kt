package com.arkanefans.servllama

import java.io.File
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class MobiInferOptionsTest {
    @get:Rule val root = TemporaryFolder()
    private val cache get() = File(root.root, "cache")
    private val pref get() = File(cache, "kv_cache_type.pref")

    @Test fun rejectsSilentOverridesAndChecksTheNativeRamThreshold() {
        assertTrue(MobiInferOptions.valid(512, 3800, "auto"))
        assertTrue(MobiInferOptions.valid(32768, 10200, "f16"))
        assertTrue(MobiInferOptions.valid(262144, 7400, "tq4_0"))
        assertFalse(MobiInferOptions.valid(32769, 7400, "f16"))
        assertFalse(MobiInferOptions.valid(8192, 7400, "q4_0"))
        assertFalse(MobiInferOptions.valid(511, 7400, "auto"))
        assertFalse(MobiInferOptions.valid(262145, 7400, "q8_0"))
        assertFalse(MobiInferOptions.valid(4096, 3700, "auto"))
        assertFalse(MobiInferOptions.valid(4096, 10300, "auto"))
        assertFalse(MobiInferOptions.valid(4096, 7450, "auto"))
        assertTrue(MobiInferOptions.fitsDevice(131072, 8_000_000_000))
        assertFalse(MobiInferOptions.fitsDevice(131584, 10_999_999_999))
        assertTrue(MobiInferOptions.fitsDevice(262144, 11_000_000_000))
    }

    @Test fun eachLoadReconstructsExactlyOnePreferenceAndAutoClearsStaleData() {
        for (precision in listOf("f16", "q8_0", "tq4_0", "auto")) {
            cache.mkdirs()
            pref.writeText("previous")
            val result = MobiInferOptions.loadWithPreference(cache, precision) {
                if (precision == "auto") assertFalse(pref.exists())
                else assertEquals(precision, pref.readText())
                42
            }
            assertEquals(42, result)
            assertTrue(cache.listFiles()!!.isEmpty())
            assertTrue(cache.delete())
        }
    }

    @Test fun cacheFailureAndUnknownPrecisionNeverCallNativeLoad() {
        cache.writeText("not a directory")
        for (precision in listOf("auto", "q8_0")) {
            assertThrows(MobiInferOptions.KvSetupFailed::class.java) {
                MobiInferOptions.loadWithPreference(cache, precision) { error("unexpected load") }
            }
        }
        assertThrows(IllegalArgumentException::class.java) {
            MobiInferOptions.loadWithPreference(cache, "q4_0") { error("unexpected load") }
        }
    }

    @Test fun evictionOrReplacementDuringLoadCannotBecomeAnUnnoticedFallback() {
        assertThrows(MobiInferOptions.KvSetupFailed::class.java) {
            MobiInferOptions.loadWithPreference(cache, "f16") { pref.delete(); 0 }
        }
        assertThrows(MobiInferOptions.KvSetupFailed::class.java) {
            MobiInferOptions.loadWithPreference(cache, "q8_0") { pref.writeText("auto"); 0 }
        }
        assertFalse(pref.exists())
    }

    @Test fun nativeFailureIsNotMisreportedAsAnIoError() {
        assertThrows(IllegalStateException::class.java) {
            MobiInferOptions.loadWithPreference(cache, "tq4_0") { error("failed load") }
        }
        assertFalse(pref.exists())
    }
}
