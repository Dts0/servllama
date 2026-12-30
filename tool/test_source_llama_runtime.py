"""Source-route contract fixtures, not a Hexagon compiler/device test.

Exercise the unchanged source packager and its legacy workflow manifest using
synthetic ELF bytes. No native code is executed.
"""

import hashlib
import json
from pathlib import Path
import subprocess
import struct
import sys
import unittest
from unittest.mock import patch
import zipfile

import build_llama_cpu as cpu
import build_llama_snapdragon as snap
import prepare_llama_runtime as runtime
import prepare_mobiinfer as mobi
import verify_android_bundle as bundle
import test_prepare_llama_runtime as fixtures


def jni_elf(symbols):
    """Minimal ELF64 section table with a string table and defined global exports."""
    data = bytearray(fixtures.elf())
    struct.pack_into("<Q", data, 40, len(data))
    struct.pack_into("<HH", data, 58, 64, 3)
    strings, exports = bytearray(1), bytearray(24)
    for symbol in sorted(symbols):
        exports.extend(struct.pack("<IBBHQQ", len(strings), 0x12, 0, 1, 0, 0))
        strings.extend(symbol.encode() + bytes(1))
    start = len(data) + 3 * 64
    data.extend(bytes(64))
    data.extend(struct.pack("<IIQQQQIIQQ", 0, 3, 0, 0, start, len(strings), 0, 0, 1, 0))
    data.extend(struct.pack("<IIQQQQIIQQ", 0, 11, 0, 0, start + len(strings), len(exports), 1, 0, 1, 24))
    return bytes(data + strings + exports)


class SourceRuntimeTest(unittest.TestCase):
    def setUp(self):
        self.fixture = fixtures.RuntimeTest()
        self.fixture.setUp()
        self.addCleanup(self.fixture.tearDown)
        self.addCleanup(self.fixture.doCleanups)
        self.root = self.fixture.root
        self.fixture.make_apk()
        self.jni = self.root / "source-jni"
        self.prefix = self.root / "source-prefix"
        (self.prefix / "bin").mkdir(parents=True)
        (self.prefix / "lib").mkdir()
        self.names = bundle.SOURCE_CORE | bundle.SOURCE_DSP | {
            "libggml-cpu-armv8.so", "libggml-htp-v85.so",
        }
        for name in self.names:
            dsp = name.startswith("libggml-htp-")
            data = fixtures.elf(164 if dsp else 183, 4096 if dsp else 16384) + b"source-fixture"
            if name == "libllama-server-impl.so":
                data = jni_elf(bundle.JNI_SERVER_EXPORTS)
            relative = "bin/llama-server" if name == "libllama-server.so" else "lib/" + name
            (self.prefix / relative).write_bytes(data)
        self.packager = Path(__file__).resolve().parents[1] / "patches/llama.cpp/package_jni_libs.py"
        self.package()
        # Exact shape emitted by the unchanged source GitHub Actions workflow.
        self.manifest = {"version": "v1.2.0"}

    def package(self):
        result = subprocess.run([sys.executable, str(self.packager), str(self.prefix),
                                 str(self.jni)], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def make_source_apk(self, missing=(), mutate=None, extra=None, require_mobiinfer=False):
        original = self.root / "test.apk"
        target = self.root / "source.apk"
        asset = "assets/flutter_assets/assets/bin/llama_server_manifest.json"
        with zipfile.ZipFile(original) as source, zipfile.ZipFile(target, "w") as dest:
            for name in source.namelist():
                if name == asset or (name.startswith("lib/") and runtime.runtime_library(name.rsplit("/", 1)[-1])):
                    continue
                dest.writestr(name, source.read(name))
            for name in sorted(self.names - set(missing)):
                data = (self.jni / name).read_bytes()
                if name == mutate:
                    data += b"modified"
                dest.writestr("lib/arm64-v8a/" + name, data)
            jni = set(self.manifest) == {"version"} or self.manifest.get("distribution") == "source-snapdragon"
            if jni and bundle.JNI_BRIDGE not in missing:
                exports = set() if mutate == bundle.JNI_BRIDGE else bundle.JNI_EXPORTS
                dest.writestr("lib/arm64-v8a/" + bundle.JNI_BRIDGE, jni_elf(exports))
            if "libmobiinfer.so" in self.names:
                dest.writestr("assets/flutter_assets/" + mobi.NOTICE, (mobi.ROOT / mobi.NOTICE).read_bytes())
            if extra:
                dest.writestr("lib/arm64-v8a/" + extra, fixtures.elf())
            dest.writestr(asset, json.dumps(self.manifest))
        manifest_path = self.root / "source-manifest.json"
        manifest_path.write_text(json.dumps(self.manifest))
        with patch.object(bundle, "ROOT", self.root):
            return bundle.audit(target, self.root / "speech.json", self.jni,
                                manifest_path, require_mobiinfer=require_mobiinfer)

    def test_original_source_packager_and_manifest_are_accepted(self):
        report = self.make_source_apk()
        self.assertTrue(report["passed"], report["errors"])
        self.assertEqual(report["llama_distribution"], "source")
        self.assertEqual(report["runtime_min_sdk"], 28)
        self.assertEqual(sum(item.get("source_build_matches", False)
                             for item in report["libraries"]), len(self.names))
        self.assertFalse(any("official_source_matches" in item for item in report["libraries"]))

    def use_patched_cpu(self):
        self.names = cpu.CPU_SPEC["required"]
        markers = {
            "libllama-common.so": b"ServLlama: --preload-mib --hot-experts",
            "libllama.so": b"hot experts: preload layer=",
            "libllama-server-impl.so": b"compare first32=",
        }
        payload = {name: ("bin/" + name, fixtures.elf() + markers.get(name, b""))
                   for name in self.names}
        payload["LICENSE"] = ("LICENSE", b"MIT test license\n")
        self.manifest = cpu.package(payload, self.root)
        self.jni = self.root / "android/app/src/main/jniLibs/arm64-v8a"
        return payload

    def test_patched_cpu_requires_matching_jni_and_manifest(self):
        self.use_patched_cpu()
        report = self.make_source_apk()
        self.assertTrue(report["passed"], report["errors"])
        self.assertEqual(report["llama_distribution"], "source-cpu")
        self.assertEqual(report["llama_version"], "v1.2.0+expert-debug")
        self.assertEqual(report["runtime_min_sdk"], 28)
        self.assertFalse(self.make_source_apk(extra="libggml-rpc.so")["passed"])
        self.assertFalse(self.make_source_apk(missing={"libllama.so"})["passed"])
        report = self.make_source_apk(mutate="libllama.so")
        self.assertTrue(any("source-build JNI" in error for error in report["errors"]))
        self.assertTrue(any("patched CPU runtime manifest" in error for error in report["errors"]))

    def test_patched_cpu_rejects_stock_binaries_and_stale_patch(self):
        payload = self.use_patched_cpu()
        for name in cpu.MARKERS:
            with self.subTest(name=name), self.assertRaisesRegex(ValueError, "hot-expert debug support"):
                cpu.package({**payload, name: (name, fixtures.elf())}, self.root)
        self.manifest["artifact"]["sha256"] = "0" * 64
        with self.assertRaisesRegex(ValueError, "patched CPU runtime provenance"):
            self.make_source_apk()

    def test_expert_debug_rejects_stale_binaries_even_with_updated_hashes(self):
        for name, marker in (("libllama-common.so", b"--preload-mib"),
                             ("libllama.so", b"preload budget"),
                             ("libllama.so", b"hot experts: selected"),
                             ("libllama-server-impl.so", b"old server")):
            with self.subTest(name=name, marker=marker):
                payload = self.use_patched_cpu()
                stale = fixtures.elf() + marker
                with self.assertRaisesRegex(ValueError, "hot-expert debug support"):
                    cpu.package({**payload, name: (name, stale)}, self.root)
                library = self.jni / name
                library.write_bytes(stale)
                record = next(r for r in self.manifest["libraries"] if r["name"] == name)
                record.update(bytes=len(stale), sha256=runtime.sha256_file(library))
                report = self.make_source_apk()
                self.assertEqual(report["errors"], [f"{name}: missing hot-expert debug support"])

    def test_hot_experts_requires_complete_and_current_manifest(self):
        self.use_patched_cpu()
        for version in (self.manifest["version"], "v1.2.0+hot-experts"):
            with self.subTest(version=version), self.assertRaisesRegex(ValueError, "patched CPU runtime manifest"):
                bundle.runtime_distribution({"version": version})
        for version in ("v1.2.0+partial-preload", "v1.2.0+hot-experts"):
            self.manifest["version"] = version
            with self.subTest(version=version), self.assertRaisesRegex(ValueError, "patched CPU runtime provenance"):
                self.make_source_apk()

    def test_source_audit_requires_bridge_and_server_exports(self):
        self.assertFalse(self.make_source_apk(missing={bundle.JNI_BRIDGE})["passed"])
        result = self.make_source_apk(mutate=bundle.JNI_BRIDGE)
        self.assertTrue(any("missing exports" in error for error in result["errors"]))
        (self.jni / "libllama-server-impl.so").write_bytes(jni_elf(set()))
        result = self.make_source_apk()
        self.assertTrue(any("servllama_server_probe" in error for error in result["errors"]))

    def test_patched_cpu_rejects_mixed_jni_bridge(self):
        self.use_patched_cpu()
        result = self.make_source_apk(extra=bundle.JNI_BRIDGE)
        self.assertTrue(any("Unexpected JNI bridge" in error for error in result["errors"]))

    def use_patched_snapdragon(self):
        self.names = set(snap.SNAP_SPEC["required"])
        payload = {"LICENSE": ("LICENSE", b"MIT test license\n")}
        for name in self.names:
            data = fixtures.elf(164 if name in snap.STD_DSP_NAMES else 183)
            if name == "libllama-server-impl.so":
                data = jni_elf(bundle.JNI_SERVER_EXPORTS)
            payload[name] = (name, data + snap.MARKERS.get(name, b""))
        self.manifest = snap.package(payload, self.root)
        self.jni = self.root / "android/app/src/main/jniLibs/arm64-v8a"

    def test_snapdragon_requires_both_accelerators_and_jni(self):
        self.use_patched_snapdragon()
        report = self.make_source_apk()
        self.assertTrue(report["passed"], report["errors"])
        self.assertEqual(report["llama_distribution"], "source-snapdragon")
        self.assertEqual(report["runtime_min_sdk"], 28)
        self.assertFalse(self.make_source_apk(require_mobiinfer=True)["passed"])
        for name in (bundle.JNI_BRIDGE, "libggml-hexagon.so", "libggml-opencl.so", "libggml-htp-std-v81.so"):
            with self.subTest(name=name):
                self.assertFalse(self.make_source_apk(missing={name})["passed"])
        self.assertFalse(self.make_source_apk(mutate=bundle.JNI_BRIDGE)["passed"])
        self.manifest["artifact"]["unifiedPatchSha256"] = "0" * 64
        with self.assertRaisesRegex(ValueError, "patched Snapdragon runtime provenance"):
            self.make_source_apk()
        with self.assertRaisesRegex(ValueError, "patched Snapdragon runtime manifest"):
            bundle.runtime_distribution({"version": snap.SNAP_VERSION})

    def test_snapdragon_rejects_shared_dsp_loader_even_with_matching_hash(self):
        self.use_patched_snapdragon()
        name = "libggml-hexagon.so"
        library = self.jni / name
        library.write_bytes(library.read_bytes() + b"libggml-htp-v")
        record = next(r for r in self.manifest["libraries"] if r["name"] == name)
        record.update(bytes=library.stat().st_size, sha256=runtime.sha256_file(library))
        result = self.make_source_apk()
        self.assertTrue(any("MobiInfer HTP" in error for error in result["errors"]))

    def test_snapdragon_and_mobiinfer_kernels_are_audited_independently(self):
        self.use_patched_snapdragon()
        self.assertFalse(self.names & mobi.RECORDS.keys())
        records = {}
        for name, original in mobi.RECORDS.items():
            data = fixtures.elf(164 if name in runtime.DSP_NAMES else 183) + b"MobiInfer"
            records[name] = dict(original, bytes=len(data), sha256=hashlib.sha256(data).hexdigest())
            (self.jni / name).write_bytes(data)
        self.names.update(records)
        with patch.dict(mobi.RECORDS, records):
            report = self.make_source_apk(require_mobiinfer=True)
            self.assertTrue(report["passed"], report["errors"])
            self.assertEqual(sum("mobiinfer" in r for r in report["libraries"]), len(records))
            for name in ("libggml-htp-std-v81.so", "libggml-htp-v81.so", "libmobi_ggml-hexagon.so"):
                with self.subTest(name=name):
                    self.assertFalse(self.make_source_apk(missing={name}, require_mobiinfer=True)["passed"])
                    self.assertFalse(self.make_source_apk(mutate=name, require_mobiinfer=True)["passed"])

    def test_source_audit_rejects_missing_opencl(self):
        report = self.make_source_apk(missing={"libggml-opencl.so"})
        self.assertFalse(report["passed"])
        self.assertTrue(any("Missing libraries" in error for error in report["errors"]))

    def test_source_audit_rejects_missing_dsp(self):
        report = self.make_source_apk(missing={"libggml-htp-v73.so"})
        self.assertFalse(report["passed"])

    def test_source_audit_rejects_missing_cpu_variants(self):
        self.names.remove("libggml-cpu-armv8.so")
        (self.jni / "libggml-cpu-armv8.so").unlink()
        report = self.make_source_apk()
        self.assertFalse(report["passed"])
        self.assertIn("Source runtime is missing CPU variants", report["errors"])

    def test_source_audit_rejects_modified_native_bytes(self):
        report = self.make_source_apk(mutate="libllama.so")
        self.assertFalse(report["passed"])
        self.assertTrue(any("supplied source-build JNI original" in error for error in report["errors"]))

    def test_source_audit_rejects_mixed_official_runtime(self):
        report = self.make_source_apk(extra="libggml-rpc.so")
        self.assertFalse(report["passed"])
        self.assertTrue(any("mixed llama.cpp" in error for error in report["errors"]))

    def test_source_jni_rejects_mixed_official_runtime(self):
        (self.jni / "libggml-cpu.so").write_bytes(fixtures.elf())
        report = self.make_source_apk()
        self.assertFalse(report["passed"])
        self.assertTrue(any("mixed source runtime" in error for error in report["errors"]))

    def test_source_packager_rejects_missing_opencl(self):
        (self.prefix / "lib/libggml-opencl.so").unlink()
        result = subprocess.run([sys.executable, str(self.packager), str(self.prefix),
                                 str(self.root / "incomplete-jni")], capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("libggml-opencl.so", result.stdout)

    def test_source_audit_rejects_unresolved_dependency(self):
        (self.jni / "libllama.so").write_bytes(fixtures.elf(dependency="libmissing.so"))
        report = self.make_source_apk()
        self.assertFalse(report["passed"])
        self.assertTrue(any("unresolved source dependencies" in error for error in report["errors"]))

    def test_source_audit_rejects_android_api_above_28(self):
        data = bytearray(fixtures.elf())
        struct.pack_into("<H", data, 56, 2)
        struct.pack_into("<IIQQQQQQ", data, 120, 4, 4, 200, 200, 200, 24, 24, 4)
        struct.pack_into("<III", data, 200, 8, 4, 1)
        data[212:220] = b"Android\0"
        struct.pack_into("<I", data, 220, 34)
        (self.jni / "libllama.so").write_bytes(data)
        report = self.make_source_apk()
        self.assertFalse(report["passed"])
        self.assertTrue(any("Android API above 28" in error for error in report["errors"]))

    def test_source_audit_rejects_bad_alignment(self):
        (self.jni / "libllama.so").write_bytes(fixtures.elf(alignment=4096))
        report = self.make_source_apk()
        self.assertFalse(report["passed"])
        self.assertTrue(any("not 16 KiB aligned" in error for error in report["errors"]))

    def test_incomplete_official_manifest_does_not_fall_back(self):
        for marker, value in {"distribution": "official", "schemaVersion": 1,
                              "variant": "cpu", "source": {}, "artifact": {},
                              "libraries": [], "minSdk": 28, "license": {}}.items():
            with self.subTest(marker=marker), self.assertRaises(ValueError):
                bundle.runtime_distribution({"version": "v1.2.0", marker: value})

    def test_explicit_source_cannot_hide_official_markers(self):
        with self.assertRaises(ValueError):
            bundle.runtime_distribution({"version": "v1.2.0", "distribution": "source",
                                         "artifact": {"unmodified": True}})

    def test_empty_source_version_is_rejected(self):
        for value in ("", " ", None, 8):
            with self.subTest(value=value), self.assertRaises(ValueError):
                bundle.runtime_distribution({"version": value})

    def test_legacy_official_manifest_stays_official(self):
        manifest = json.loads((self.root / "assets/bin/llama_server_manifest.json").read_text())
        self.assertEqual(manifest.pop("distribution"), "official")
        self.assertEqual(bundle.runtime_distribution(manifest), "official")


if __name__ == "__main__":
    unittest.main()
