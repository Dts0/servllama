# MobiInfer test runtime

This build targets text chat on Snapdragon SM8850 (Hexagon v81). Select
**MobiInfer** on the server page, download **Qwen4-35B-A3B HQ2**, select the
installed model and start it. Allow at least 25 GB free. The app keeps the
existing llama.cpp GGUF library and CPU preload settings separate.

## Build

Prepare the patched llama.cpp Snapdragon or CPU runtime and the speech library as in
`.github/workflows/ci.yml`. Then run the following commands from the project
root on Linux.

```sh
python tool/prepare_mobiinfer.py
flutter build apk --release --target-platform android-arm64
python tool/verify_android_bundle.py build/app/outputs/flutter-apk/app-release.apk --require-mobiinfer
```

The preparation tool can also take a local path to the upstream release APK.
It checks the pinned archive digest, copies only the listed ELF files and
checks the original library bytes, architecture and dependency order. It
never executes the upstream APK. The patched Snapdragon build loads its own
`libggml-htp-std-v*.so` kernels. The installer rejects builds with conflicting DSP names.

The native runtime comes from [MobiInfer Android v0.5.15](https://github.com/IPADS-SAI/Mobiinfer-Android/releases/tag/v0.5.15).
Read the [license and notices](../../assets/licenses/mobiinfer.txt)
before redistribution. Commercial use of MobiInfer requires a separate written
agreement with the copyright holder. The model has its own terms on
[ModelScope](https://modelscope.cn/models/fengerhu1/Qwen4-35B-A3B-gguf-hexagon-iq2-nl-g16).

## Isolation and verification

The non-exported `:mobiinfer` service loads the JNI library and its dependencies
in the order in `android-arm64-v8a.json`. The filenames of colliding Android
libraries have a `mobi_` prefix. The ELF SONAMEs and DSP filenames stay
unchanged. The other llama.cpp version still runs in its own server process.
Do not load either set into the Flutter engine process. The JNI shim must
match the upstream [LlamaEngine](https://github.com/IPADS-SAI/Mobiinfer-Android/blob/8bb990f6b4dc683f914ffcb737e8681490f43fdc/Android-App/MobiInfer-Android/app/src/main/java/com/mobiinfer/demo/LlamaEngine.kt)
declarations. Keep the JNI class names in the release shrinker rules.

The download uses the immutable ModelScope revision and per-file hashes in
`lib/core/models/mobiinfer_hq2.dart`. Its 43 files include the main GGUF, an
IQ2 DFlashSpine draft, an expert manifest and 40 tiled expert files. The
vision projector is omitted. The model is published to the library only after
the download has been verified. Downloading the package is a separate action
in the app. No weights are bundled.

## Server config → Hexagon NPU

Stop and restart the server to apply changes. These limits apply to the pinned
**Qwen4 HQ2 MoE package on SM8850** only, not to arbitrary GGUF or dense models.

- Context is shared with llama.cpp: 512–262144 tokens in 512-token steps,
  default 4096. Check this setting when switching from a long llama.cpp session.
  Above 131072 the pinned runtime attempts experimental Flash KV streaming.
  The helper requires at least 11,000,000,000 bytes of OS-visible physical RAM
  for this tier. This check mirrors the native RAM tier, not a guarantee that a
  model will fit. Storage pressure, I/O and driver limits still matter.
- Target K and V use one MobiInfer-only precision. Auto selects F16 below
  8192 tokens and Q8_0 from 8192. Explicit F16 is rejected above 32768 instead
  of permitting an implicit Q8_0 override. Experimental TQ4_0 is TurboQuant,
  **not** q4_0. It requires K and V head dimensions divisible by 128 (both
  256 in this bundle). It can affect accuracy. Draft settings are unchanged.
- The memory budget is a planning input for the expert window, not a process
  limit: 3800–10200 decimal MB in steps of 100, default 10200. The runtime
  may adjust the startup budget. Elastic resize stays on. Shared CPU threads
  set OMP_NUM_THREADS, not the MoE server's internal thread counts.
- On every launch the helper stages `kv_cache_type.pref` in the directory
  registered with `nativeSetCacheDir`, never in the verified model directory.
  Only `f16`, `q8_0` and `tq4_0` are written. Auto removes old overrides.
  The constructor reads the preference in `load`; read-back and cleanup follow
  before `prepare`. A failed preference update aborts startup.
- After preparation `nativeMoeStats` must confirm readiness and context size
  (legacy non-aligned sizes can round up to a 256-token boundary). Logs report
  the actual context, startup budget and paging flag. `requestedKV` is **not**
  a read-back: this JNI version omits KV types. Confirm effective K/V via the
  native `[android-cfg]` line. The upstream `debug.mobiinfer.kv_type` system
  property takes precedence; leave it unset for ordinary tests. The package
  validator continues to reject unverified `runtime.json` overrides.

Pinned sources: [preference reader](https://github.com/IPADS-SAI/Mobiinfer-Android/blob/8bb990f6b4dc683f914ffcb737e8681490f43fdc/Android-App/MobiInfer-Android/app/src/main/cpp/android_prop_bridge.h#L118-L151),
[MoE KV policy](https://github.com/IPADS-SAI/Mobiinfer-Android/blob/8bb990f6b4dc683f914ffcb737e8681490f43fdc/Android-App/MobiInfer-Android/app/src/main/cpp/moe_runtime.cpp#L1086-L1135),
[context limits](https://github.com/IPADS-SAI/Mobiinfer-Android/blob/8bb990f6b4dc683f914ffcb737e8681490f43fdc/Android-App/MobiInfer-Android/app/src/main/cpp/moe_memory.h#L270-L314).

## Speculative decoder configuration

After selecting MobiInfer, use **Server config → Speculative decoding**. Auto
(0 draft tokens) preserves the verified package's original behavior. The main
file is qwen4-les-hexagon.gguf (qwen4exp, 40 blocks); the verified bundled
Qwen4-35B-A3B-DFlashSpine-IQ2.gguf is a dspine draft with five target layers
and block size 8. Header inspection finds no NextN/MTP head in the main GGUF.
Explicit DFlashSpine, disabled, DFlash2 and DSpark are available.
DFlash2 and DSpark require a single GGUF trained for the HQ2 target, with
matching tokenizer, compatible dimensions and selector/Markov tensors. Do
not rely on the filename; DSpark with RNN Markov-context or a disabled
anchor-sampling position as supported in newer llama.cpp is not accepted by
this MobiInfer version.

For explicit settings, the helper generates a private temporary directory
with symlinks to the main and draft GGUF and an app-written runtime.json;
the expert directory is passed separately. The verified original package
and its checksum/layout validation remain unchanged. No arbitrary user
runtime.json is imported. The pinned code reads the JSON relative to the
supplied main-model path. DFlash2 uses speculative_type=dflash; the
bundled Spine uses dspine; DSpark uses dspark. The native
active_draft_family readback must match the explicit choice or launch
fails. For a requested depth 1–6, consult the native [android-cfg] line:
memory and native policies can still affect effective depth. The JNI stats
do not expose this depth. Leave upstream Android debug overrides unset.
The temporary directory is cleaned after unload or at the next launch.

Pinned sources: [runtime config and draft options](https://github.com/IPADS-SAI/Mobiinfer-Android/blob/8bb990f6b4dc683f914ffcb737e8681490f43fdc/Android-App/MobiInfer-Android/app/src/main/cpp/moe_runtime.cpp#L533-L556),
[active family](https://github.com/IPADS-SAI/Mobiinfer-Android/blob/8bb990f6b4dc683f914ffcb737e8681490f43fdc/Android-App/MobiInfer-Android/app/src/main/cpp/moe_config.h#L519-L533),
[llama.cpp speculative modes](https://github.com/ggml-org/llama.cpp/blob/7b923e60af99239b876f33c192b736623ab573cf/docs/speculative.md).

## Device test

1. Start with a context of 4096 and Auto. The service uses elastic memory
   management and binds only to 127.0.0.1. It checks the
   reported Hexagon backend before and after loading, verifies the requested
   port and reads the model alias from `/v1/models`. A fallback to CPU fails
   startup. Layer placement and speculation are managed by MobiInfer.
2. Check `adb shell getprop debug.mobiinfer.kv_type` is empty. After each
   restart, check `adb logcat -d | grep -F '[android-cfg]' | tail -1` for
   `ctx=`, `kv=`, `kv_paged=`, `kv_stream=` and `budget_mb=`. Try Auto
   at 4096 and 8192, F16 at 32768, Q8_0 and TQ4_0 at 65536, then switch
   back to Auto. Test 131072 and 262144 only with enough RAM and free
   storage. Verify an explicit F16 conflict above 32768 blocks startup.
3. Compare a cold request with two fresh chats on the same loaded model.
   Keep prompts and generation limits comparable. Record first-token latency,
   prefill and decode rates separately. The bundled IQ2 draft can change
   throughput depending on the prompt. Check answer quality too.
4. Stop the service and start llama.cpp with the original split IQ1_S GGUF.
   Check that it can reuse the port. The two quantizations and engines have
   different execution paths. Do not attribute all speed differences to NPU
   hardware alone.
