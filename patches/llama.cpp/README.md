# llama.cpp Android 原生构建

本目录维护 JNI 补丁、桥接头文件和原生构建脚本。`0002-servllama-jni-server.patch` 为 `llama-server` 暴露生命周期、设备探测和日志回调接口；Android JNI 桥接库由 Gradle 编译，在私有 Service 进程内运行，设计见 [llama-jni-backends.md](../../docs/engineering/llama-jni-backends.md)。

当前 JNI 补丁和手动 JNI 工作流默认源码版本为 `v1.2.0`。此路径使用所选源码，直接检查补丁是否可应用，不依赖原生构建记录或文件哈希。在此路径中，`assets/bin/llama_server_manifest.json` 只保存应用显示用的版本号。

补丁沿用上游在模型加载前安装关闭回调、推理队列保留停止状态的实现，仅接入 JNI 的运行控制和日志。CPU 的信号线程仍由上游管理；JNI 不安装进程信号处理器。

## 选择构建路径

| 目标 | 准备命令或工作流 | 探测和执行 |
|---|---|---|
| `dev_gui` 测试 APK | `python tool/build_llama_snapdragon.py --jobs 4`，再运行 `python tool/prepare_mobiinfer.py` | CPU 子进程、OpenCL 和 Hexagon 的 `:llama` JNI 服务、独立的 `:mobiinfer` 服务 |
| 仅 CPU 补丁包 | `python tool/build_llama_cpu.py --jobs 4` | 子进程探测和执行 |
| Snapdragon JNI 源码包 | `.github/workflows/build-llama-server-android.yml` | 在 `:llama` 中探测，CPU 通过子进程执行，硬件加速经 JNI |
| 官方预编译包 | `tool/prepare_llama_runtime.py` | 通过子进程探测和执行 |

## dev_gui 测试包

在 Linux x86_64 上准备 Docker、Git 和 Python 3。构建脚本检出固定的 llama.cpp v1.2.0 源码，在主机应用补丁，用锁定摘要的 Snapdragon Toolchain v0.8 容器离线编译。原生构建仅挂载临时源码目录。语音依赖和完整打包流程见 [CI 工作流](../../.github/workflows/ci.yml)。

- `0002-servllama-jni-server.patch` 提供 JNI 服务接口，`0002-partial-preload.patch` 保留部分权重预加载和热门专家统计。一起编译可保持模型参数布局一致。CPU 子进程设置 `SERVLLAMA_CPU_ONLY=1`，跳过厂商驱动加载。
- `0003-unified-snapdragon.patch` 将标准版 DSP 文件及其加载路径改为 `libggml-htp-std-v*.so`，保留 [MobiInfer 的 16 个原始运行库](../../native/mobiinfer/README.md)。标准版包含 v73、v75、v79、v81 和 v85。无法确认支持的 DSP 时跳过 Hexagon 探测结果。
- Gradle 为 `source-snapdragon` 和只有版本号的 JNI 源码包编译桥接库。测试包清单记录补丁哈希、工具链、CPU 功能及 21 个文件的摘要。测试包和仅 CPU 补丁包可与 MobiInfer 共存，其他来源需使用独立构建目录。
- 打包后执行 `python tool/verify_android_bundle.py <apk> --require-mobiinfer`，验证 JNI 导出、两套 DSP 库、预加载功能、依赖和架构。硬件支持情况仍需真机检查。

## JNI 源码包的 CI 构建与导入

触发 `.github/workflows/build-llama-server-android.yml`，填写 `llama_cpp_tag`（支持 tag、branch 或 commit）。CI 构建该源码的 Web UI，在 Snapdragon 工具链镜像中应用 JNI 补丁，并编译 CPU、OpenCL、Hexagon 和 DSP skel。

归档包含原生库、版本号、上游许可证，以及 `build-manifest.json`。该清单仅作 CI 构建记录，包含版本、源码 commit、工具链、构建时间和库文件列表及大小，不参与校验，也不复制到代码库。覆盖到仓库中的以下路径即可：

- `android/app/src/main/jniLibs/arm64-v8a/`
- `assets/bin/llama_server_manifest.json`

## 本地 JNI 构建

准备源码并构建其 Web UI：

```powershell
git clone https://github.com/ggml-org/llama.cpp.git native-cache/llama.cpp
git -C native-cache/llama.cpp checkout v1.2.0
python tool/build_llama_ui.py
```

只重建主机库时，先准备与源码兼容的 OpenCL、Hexagon 和 DSP 库到 `jniLibs`，再在 Linux 或 WSL 中执行：

```bash
export ANDROID_NDK_ROOT=/path/to/android-ndk-r27d
export BUILD_JOBS=3
bash /path/to/servllama/patches/llama.cpp/build_jni_host_android.sh /path/to/servllama/native-cache/llama.cpp /path/to/servllama/android/app/src/main/jniLibs/arm64-v8a /path/to/native-build
```

全量构建使用 `build_snapdragon_android.sh`：拷贝 `CMakeUserPresets.servllama.json` 为源码目录下的 `CMakeUserPresets.json`，在 Snapdragon 工具链镜像中设置 `DEST_JNI` 后运行脚本。两种构建都会更新版本号；可通过 `LLAMA_CPP_TAG` 指定显示值，否则使用源码的精确 tag 或短 commit。

DSP skel 是 Hexagon ELF，不能用 Android NDK 的 strip 工具裁剪。厂商 OpenCL 和 FastRPC 客户端由手机系统提供。

## 验证

- Flutter：`flutter analyze` 与相关 `flutter test`。
- Android：在 `android/` 中运行 `./gradlew :app:testReleaseUnitTest`。
- 构建脚本：`python -m unittest discover -s tool -p 'test_*.py'` 和 `python -m unittest discover -s test/tool -p '*_test.py'`。
- JNI 原生测试：先在主机上编译应用补丁后的 llama.cpp 共享库，然后配置 `test/native/`，传入 `LLAMA_SOURCE_DIR` 和 `LLAMA_BUILD_DIR`，编译后执行 `ctest --output-on-failure`。覆盖参数、日志、运行控制、队列停止与模型加载失败后的清理。
- APK：`python tool/verify_android_bundle.py <apk>`，检查架构、ELF 对齐、依赖和 JNI 导出接口。
- 真机：验证 CPU / Hexagon 推理、取消、模型切换和进程退出。

`.so` 产物和 `native-cache/` 不提交。`0001-hexagon-skip-unsupported-devices.patch` 仅作早期版本的历史参考，当前流程不应用。

## Qwen4-35B-A3B and disk-backed embeddings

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
Run the preparation command explicitly to switch to this runtime. The [v1.2.0 release](https://github.com/ggml-org/llama.cpp/releases/tag/v1.2.0)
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
