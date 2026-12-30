"""Apply the app's JNI server patch to a compatible llama.cpp checkout."""

import argparse
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]


def prepare(source, *, unified=False):
    commit = subprocess.check_output(
        ["git", "-C", str(source), "rev-parse", "HEAD"], text=True).strip()
    patch_dir = ROOT / "patches/llama.cpp"
    patches = [patch_dir / "0002-servllama-jni-server.patch"]
    if unified:
        patches += [patch_dir / "0002-partial-preload.patch",
                    patch_dir / "0003-unified-snapdragon.patch"]
    command = ["git", "-C", str(source), "apply"]
    # A source tree prepared for JNI may still need the CPU and DSP patches.
    # Check the entire remaining set before modifying any files.
    pending = []
    for patch in patches:
        applied = subprocess.run(command + ["--reverse", "--check", str(patch)],
                                 stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if applied.returncode != 0:
            pending.append(str(patch))
    if pending:
        subprocess.run(command + ["--check", *pending], check=True)
        subprocess.run(command + pending, check=True)
    for header in sorted((patch_dir / "jni").glob("*.h")):
        shutil.copy2(header, source / "tools/server" / header.name)
    print(f"Prepared llama.cpp {commit} with {len(patches)} ServLlama patch(es)")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("--unified", action="store_true",
                        help="Include CPU memory optimizations and isolated Snapdragon DSP libraries")
    args = parser.parse_args()
    try:
        prepare(args.source.resolve(), unified=args.unified)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
