# ServLlama CI

The **ServLlama CI** workflow runs analysis, localization checks, Python tests and Flutter tests on branch pushes and pull requests. On a push to `dev_gui`, a separate job builds the Android ARM64 test APK with the patched llama.cpp CPU, OpenCL and Hexagon backends and the separate MobiInfer NPU runtime. The jobs run in parallel. Check both results before distributing a build. A new push cancels unfinished work for the same branch.

Open **Actions → ServLlama CI → a run → Artifacts**. Download `ServLlama-dev_gui-arm64-<run number>`, unzip it and run `sha256sum -c SHA256SUMS` in the extracted directory. Artifacts expire after 14 days. The APK includes no model weights. CI [builds the Snapdragon runtime](../patches/llama.cpp/README.md#dev_gui-测试包) from pinned llama.cpp sources using the JNI, preload and DSP isolation patches. The cache includes the stripped Android libraries, unstripped DSP programs, license and manifest. Every run checks the patch digests, JNI exports, ABI, library hashes, DSP filenames and CPU optimization markers. The build also verifies the [MobiInfer release](../native/mobiinfer/README.md) before extracting its 16 libraries and checks their hashes and license notice in the signed APK. The existing manual plugin checks and Snapdragon source build remain independent.

## Test signing

For in-place upgrades, configure the repository Actions secret `SERVLLAMA_TEST_KEYSTORE_BASE64` before the first build. Use a dedicated Android debug keystore with the standard alias and debug passwords. Never use a production key. With the GitHub CLI and repository secret permissions, run the following from a trusted machine holding the test key.

```sh
base64 < "$HOME/.android/debug.keystore" | tr -d '\n' | gh secret set SERVLLAMA_TEST_KEYSTORE_BASE64
```

The secret is used only in the APK job on `dev_gui`. The signing step uses the secret after Gradle finishes. A missing key or a mismatch between its certificate and the final APK fails the job before upload. Android requires the same signing certificate for updates. Check the certificate fingerprint in the signing step. Back up local data before switching signing keys.
