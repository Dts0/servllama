package com.arkanefans.servllama

import java.io.File
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.Path
import java.util.Comparator

/**
 * v0.5.15 reads runtime.json beside the supplied model path during load().
 * Keep the checksum-pinned HQ2 package immutable: stage a separate private
 * directory containing only links to the verified target and selected draft.
 * This also makes next-start cleanup after a killed helper deterministic.
 */
internal object MobiInferSpeculation {
    private const val PREFIX = "servllama-mobiinfer-launch-"
    private const val BUNDLED = "Qwen4-35B-A3B-DFlashSpine-IQ2.gguf"
    private val modes = setOf("auto", "disabled", "bundledSpine", "dflash2", "dspark")
    fun usesExternalDraft(mode: String) = mode == "dflash2" || mode == "dspark"

    fun valid(mode: String, draftPath: String, max: Int): Boolean =
        mode in modes && max in 0..6 &&
            (if (usesExternalDraft(mode)) {
                draftPath.isNotBlank() && File(draftPath).isAbsolute &&
                    draftPath.endsWith(".gguf", ignoreCase = true) &&
                    !draftPath.any { it.isISOControl() }
            } else draftPath.isEmpty())

    fun expectedFamily(mode: String, max: Int): String? = when (mode) {
        "auto" -> if (max > 0) "draft-dflashspine" else null
        "disabled" -> ""
        "bundledSpine" -> "draft-dflashspine"
        "dflash2" -> "draft-dflash"
        "dspark" -> "draft-dspark"
        else -> throw IllegalArgumentException()
    }

    class SetupFailed : Exception()
    data class Launch(val model: File, val directory: Path? = null) {
        fun cleanup() {
            directory?.let { deleteStage(it) }
        }
    }

    private fun deleteStage(path: Path) {
        // Files.walk does not follow symbolic links by default. A draft/target
        // link is removed, never its payload or the original model directory.
        if (!Files.isDirectory(path, LinkOption.NOFOLLOW_LINKS)) return
        Files.walk(path).use { files ->
            files.sorted(Comparator.reverseOrder()).forEach { Files.delete(it) }
        }
    }

    fun prepare(filesDir: File, model: File, mode: String, draftPath: String, max: Int): Launch {
        require(valid(mode, draftPath, max))
        var stage: Path? = null
        try {
            // Only clean this app-private helper's stale launch directories;
            // never traverse a symlink or delete a user-selected model file.
            Files.newDirectoryStream(filesDir.toPath(), PREFIX + "*").use { dirs ->
                dirs.forEach { deleteStage(it) }
            }
            check(model.isFile && model.canRead())
            check(!File(model.parentFile, "runtime.json").exists())
            if (mode == "auto" && max == 0) return Launch(model)

            val dir = Files.createTempDirectory(filesDir.toPath(), PREFIX)
            stage = dir
            val target = dir.resolve(model.name)
            Files.createSymbolicLink(target, model.canonicalFile.toPath())
            val config = if (mode == "disabled") {
                "{\"dspark\":false}"
            } else {
                // Android's pinned library dispatches DFlash2 through
                // speculative_type=dflash, with the selector in the draft GGUF.
                val (name, type, source) = when (mode) {
                    "auto", "bundledSpine" -> Triple(BUNDLED, "dspine", File(model.parentFile, BUNDLED))
                    "dflash2" -> Triple("selected-dflash2.gguf", "dflash", File(draftPath))
                    "dspark" -> Triple("selected-dspark.gguf", "dspark", File(draftPath))
                    else -> error("invalid mode")
                }
                val resolved = source.canonicalFile
                check(resolved.isFile && resolved.canRead() && resolved != model.canonicalFile)
                Files.createSymbolicLink(dir.resolve(name), resolved.toPath())
                val depth = if (max > 0) ",\"draft_n_max\":$max" else ""
                "{\"dspark\":true,\"speculative_type\":\"$type\",\"draft\":\"$name\"$depth}"
            }
            val configPath = dir.resolve("runtime.json")
            Files.write(configPath, config.toByteArray(Charsets.UTF_8))
            check(String(Files.readAllBytes(configPath), Charsets.UTF_8) == config)
            return Launch(target.toFile(), dir)
        } catch (_: Exception) {
            stage?.let { runCatching { deleteStage(it) } }
            throw SetupFailed()
        }
    }
}
