"""Build the ServLlama-patched llama.cpp CPU server with the Linux Android SDK."""

import argparse
import hashlib
import os
from pathlib import Path
import subprocess
import tempfile

from prepare_llama_runtime import (
    BUILD, COMMIT, CORE, CPU_VARIANTS, ROOT, VERSION, install_payload,
    sha256_file, verify_files,
)

REPOSITORY = "https://github.com/ggml-org/llama.cpp"
PATCH = ROOT / "patches/llama.cpp/0002-partial-preload.patch"
NDK = "27.0.12077973"
CMAKE = "3.22.1"
CPU_BUILD_SUFFIX = "expert-debug"
CPU_VERSION = f"{VERSION}+{CPU_BUILD_SUFFIX}"
CPU_SPEC = {"required": (CORE - {"libggml-rpc.so"}) | CPU_VARIANTS,
            "minSdk": 28, "external": set()}
MARKERS = {
    "libllama-common.so": b"ServLlama: --preload-mib --hot-experts",
    "libllama.so": b"hot experts: preload layer=",
    "libllama-server-impl.so": b"compare first32=",
}


def provenance():
    return {
        "schemaVersion": 1, "distribution": "source-cpu", "version": CPU_VERSION,
        "variant": "cpu", "abi": "arm64-v8a", "minSdk": 28,
        "backends": ["cpu"], "externalDependencies": [],
        "source": {"repository": REPOSITORY, "tag": VERSION, "commit": COMMIT},
        "artifact": {"patch": PATCH.name, "sha256": sha256_file(PATCH),
                     "ndk": NDK, "cmake": CMAKE, "unmodified": False},
    }


def package(payload, root=ROOT):
    records = verify_files(payload, CPU_SPEC)
    for name, marker in MARKERS.items():
        if marker not in payload[name][1]:
            raise ValueError(f"{name}: missing hot-expert debug support")
    manifest = {
        **provenance(), "libraries": records,
        "license": {"asset": "assets/licenses/llama-cpp-native.txt",
                    "sha256": hashlib.sha256(payload["LICENSE"][1]).hexdigest()},
    }
    return install_payload(payload, manifest, root)


def checkout_source(src):
    # Fetch exactly the audited revision in a clean tree. Never patch the user's checkout.
    subprocess.run(["git", "init", "-q", src], check=True)
    subprocess.run(["git", "fetch", "--depth=1", "--no-tags", REPOSITORY, COMMIT],
                   cwd=src, check=True)
    subprocess.run(["git", "checkout", "-q", "--detach", COMMIT], cwd=src, check=True)


def build(work, sdk, jobs):
    src = work / "src"
    out = work / "build"
    ndk = sdk / "ndk" / NDK
    tools = sdk / "cmake" / CMAKE / "bin"
    cmake = tools / "cmake"
    strip = ndk / "toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-strip"

    checkout_source(src)
    subprocess.run(["git", "apply", PATCH], cwd=src, check=True)
    subprocess.run([
        cmake, "-G", "Ninja", "-S", src, "-B", out, f"-DCMAKE_MAKE_PROGRAM={tools / 'ninja'}",
        f"-DCMAKE_TOOLCHAIN_FILE={ndk / 'build/cmake/android.toolchain.cmake'}",
        "-DANDROID_ABI=arm64-v8a", "-DANDROID_PLATFORM=android-28",
        "-DANDROID_STL=c++_static", "-DANDROID_SUPPORT_FLEXIBLE_PAGE_SIZES=ON",
        "-DCMAKE_BUILD_TYPE=Release", "-DCMAKE_INSTALL_RPATH=$ORIGIN",
        "-DCMAKE_BUILD_WITH_INSTALL_RPATH=ON", "-DGGML_BACKEND_DL=ON",
        "-DGGML_NATIVE=OFF", "-DGGML_CPU_ALL_VARIANTS=ON", "-DGGML_OPENMP=OFF",
        "-DLLAMA_BUILD_TESTS=OFF", "-DLLAMA_BUILD_EXAMPLES=OFF", "-DLLAMA_BUILD_APP=OFF",
        "-DLLAMA_OPENSSL=OFF", "-DLLAMA_BUILD_UI=OFF", "-DLLAMA_USE_PREBUILT_UI=OFF",
        f"-DLLAMA_BUILD_NUMBER={BUILD[1:]}", f"-DLLAMA_BUILD_COMMIT={COMMIT[:9]}-{CPU_BUILD_SUFFIX}",
    ], check=True)
    subprocess.run([cmake, "--build", out, "--target", "llama-server", "--parallel", str(jobs)],
                   check=True)
    payload = {"LICENSE": ("LICENSE", (src / "LICENSE").read_bytes())}
    for name in sorted(CPU_SPEC["required"]):
        path = out / "bin" / ("llama-server" if name == "libllama-server.so" else name)
        subprocess.run([strip, "--strip-unneeded", path], check=True)
        payload[name] = (f"bin/{path.name}", path.read_bytes())
    return package(payload)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--jobs", type=int, default=4)
    args = parser.parse_args()
    sdk = os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT")
    if not sdk or args.jobs < 1:
        parser.error("Set ANDROID_HOME and use a positive --jobs value")
    with tempfile.TemporaryDirectory() as work:
        manifest = build(Path(work), Path(sdk).resolve(), args.jobs)
    print(f"Installed {CPU_VERSION} from {COMMIT}, patch SHA-256 {manifest['artifact']['sha256']}")


if __name__ == "__main__":
    main()
