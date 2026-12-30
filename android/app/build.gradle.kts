import java.util.Properties
import java.security.MessageDigest
import groovy.json.JsonSlurper

// Load release keystore values from android/key.properties when available.
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystorePropertiesFile.inputStream().use(keystoreProperties::load)
}

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val llamaRuntimeManifest = rootProject.file("../assets/bin/llama_server_manifest.json")
val llamaRuntime = JsonSlurper().parse(llamaRuntimeManifest) as Map<*, *>
// The upstream source workflow intentionally emits only {"version": "..."}.
// Do not downgrade an incomplete official manifest to this legacy source route.
val llamaSourceRuntime = llamaRuntime.keys == setOf("version") &&
    (llamaRuntime["version"] as? String)?.isNotBlank() == true
val llamaPatchedCpu = llamaRuntime["distribution"] == "source-cpu"
val llamaPatchedSnapdragon = llamaRuntime["distribution"] == "source-snapdragon"
val llamaPatched = llamaPatchedCpu || llamaPatchedSnapdragon
val llamaHasJni = llamaSourceRuntime || llamaPatchedSnapdragon
val llamaPatchedVersion = "v1.2.0+expert-debug"
val llamaSnapdragonVersion = "$llamaPatchedVersion-snapdragon"
check(llamaPatchedCpu || llamaRuntime["version"] !in setOf(llamaPatchedVersion, "v1.2.0+hot-experts")) {
    "Hot-expert support requires the patched CPU runtime manifest"
}
check(llamaPatchedSnapdragon || llamaRuntime["version"] != llamaSnapdragonVersion) {
    "Accelerated hot-expert builds require the patched Snapdragon runtime manifest"
}
val llamaMinSdk = if (llamaSourceRuntime) 28 else {
    check(llamaPatched || llamaRuntime["distribution"] == null || llamaRuntime["distribution"] == "official") {
        "Unknown llama runtime distribution; use the source workflow or official preparation tool."
    }
    val requiredFields = setOf("schemaVersion", "version", "variant", "source", "artifact",
        "abi", "minSdk", "backends", "externalDependencies", "license", "libraries")
    check(llamaRuntime.keys.containsAll(requiredFields) && llamaRuntime["schemaVersion"] == 1 &&
        listOf("source", "artifact", "license").all { llamaRuntime[it] is Map<*, *> } &&
        llamaRuntime["libraries"] is List<*>) { "Incomplete llama runtime manifest" }
    val variant = llamaRuntime["variant"] as? String
    check(variant == "cpu" || variant == "snapdragon") { "Invalid llama runtime variant" }
    val expectedApi = if (variant == "cpu" || llamaPatchedSnapdragon) 28 else 34
    check((llamaRuntime["minSdk"] as? Number)?.toInt() == expectedApi) {
        "llama runtime minimum SDK does not match its variant"
    }
    expectedApi
}

android {
    namespace = "com.arkanefans.servllama"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = "27.0.12077973"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_11.toString()
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.arkanefans.servllama"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        // Source builds target API 28; optional official Snapdragon binaries target API 34.
        minSdk = maxOf(28, llamaMinSdk)
        targetSdk = 35
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        if (llamaHasJni) {
            externalNativeBuild {
                cmake {
                    arguments += listOf("-DANDROID_STL=c++_static", "-DANDROID_SUPPORT_FLEXIBLE_PAGE_SIZES=ON")
                }
            }
        }
    }

    // Both Snapdragon source builds expose the JNI server ABI. CPU execution
    // still uses the server subprocess even when the bridge is packaged.
    if (llamaHasJni) {
        externalNativeBuild {
            cmake {
                path = file("src/main/cpp/CMakeLists.txt")
                version = "3.22.1"
            }
        }
    }

    packaging {
        jniLibs {
            // CPU executes llama-server; FastRPC reads extracted DSP skels.
            // Both need real files in nativeLibraryDir.
            useLegacyPackaging = true
            // Preserve source-runtime output and optional pinned official bytes unchanged.
            // This also prevents the NDK from stripping Hexagon DSP ELFs.
            keepDebugSymbols += setOf(
                "**/libggml*.so", "**/libllama*.so", "**/libmtmd.so",
                "**/libmobi*.so", "**/libomni.so",
            )
        }
        resources {
            excludes += setOf(
                "META-INF/INDEX.LIST",
                "META-INF/io.netty.versions.properties",
                "META-INF/DEPENDENCIES",
                "META-INF/LICENSE",
                "META-INF/MANIFEST.MF",
            )
        }
    }

    signingConfigs {
        create("release") {
            val storeFilePath = keystoreProperties["storeFile"] as String?
            if (storeFilePath != null) {
                storeFile = file(storeFilePath)
            }
            storePassword = keystoreProperties["storePassword"] as String?
            keyAlias = keystoreProperties["keyAlias"] as String?
            keyPassword = keystoreProperties["keyPassword"] as String?
        }
    }

    buildTypes {
        configureEach {
            // Flutter 3.35 sets build-type ABI defaults, which override the
            // defaultConfig filter. All ServLlama engines require arm64.
            ndk.abiFilters.clear()
            ndk.abiFilters += "arm64-v8a"
        }
        release {
            // Falls back to debug signing until android/key.properties is configured.
            signingConfig = if (keystorePropertiesFile.exists()) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }
}

flutter {
    source = "../.."
}

dependencies {
    testImplementation("junit:junit:4.13.2")
}

val verifySpeechNative by tasks.registering {
    val manifest = rootProject.file("../native/speech/android-arm64-v8a.json")
    val library = file("src/main/jniLibs/arm64-v8a/libservllama_crispasr.so")
    inputs.files(manifest, library)
    doLast {
        check(library.isFile && manifest.isFile) {
            "Build the pinned CrispASR library with tool/build_speech_native.ps1 before packaging."
        }
        val metadata = JsonSlurper().parse(manifest) as Map<*, *>
        val expected = metadata["library"] as Map<*, *>
        val digest = MessageDigest.getInstance("SHA-256")
        library.inputStream().use { stream ->
            val buffer = ByteArray(1024 * 1024)
            while (true) {
                val count = stream.read(buffer)
                if (count < 0) break
                digest.update(buffer, 0, count)
            }
        }
        val actual = digest.digest().joinToString("") { "%02x".format(it.toInt() and 0xff) }
        check(actual == expected["sha256"]) {
            "CrispASR binary and build manifest disagree. Rebuild the pinned speech bundle."
        }
    }
}
tasks.named("preBuild").configure { dependsOn(verifySpeechNative) }

val verifyLlamaNative by tasks.registering {
    val directory = file("src/main/jniLibs/arm64-v8a")
    val preloadPatch = rootProject.file("../patches/llama.cpp/0002-partial-preload.patch")
    val jniPatch = rootProject.file("../patches/llama.cpp/0002-servllama-jni-server.patch")
    val unifiedPatch = rootProject.file("../patches/llama.cpp/0003-unified-snapdragon.patch")
    if (llamaPatched) inputs.file(preloadPatch)
    if (llamaPatchedSnapdragon) inputs.files(jniPatch, unifiedPatch)
    val mobiManifest = rootProject.file("../native/mobiinfer/android-arm64-v8a.json")
    inputs.file(mobiManifest)
    inputs.file(llamaRuntimeManifest)
    inputs.dir(directory)
    doLast {
        val metadata = JsonSlurper().parse(llamaRuntimeManifest) as Map<*, *>
        val core = setOf(
            "libggml.so", "libggml-base.so", "libggml-opencl.so", "libggml-hexagon.so",
            "libllama.so", "libllama-common.so", "libllama-server-impl.so",
            "libllama-server.so", "libmtmd.so",
        )
        val nativeNames = directory.listFiles()?.filter { it.isFile }?.map { it.name }?.toSet()
            ?: emptySet()
        val mobiNames = mutableSetOf<String>()
        if (nativeNames.any { it.startsWith("libmobi") || it == "libomni.so" }) {
            check(llamaPatched) { "MobiInfer requires a patched runtime with non-overlapping DSP names" }
            val mobi = JsonSlurper().parse(mobiManifest) as Map<*, *>
            for (entry in mobi["libraries"] as List<*>) {
                val record = entry as Map<*, *>
                val name = record["name"] as String
                val file = directory.resolve(name)
                val sha = MessageDigest.getInstance("SHA-256")
                file.inputStream().use { stream ->
                    val buffer = ByteArray(1024 * 1024)
                    while (true) {
                        val n = stream.read(buffer)
                        if (n < 0) break
                        sha.update(buffer, 0, n)
                    }
                }
                check(sha.digest().joinToString("") { "%02x".format(it.toInt() and 0xff) } == record["sha256"]) {
                    "$name differs from the pinned MobiInfer runtime"
                }
                mobiNames.add(name)
            }
        }
        val runtimeNames = (nativeNames - mobiNames).filter {
            it.matches(Regex("lib(?:ggml(?:[-.][A-Za-z0-9_.-]+)?|llama(?:-[A-Za-z0-9_.-]+)?|mtmd)\\.so"))
        }.toSet()
        if (llamaSourceRuntime) {
            val required = core + setOf(73, 75, 79, 81).map { "libggml-htp-v$it.so" }
            check(nativeNames.containsAll(required)) { "Missing source-built llama/OpenCL/Hexagon libraries" }
            check(runtimeNames.any { it.startsWith("libggml-cpu-") }) { "Missing source-built CPU variants" }
            check(runtimeNames.all { it in core || it.startsWith("libggml-cpu-") ||
                it.matches(Regex("libggml-htp-v[0-9]+\\.so")) }) {
                "Mixed source/official llama libraries; remove stale runtime files before copying the source bundle."
            }
            runtimeNames.forEach { name ->
                val header = ByteArray(20)
                directory.resolve(name).inputStream().use { check(it.read(header) == header.size) { "Truncated $name" } }
                check(header[0] == 0x7f.toByte() && header[1] == 'E'.code.toByte() &&
                    header[2] == 'L'.code.toByte() && header[3] == 'F'.code.toByte() && header[5] == 1.toByte()) {
                    "Invalid ELF library: $name"
                }
                val machine = (header[18].toInt() and 0xff) or ((header[19].toInt() and 0xff) shl 8)
                check(machine == if (name.startsWith("libggml-htp-")) 164 else 183) { "Wrong ELF ABI: $name" }
            }
        } else {
            val variant = metadata["variant"] as String
            val source = metadata["source"] as? Map<*, *> ?: error("Missing source provenance")
            val artifact = metadata["artifact"] as? Map<*, *> ?: error("Missing artifact provenance")
            val archiveHash = if (variant == "cpu") {
                "a0c7515f835dcc79ee53e67d4153fe90c7737539ef4d77ecacbe7ed3233f8c84"
            } else {
                "dcce19413c25b302410848bd38c3ca2af44839f4fb72933778870e914fdd83af"
            }
            check(metadata["abi"] == "arm64-v8a" && source["tag"] == "v1.2.0" &&
                source["commit"] == "7b923e60af99239b876f33c192b736623ab573cf") {
                "llama runtime source does not match the pinned revision"
            }
            if (llamaPatched) {
                fun patchHash(file: File) = MessageDigest.getInstance("SHA-256").digest(file.readBytes())
                    .joinToString("") { "%02x".format(it.toInt() and 0xff) }
                check(artifact["patch"] == preloadPatch.name && artifact["sha256"] == patchHash(preloadPatch) &&
                    artifact["unmodified"] == false) { "Rebuild the patched llama runtime" }
                if (llamaPatchedSnapdragon) {
                    check(variant == "snapdragon" && metadata["version"] == llamaSnapdragonVersion &&
                        metadata["backends"] == listOf("cpu", "opencl", "hexagon") &&
                        metadata["cpuCapabilities"] == listOf("--preload-mib", "--hot-experts") &&
                        artifact["jniPatchSha256"] == patchHash(jniPatch) &&
                        artifact["unifiedPatchSha256"] == patchHash(unifiedPatch)) {
                        "Rebuild the patched Snapdragon runtime with the JNI and isolated DSP patches"
                    }
                } else {
                    check(variant == "cpu" && metadata["version"] == llamaPatchedVersion) {
                        "Rebuild the patched llama CPU runtime"
                    }
                }
            } else {
                check(metadata["version"] == "v1.2.0" && source["buildTag"] == "b13368" &&
                    artifact["sha256"] == archiveHash && artifact["unmodified"] == true) {
                    "Official llama runtime provenance does not match the pinned release"
                }
            }
            val cpuVariants = listOf("8.0_1", "8.2_1", "8.2_2", "8.6_1", "9.0_1", "9.2_1", "9.2_2")
                .map { "libggml-cpu-android_armv$it.so" }
            val htpVersions = setOf(73, 75, 79, 81, 85)
            val common = if (llamaPatched) core else core + "libggml-rpc.so"
            val required = when {
                variant == "cpu" -> common - setOf("libggml-opencl.so", "libggml-hexagon.so") + cpuVariants
                // MobiInfer keeps the original DSP filenames. The standard
                // loader uses the std prefix even when MobiInfer is absent.
                llamaPatchedSnapdragon -> common + cpuVariants +
                    htpVersions.map { "libggml-htp-std-v$it.so" }
                else -> common + "libggml-cpu.so" + htpVersions.map { "libggml-htp-v$it.so" }
            }
            val libraries = metadata["libraries"] as? List<*> ?: error("Missing native hashes")
            val records = libraries.map { it as? Map<*, *> ?: error("Invalid native record") }
            check(records.map { it["name"] }.toSet() == required && records.size == required.size &&
                runtimeNames == required) { "Missing or mixed llama runtime libraries" }
            records.forEach { record ->
                val name = record["name"] as String
                val library = directory.resolve(name)
                val digest = MessageDigest.getInstance("SHA-256")
                library.inputStream().use { stream ->
                    val buffer = ByteArray(1024 * 1024)
                    while (true) {
                        val count = stream.read(buffer)
                        if (count < 0) break
                        digest.update(buffer, 0, count)
                    }
                }
                val actual = digest.digest().joinToString("") { "%02x".format(it.toInt() and 0xff) }
                check(actual == record["sha256"] && library.length() == (record["bytes"] as? Number)?.toLong()) {
                    "$name differs from the runtime manifest."
                }
            }
        }
    }
}
tasks.named("preBuild").configure { dependsOn(verifyLlamaNative) }
