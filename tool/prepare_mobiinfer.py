"""Install pinned MobiInfer Android inference libraries alongside the patched CPU server."""

import argparse
import hashlib
import json
from pathlib import Path
import tempfile
import urllib.request
import zipfile

from prepare_llama_runtime import ANDROID_SYSTEM, DSP_NAMES, ROOT, elf_metadata, sha256_file


MANIFEST = ROOT / "native/mobiinfer/android-arm64-v8a.json"
SPEC = json.loads(MANIFEST.read_text(encoding="utf-8"))
RECORDS = {item["name"]: item for item in SPEC["libraries"]}
NOTICE = "assets/licenses/mobiinfer.txt"


def validate_library(name, data):
    record = RECORDS[name]
    if len(data) != record["bytes"] or hashlib.sha256(data).hexdigest() != record["sha256"]:
        raise ValueError(f"{name}: differs from MobiInfer {SPEC['version']}")
    metadata = elf_metadata(data)
    if name in DSP_NAMES:
        if metadata["machine"] != 164:
            raise ValueError(f"{name}: expected Hexagon ELF")
        return
    if metadata["machine"] != 183 or metadata.get("androidApi", 28) > 28:
        raise ValueError(f"{name}: incompatible Android library")
    # The Android service loads each renamed file by absolute path. Its
    # original SONAME must be registered before a dependent library is loaded.
    available = ANDROID_SYSTEM | {"libvulkan.so"}
    for entry in SPEC["libraries"]:
        if entry["name"] == name:
            break
        available.add(entry["source"])
    missing = set(metadata["needed"]) - available
    if missing:
        raise ValueError(f"{name}: dependencies missing or out of order: {sorted(missing)}")


def install(apk, root=ROOT):
    if sha256_file(apk) != SPEC["sha256"]:
        raise ValueError("Unexpected MobiInfer release APK digest")
    if sha256_file(root / NOTICE) != SPEC["noticeSha256"]:
        raise ValueError("Missing or changed MobiInfer notice")
    manifest = json.loads((root / "assets/bin/llama_server_manifest.json").read_text())
    if manifest.get("distribution") != "source-cpu":
        raise ValueError("Prepare the patched llama.cpp CPU build first to avoid overlapping HTP kernels")
    destination = root / "android/app/src/main/jniLibs/arm64-v8a"
    data = {}
    with zipfile.ZipFile(apk) as archive:
        for name, item in RECORDS.items():
            data[name] = archive.read("lib/arm64-v8a/" + item["source"])
            validate_library(name, data[name])
    destination.mkdir(parents=True, exist_ok=True)
    for name, content in data.items():
        target = destination / name
        if target.is_symlink():
            raise ValueError(f"Refusing to follow symlink: {name}")
        target.write_bytes(content)
        target.chmod(0o755)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("apk", type=Path, nargs="?", help="Local copy of the pinned release APK")
    args = parser.parse_args()
    if args.apk:
        install(args.apk)
    else:
        with tempfile.TemporaryDirectory() as work:
            apk = Path(work) / "release.apk"
            urllib.request.urlretrieve(SPEC["url"], apk)
            install(apk)
    print(f"Installed {len(RECORDS)} MobiInfer {SPEC['version']} native libraries")


if __name__ == "__main__":
    main()
