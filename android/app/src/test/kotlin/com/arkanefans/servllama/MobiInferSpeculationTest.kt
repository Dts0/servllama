package com.arkanefans.servllama

import java.io.File
import java.nio.file.Files
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class MobiInferSpeculationTest {
    @get:Rule val root = TemporaryFolder()
    private val models get() = File(root.root, "models").also { it.mkdirs() }
    private val files get() = File(root.root, "app-files").also { it.mkdirs() }
    private val model get() = File(models, "qwen4-les-hexagon.gguf").also { it.writeText("target") }
    private val bundle get() = File(models, "Qwen4-35B-A3B-DFlashSpine-IQ2.gguf").also { it.writeText("spine") }

    @Test fun defaultOffAndBundledAreIndependentAndDoNotMutateTheBundle() {
        val target = model
        val draft = bundle
        val auto = MobiInferSpeculation.prepare(files,target,"auto","",0)
        assertEquals(target,auto.model)
        assertNull(auto.directory)
        val disabled = MobiInferSpeculation.prepare(files,target,"disabled","",0)
        assertEquals("target",disabled.model.readText())
        assertTrue(Files.isSymbolicLink(disabled.model.toPath()))
        assertEquals("{\"dspark\":false}",File(disabled.model.parentFile,"runtime.json").readText())
        // Simulate process death without explicit cleanup and restart.
        val selected = MobiInferSpeculation.prepare(files,target,"bundledSpine","",6)
        assertFalse(Files.exists(disabled.directory))
        val config = File(selected.model.parentFile,"runtime.json").readText()
        assertTrue(config.contains("\"speculative_type\":\"dspine\""))
        assertTrue(config.contains("\"draft_n_max\":6"))
        assertEquals("spine",File(selected.model.parentFile,draft.name).readText())
        assertEquals("draft-dflashspine",MobiInferSpeculation.expectedFamily("bundledSpine",0))
        selected.cleanup()
        assertEquals("target", target.readText())
        assertEquals("spine", draft.readText())
        assertFalse(File(models,"runtime.json").exists())
    }

    @Test fun externalDraftsMapToTheActualPinnedNativeFamilies() {
        val target = model
        val external = File(root.root,"User draft #1.gguf").also { it.writeText("external") }
        for ((mode,type) in listOf("dflash2" to "dflash","dspark" to "dspark")) {
            val launch = MobiInferSpeculation.prepare(files,target,mode,external.absolutePath,3)
            val config = File(launch.model.parentFile,"runtime.json").readText()
            assertTrue(config.contains("\"speculative_type\":\"$type\""))
            assertFalse(config.contains(external.absolutePath))
            assertEquals("draft-$type", MobiInferSpeculation.expectedFamily(mode,3))
            assertEquals("external",File(launch.model.parentFile,"selected-$mode.gguf").readText())
            launch.cleanup()
            assertTrue(external.isFile)
        }
    }

    @Test fun invalidModeAndFileNeverLeaveAnOverridingConfiguration() {
        val target = model
        assertFalse(MobiInferSpeculation.valid("dspark2","/draft.gguf",3))
        assertFalse(MobiInferSpeculation.valid("dflash2","",3))
        assertFalse(MobiInferSpeculation.valid("dflash2","relative.gguf",3))
        assertFalse(MobiInferSpeculation.valid("bundledSpine","",7))
        val missing = File(root.root,"missing.gguf")
        assertThrows(MobiInferSpeculation.SetupFailed::class.java) {
            MobiInferSpeculation.prepare(files,target,"dflash2",missing.absolutePath,3)
        }
        assertTrue(files.listFiles()!!.isEmpty())
        assertFalse(File(models,"runtime.json").exists())
    }
}
