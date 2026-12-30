# llama.cpp Android runtimes

The upstream source-build workflow remains the default. Its version-only
`assets/bin/llama_server_manifest.json` is supported directly by app packaging
and APK verification. Official prebuilts are a separate opt-in route below.
Source builds retain Android API 28 and CPU/OpenCL/Hexagon; the optional official
Snapdragon archive instead requires API 34. Do not apply that API 34 requirement
to the source-build route. API 28 is a build target, not a guarantee of device
compatibility: source OpenCL/Hexagon builds still need the relevant Qualcomm
vendor libraries and supported hardware.

## Default: source build (OpenCL + Hexagon)

Default workflow source: **llama.cpp v1.2.0**. The bundled app version remains defined by `assets/bin/llama_server_manifest.json`; changing the workflow does not replace its native binaries.

- Preset: `CMakeUserPresets.servllama.json`. Copy it to the llama.cpp root as `CMakeUserPresets.json`.
- Optional patch: `0001-hexagon-skip-unsupported-devices.patch` (written for v0.4.1)
- Image: `ghcr.io/snapdragon-toolchain/arm64-android:v0.8`
- Build script: `build_snapdragon_android.sh`

The optional patch stops llama.cpp v0.4.1 from registering a dummy `HTP0` on SoCs below Hexagon v73, such as Snapdragon 8 Gen 1. It is disabled by default for newer upstream releases, not automatically rewritten or silently skipped if selected.

`libggml-htp-v*.so` are Hexagon ELF files. Do not strip them with the Android NDK `llvm-strip`.

Image v0.8 provides Android NDK r29, Hexagon SDK 6.7.0.0 and Hexagon Tools 21.0.04. It does not set `OPENCL_SDK_ROOT`; OpenCL headers and `libOpenCL.so` come from the NDK sysroot. `HEXAGON_SDK_ROOT` and `HEXAGON_TOOLS_ROOT` are set in the image.

Upstream enabled Hexagon v85 and switched from `toolv19` to `toolv21` in [#30854](https://github.com/ggml-org/llama.cpp/pull/30854), together with image v0.8. Using image v0.7 (SDK 6.6 / Tools 19) with that newer source can compile a target named v85 with v68 flags and fail on missing HVX intrinsics such as `Q6_Vw_equals_Vsf`. Keep the source and toolchain compatible; do not disable compiler errors or force a different DSP architecture to work around this.

The image follows upstream's [Snapdragon CI](https://github.com/ggml-org/llama.cpp/blob/master/.github/workflows/build-and-test-snapdragon.yml) and [release workflow](https://github.com/ggml-org/llama.cpp/blob/master/.github/workflows/release.yml). Upstream publishes Android Snapdragon archives with CPU, OpenCL and Hexagon support. ServLlama still builds its own bundle: its preset retains Android API 28 and runtime-selected CPU variants instead of upstream's global ARMv8.7 flags, and the build script uses static libc++ and 16 KiB Android ELF alignment.

### GitHub Actions

`.github/workflows/build-llama-server-android.yml` is the release build. Run it manually with the desired tag; the default is `v1.2.0` with **Hexagon patch** unchecked.

The job checks out that tag, optionally applies the patch, and builds in the Snapdragon image. It uploads `llama-server-<tag>-android-arm64-v8a.tar.gz`. Copy both `android/app/src/main/jniLibs/arm64-v8a/` and `assets/bin/llama_server_manifest.json` from the archive over the app tree. The bundled manifest version is `<tag>` without the patch, or `<tag>+hexagon-skip-unsupported` with it. `BUILD_INFO.json` records the source revision, image/digest, SDK paths and patch name (or `null`).

If **Hexagon patch** is selected but does not apply, the job fails. Leave it unchecked for v1.2.0 or another source version that does not match the v0.4.1 patch. Older tags may also require the toolchain documented by that tag's upstream build guide.

Packaging verifies every `build_htp_skel(vNN)` target declared by the selected source, so newer releases must include v85 while older releases need not. `tool/verify_android_bundle.py` checks all `libggml-htp-*.so` as Hexagon ELF files and verifies they remain byte-identical to the JNI originals; new DSP versions are not mistaken for Android AArch64 libraries.

### Local build

```bash
git clone https://github.com/ggml-org/llama.cpp.git ~/src/llama.cpp
cd ~/src/llama.cpp
git checkout v1.2.0
cp /path/to/patches/llama.cpp/CMakeUserPresets.servllama.json CMakeUserPresets.json

docker run --rm -u "$(id -u):$(id -g)" \
  --platform linux/amd64 \
  -e HOME=/tmp \
  -e DEST_JNI=/workspace/dist/arm64-v8a \
  --volume "$HOME/src/llama.cpp":/workspace \
  --volume /path/to/patches/llama.cpp:/opt/servllama-patches:ro \
  ghcr.io/snapdragon-toolchain/arm64-android:v0.8 \
  bash /opt/servllama-patches/build_snapdragon_android.sh /workspace
```

The script enables CPU variants, OpenCL, and Hexagon, builds llama-server and the HTP skels, strips Android ELF files, and copies the JNI whitelist to `DEST_JNI`.

### App behavior

The Flutter app runs `libllama-server.so --list-devices` with the same `LD_LIBRARY_PATH` and `ADSP_LIBRARY_PATH` as a normal start. Settings expose CPU and Hexagon. Hexagon takes a configurable offload layer count. OpenCL is still packaged, but it is hidden because Adreno results are not reliable yet. If the saved accelerator is unavailable, startup falls back to CPU.

When changing between source and official runtimes, start from a clean set of
llama-owned JNI files (libggml*, libllama*, libmtmd); preserve MNN, speech and
other app libraries. Copy the source archive JNI directory together with its
version-only manifest. Mixed source/official runtime sets are rejected.
Source APK verification compares runtime bytes with the supplied source-build
JNI files; it does not claim that custom builds are official release artifacts.

### Qwen4-35B-A3B and disk-backed embeddings

Use a fresh v1.2.0 runtime with a compatible GGUF of
[Qwen4-35B-A3B](https://huggingface.co/Qwen/Qwen4-35B-A3B). Replace any older
local JNI files along with their manifest before building an APK. Editing the
manifest alone leaves the old tokenizer and model loader installed.
The upstream [converter](https://github.com/ggml-org/llama.cpp/blob/v1.2.0/conversion/qwen4exp.py)
maps `Qwen4MoeForConditionalGeneration` to the GGUF architecture `qwen4exp`.
The [loader](https://github.com/ggml-org/llama.cpp/blob/v1.2.0/src/models/qwen4exp.cpp)
recognizes the 40-layer 35B-A3B model and the
[tokenizer](https://github.com/ggml-org/llama.cpp/blob/v1.2.0/src/llama-vocab.cpp)
handles the `qwen4` pre-tokenizer. The earlier v0.8.0 runtime already knew
`qwen4exp` but lacked this tokenizer.

For on-demand reads, [llama-server](https://github.com/ggml-org/llama.cpp/blob/v1.2.0/tools/server/README.md)
accepts `--load-mode mmap --lazy-mode on`. Qwen4 marks the per-layer embedding
table for lazy reads. The server reads rows from the GGUF on its existing
storage, which may be an SSD or the device's internal flash. Automatic mode
only enables lazy reads for eligible tensors larger than 4 GiB. This setting
does not move all MoE experts or KV cache to disk. The device still needs RAM
for inference, and storage latency can limit generation speed. Confirm a real
model load and generation on the target device before judging compatibility
or performance.

With **All main weights** selected, the experimental preload switch uses
`--load-mode none --lazy-mode on --override-tensor per_layer_token_embd=CPU`.
The [loader](https://github.com/ggml-org/llama.cpp/blob/v1.2.0/src/llama-model-loader.cpp)
can map lazy tensors independently. On CPU the main weights occupy an allocated
buffer while the Qwen4 n-gram table remains file-backed. This does not require
`mlock` and cannot prevent Android from swapping or killing the process.

## Partial weight preloading

On Linux with `ANDROID_HOME` set, install NDK 27.0.12077973 and SDK CMake
3.22.1. Run `python tool/build_llama_cpu.py --jobs 4` before building the APK.
This downloads commit `7b923e60af99239b876f33c192b736623ab573cf`, applies
[`0002-partial-preload.patch`](0002-partial-preload.patch), and installs the
ARM64 CPU server and its libraries, license and manifest together. Keep the set
together because the patch changes the model parameter structure. The manifest
identifies this as `v1.2.0+expert-debug` and records the patch hash. This
local HTTP build omits RPC, TLS and the embedded upstream web app.

For a 5 GiB budget, use `--device none --load-mode mmap --preload-mib 5120
--lazy-mode on --override-tensor per_layer_token_embd=CPU`. The app exposes
512 to 24576 MiB in 512 MiB steps. Omitting the flag or passing zero disables
partial allocation. The patched server advertises support on `--list-devices`.
On stock builds, a saved partial budget falls back to mmap with lazy n-grams.
Existing full preload and normal mmap paths are unchanged.

The loader skips whole-file prefetch and CPU repacking in this mode. It reserves
one aligned CPU buffer for dense and shared weights, then routed experts,
then a standalone input embedding if it fits. Lazy tensors have a separate
context outside this budget. Qwen4 can still prefetch n-gram rows by token ID.

### Hot experts

The app adds `--hot-experts` by default for partial CPU preload when the server
advertises support. With no usable history, loading uses whole tensors as before.
After warmup the CPU down projection counts each selected expert once per
routed token, including prompt batches. The server checkpoints after the first
batch, periodically during decoding and when idle. Usage is cumulative.
The local `<first-shard>.experts.bin` contains the shape, shard identity digest,
checksum and per-layer counters. It contains no prompts or generated text.
For shard names over 236 bytes, a short hash replaces the name in the cache filename.
Missing, damaged or mismatched profiles fall back to static selection. An
unwritable directory prevents persistence but inference can continue.

On reload, contiguous CPU banks are ranked by the count of each (layer, expert)
pair, with stable ties in layer and expert order. The budget includes alignment
and all projections of each selected expert (down plus gate/up or fused gate-up).
The CPU kernel uses the preloaded slices directly. Other slices stay mapped.
The selection stays fixed until the next load. Disable the option and reload
to keep the stored history without reading or updating it.

To verify on a CPU host, apply the patch to the pinned checkout, build the
`llama-server` target and load the first Qwen4 GGUF shard with the flags above
and `--log-verbosity 5`. Check the `preload budget` line for the selected MiB,
the `CPU` and `CPU_Mapped` buffers, and `per_layer_token_embd.weight ... lazy
read enabled`. With `--hot-experts`, generate a short response, wait for
`hot experts: saved usage` and reload the same files. Check `hot experts: selected`
for historical routing coverage and the selected expert count. Repeat with a
different budget.
The anonymous weight allocation should change while the n-gram table stays
mapped. Total RSS also includes mapped pages and inference buffers.

### DEBUG route diagnostics

With partial preloading and hot experts enabled, the app's Debug setting uses
`--log-verbosity 5 --log-jsonl`. The app reads complete records and keeps only
`hot experts:` messages from the native debug stream. Other raw native debug
records can contain prompts or tokens. Avoid sharing unfiltered CLI output.
The existing startup and historical coverage messages keep their original level.

- `preload layer=` reports complete preloaded experts and aligned MiB per layer.
  On a cold profile, `whole_banks` can indicate partial coverage. A hit requires
  every projection, either via complete banks or preloaded slices.
- `slot=… request=… decode=1-32` gives counts, mmap fallbacks, the hit rate
  and wall-clock throughput for each 32 processed decode rows. A partial final
  window is emitted at release. A fallback can be a page cache hit.
- `summary` splits prompt and decode using the batch's per-token phase flag.
  `compare` includes the first 32 decode rows, all rows after 32 and the rolling
  last 32. Short requests use the available rows and show `n/a` for empty sets.
  `lowest` and `layer=` break down the results by layer. Fractions are actual
  hits / routed choices, summed before computing percentages.
- Each row is matched to the server's original batch index after physical batch
  splitting. Only executed down-projection choices count. Cached prompt rows,
  masked experts and rows omitted by output cropping contribute no routes.
  The first sampled token normally comes from the prompt logits. Decode counts
  evaluated rows, which may include candidate rows with speculative decoding.

To check this on Qwen4 with one slot, generate at least 66 tokens. The 1–32,
33–64 and remaining window counts should sum to the decode total. Each complete
decode row normally has 40 layers × 8 choices. Repeat with native verbosity 4
and verify the new diagnostics are absent.

## Optional official llama.cpp v1.2.0 prebuilts

This opt-in route uses **unmodified official llama.cpp v1.2.0** artifacts.
Run the preparation command explicitly to switch from the default source route. The [v1.2.0 release](https://github.com/ggml-org/llama.cpp/releases/tag/v1.2.0)
links its binaries through [b13368](https://github.com/ggml-org/llama.cpp/releases/tag/b13368).
Both tags resolve to commit `7b923e60af99239b876f33c192b736623ab573cf`
(`v1.2.0` is an annotated tag; compare its peeled commit).

### Runtime variants

| Variant | Minimum Android | Packaged llama backends | Device requirement |
|---|---|---|---|
| `cpu` (default) | Android 9 / API 28 | CPU variants and upstream RPC backend | ARM64; includes the ARMv8.0 baseline |
| `snapdragon` | Android 14 / API 34 | CPU, OpenCL, Hexagon and upstream RPC backend | Compatible Qualcomm device with accessible vendor OpenCL/FastRPC libraries |

These are ARM64 APKs, not universal-ABI APKs. The runtime does not contain Vulkan.
MNN is a separate engine and its existing backend capabilities are unchanged.
The app's existing device probe/fallback remains in place: CPU-only builds have
no Hexagon accelerator. The app rejects the official v1.2.0 placeholder `HTP0`
when probe diagnostics say the DSP is below v73 or the architecture query failed;
this app-side guard replaces the old source patch without changing official bytes.
The guard and CPU fallback are covered by parser fixtures, not real-device NPU tests.
OpenCL remains hidden in the current UI. An unavailable
saved accelerator falls back to CPU, but that **cannot** rescue a Snapdragon
binary that cannot link its mandatory `libOpenCL.so` vendor dependency. Use the
CPU variant on non-Qualcomm devices and for general compatibility.

The minimum SDK values above were checked in the downloaded ELF Android notes:
CPU API 28 and Snapdragon API 34, both built upstream with NDK r29 (14206865).
The Gradle manifest minimum SDK follows the selected runtime, so Snapdragon APKs
cannot install on unsupported Android 9–13. All packaged AArch64 LOAD segments
are 16 KiB aligned. Hexagon DSP files use their upstream DSP alignment, not the
Android host page-size rule; v73, v75, v79, v81 and v85 are included.

### Download and prepare

Download the desired archive from the official release (no third-party mirror):

```bash
# General ARM64 CPU runtime (default).
curl -fL https://github.com/ggml-org/llama.cpp/releases/download/b13368/llama-b13368-bin-android-arm64.tar.gz \
  -o /tmp/llama-b13368-bin-android-arm64.tar.gz
python3 tool/prepare_llama_runtime.py /tmp/llama-b13368-bin-android-arm64.tar.gz --variant cpu

# Or the Qualcomm-specific runtime. This replaces ONLY llama-owned JNI files.
curl -fL https://github.com/ggml-org/llama.cpp/releases/download/b13368/llama-b13368-bin-android-arm64-snapdragon.tar.gz \
  -o /tmp/llama-b13368-bin-android-arm64-snapdragon.tar.gz
python3 tool/prepare_llama_runtime.py /tmp/llama-b13368-bin-android-arm64-snapdragon.tar.gz --variant snapdragon
```

The script verifies the pinned archive SHA-256 **before writing**:

- CPU: `a0c7515f835dcc79ee53e67d4153fe90c7737539ef4d77ecacbe7ed3233f8c84`
- Snapdragon: `dcce19413c25b302410848bd38c3ca2af44839f4fb72933778870e914fdd83af`

Only allowlisted regular files are read from the archive; native code is never
executed by the installer. The server is renamed to `libllama-server.so` for
Android's native-library packaging, **without changing its bytes**. Unused
command-line tools are omitted. The script checks ELF architecture, alignment
and runtime dependency closure, removes stale llama files when switching
variants, preserves unrelated app/speech/MNN libraries, and writes provenance
and per-file hashes to `assets/bin/llama_server_manifest.json`. The upstream MIT
license is bundled as `assets/licenses/llama-cpp-native.txt`.

Gradle verifies the source native hashes before packaging and skips stripping
these official files. Do not manually strip, patch, or mix binaries from the
two variants. No legacy Hexagon source patch is applied to either official
v1.2.0 archive.

### Build and verify

Prepare the existing speech/MNN prerequisites separately, then use the pinned
Flutter 3.35.2 toolchain:

```bash
flutter pub get
flutter analyze --no-pub
flutter test --no-pub
python3 -m unittest discover -s tool -p test_prepare_llama_runtime.py -v
flutter build apk --release --target-platform android-arm64
python3 tool/verify_android_bundle.py build/app/outputs/flutter-apk/app-release.apk
```

Copy the APK **and its runtime manifest** before switching variants and building
again. Use descriptive names such as `servllama-v1.2.0-cpu-arm64.apk` and
`servllama-v1.2.0-snapdragon-arm64.apk`; the app identifier is shared, so they
replace one another rather than install side by side. To audit a previously
saved variant, supply `--llama-manifest PATH` and, for unchanged DSP source
checks, `--jni-dir PATH` containing that variant's original JNI files.

The APK audit checks the embedded manifest/license, exact upstream native
hashes, conditional backend requirements, runtime dependency closure, ARM64
architecture, host alignment, speech manifest hash and unchanged DSP kernels.
APK signing and Android manifest version/minSdk should also be checked with
`apksigner`/`aapt`. A packaging pass does not establish device execution,
Qualcomm driver compatibility, model inference or performance. The upstream
native files have not been rebuilt or claimed to be hardware-qualified here.

