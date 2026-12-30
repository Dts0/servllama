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

## Device test

1. Start with a context of 4096. The service caps the context at 8192, uses
   elastic memory management and binds only to 127.0.0.1. It checks the
   reported Hexagon backend before and after loading, verifies the requested
   port and reads the model alias from `/v1/models`. A fallback to CPU fails
   startup. Layer placement and speculation are managed by MobiInfer.
2. Compare a cold request with two fresh chats on the same loaded model.
   Keep prompts and generation limits comparable. Record first-token latency,
   prefill and decode rates separately. The bundled IQ2 draft can change
   throughput depending on the prompt. Check answer quality too.
3. Stop the service and start llama.cpp with the original split IQ1_S GGUF.
   Check that it can reuse the port. The two quantizations and engines have
   different execution paths. Do not attribute all speed differences to NPU
   hardware alone.
