"""Build the patched CLI + JNI runtime for Android arm64 with Linux Docker."""

import argparse
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

import build_llama_cpu as cpu
import prepare_llama_jni
from prepare_llama_runtime import (
    BUILD, COMMIT, DSP_NAMES, ROOT, install_payload, sha256_file, verify_files,
)

# Snapdragon Toolchain v0.8, linux/amd64. Pin the manifest including the DSP SDK.
TOOLCHAIN = "ghcr.io/snapdragon-toolchain/arm64-android@sha256:89a351c93efff825c0a4fb3c34dc037339eb80e11b63f8fd21f02b419dc65418"
PATCHES = ROOT / "patches/llama.cpp"
SNAP_VERSION = cpu.CPU_VERSION + "-snapdragon"
STD_DSP_NAMES = {name.replace("-htp-", "-htp-std-") for name in DSP_NAMES}
SNAP_SPEC = {
    "required": cpu.CPU_SPEC["required"] | STD_DSP_NAMES | {"libggml-opencl.so", "libggml-hexagon.so"},
    "minSdk": 28, "external": {"libOpenCL.so", "libcdsprpc.so"}, "dsp": STD_DSP_NAMES,
}
MARKERS = {
    **cpu.MARKERS,
    "libggml.so": b"SERVLLAMA_CPU_ONLY",
    "libggml-opencl.so": b"ggml_backend_init",
    "libggml-hexagon.so": b"libggml-htp-std-v",
}


def provenance():
    metadata = cpu.provenance()
    patch = metadata["artifact"]
    return {
        **metadata, "distribution": "source-snapdragon", "version": SNAP_VERSION,
        "variant": "snapdragon", "backends": ["cpu", "opencl", "hexagon"],
        "cpuCapabilities": ["--preload-mib", "--hot-experts"],
        "externalDependencies": sorted(SNAP_SPEC["external"]),
        "artifact": {
            "patch": patch["patch"], "sha256": patch["sha256"],
            "jniPatchSha256": sha256_file(PATCHES / "0002-servllama-jni-server.patch"),
            "unifiedPatchSha256": sha256_file(PATCHES / "0003-unified-snapdragon.patch"),
            "toolchain": TOOLCHAIN, "unmodified": False,
        },
    }


def validate_markers(payload):
    for name, marker in MARKERS.items():
        if marker not in payload[name][1]:
            raise ValueError(f"{name}: missing Snapdragon runtime marker {marker!r}")
    if b"servllama_server_probe" not in payload["libllama-server-impl.so"][1]:
        raise ValueError("Missing JNI device probe")
    if b"libggml-htp-v" in payload["libggml-hexagon.so"][1]:
        raise ValueError("Hexagon loader references MobiInfer HTP libraries")


def package(payload, root=ROOT):
    records = verify_files(payload, SNAP_SPEC)
    validate_markers(payload)
    manifest = {
        **provenance(), "libraries": records,
        "license": {"asset": "assets/licenses/llama-cpp-native.txt",
                    "sha256": hashlib.sha256(payload["LICENSE"][1]).hexdigest()},
    }
    return install_payload(payload, manifest, root)


def collect(src):
    payload = {"LICENSE": ("LICENSE", (src / "LICENSE").read_bytes())}
    for name in sorted(SNAP_SPEC["required"]):
        payload[name] = (f"out/{name}", (src / "out" / name).read_bytes())
    return payload


def build(src, jobs):
    cpu.checkout_source(src)
    prepare_llama_jni.prepare(src, unified=True)
    shutil.copyfile(PATCHES / "CMakeUserPresets.servllama.json", src / "CMakeUserPresets.json")
    shutil.copyfile(PATCHES / "build_unified_android.sh", src / "build_unified_android.sh")
    # Rootless Docker maps uid 0 in the container to the host caller.
    security = subprocess.check_output(
        ["docker", "info", "--format", "{{json .SecurityOptions}}"], text=True)
    uid = "0:0" if "name=rootless" in security else f"{os.getuid()}:{os.getgid()}"
    subprocess.run([
        "docker", "run", "--rm", "--network=none", "--platform", "linux/amd64",
        "--user", uid, "-e", "HOME=/tmp",
        "-e", f"BUILD_JOBS={jobs}", "-e", "DEST_JNI=/src/out",
        "-e", f"LLAMA_BUILD_NUMBER={BUILD[1:]}",
        "-e", f"LLAMA_BUILD_COMMIT={COMMIT[:9]}-{cpu.CPU_BUILD_SUFFIX}-snapdragon",
        "-v", f"{src}:/src", "-w", "/src",
        TOOLCHAIN, "bash", "/src/build_unified_android.sh", "/src",
    ], check=True)
    return package(collect(src))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--jobs", type=int, default=4)
    args = parser.parse_args()
    if args.jobs < 1:
        parser.error("Use a positive --jobs value")
    with tempfile.TemporaryDirectory() as work:
        manifest = build(Path(work) / "src", args.jobs)
    print(f"Installed {SNAP_VERSION} from {COMMIT}: {len(manifest['libraries'])} libraries")


if __name__ == "__main__":
    main()
