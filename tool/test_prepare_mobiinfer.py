"""Check the optional MobiInfer payload without fetching the APK or any weights."""

import hashlib
import json
from pathlib import Path
import re
import tempfile
import unittest
from unittest.mock import patch
import zipfile

import prepare_mobiinfer as mobi
from prepare_llama_runtime import DSP_NAMES
from test_prepare_llama_runtime import elf


class MobiInferPackageTest(unittest.TestCase):
    def test_library_order_agrees_with_private_android_loader(self):
        service = (mobi.ROOT / "android/app/src/main/kotlin/com/arkanefans/servllama/MobiInferService.kt").read_text()
        loader = service.split("for (name in listOf(", 1)[1].split("))", 1)[0]
        loaded = [f"lib{stem}.so" for stem in re.findall(r'"([a-z_-]+)"', loader)]
        records = mobi.SPEC["libraries"]
        self.assertEqual(loaded, [r["name"] for r in records if r["name"] not in DSP_NAMES])
        self.assertEqual(set(loaded) | DSP_NAMES, set(mobi.RECORDS))
        self.assertEqual(len(records), len(mobi.RECORDS))
        self.assertEqual(mobi.sha256_file(mobi.ROOT / mobi.NOTICE), mobi.SPEC["noticeSha256"])

    def test_invalid_release_fails_before_install(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            archive = root / "unverified.apk"
            archive.write_bytes(b"invalid")
            with self.assertRaisesRegex(ValueError, "digest"):
                mobi.install(archive, root)
            self.assertFalse((root / "android").exists())

    def test_only_verified_allowlisted_libraries_are_installed(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            archive = root / "release.apk"
            data = elf(183, 16384)
            with zipfile.ZipFile(archive, "w") as apk:
                apk.writestr("lib/arm64-v8a/libggml.so", data)
                apk.writestr("lib/arm64-v8a/libunrelated.so", b"skip")
            notice = root / mobi.NOTICE
            notice.parent.mkdir(parents=True)
            notice.write_bytes(b"notice")
            manifest = root / "assets/bin/llama_server_manifest.json"
            manifest.parent.mkdir()
            manifest.write_text(json.dumps({"distribution": "source-cpu"}))
            item = {"source": "libggml.so", "name": "libmobi_ggml.so", "bytes": len(data),
                    "sha256": hashlib.sha256(data).hexdigest()}
            spec = {"sha256": mobi.sha256_file(archive), "noticeSha256": mobi.sha256_file(notice),
                    "libraries": [item]}
            with patch.dict(mobi.SPEC, spec), patch.dict(mobi.RECORDS, {item["name"]: item}, clear=True):
                mobi.install(archive, root)
                installed = root / "android/app/src/main/jniLibs/arm64-v8a"
                self.assertEqual([p.name for p in installed.iterdir()], [item["name"]])
                self.assertEqual((installed / item["name"]).read_bytes(), data)
                kernels = [{"name": name} for name in mobi.STD_DSP_NAMES]
                snap = {"distribution": "source-snapdragon", "libraries": kernels}
                manifest.write_text(json.dumps(snap))
                standard = installed / "libggml-htp-std-v81.so"
                standard.write_bytes(b"unchanged")
                mobi.install(archive, root)
                self.assertEqual(standard.read_bytes(), b"unchanged")
                self.assertEqual((installed / item["name"]).read_bytes(), data)
                manifest.write_text(json.dumps({**snap, "libraries": kernels + [item]}))
                with self.assertRaisesRegex(ValueError, "Overlapping"):
                    mobi.install(archive, root)
                manifest.write_text(json.dumps({**snap, "libraries": kernels[1:]}))
                with self.assertRaisesRegex(ValueError, "Missing isolated"):
                    mobi.install(archive, root)
                manifest.write_text(json.dumps(snap))
                item["sha256"] = "bad"
                with self.assertRaisesRegex(ValueError, "differs"):
                    mobi.install(archive, root)
                manifest.write_text(json.dumps({"distribution": "official"}))
                with self.assertRaisesRegex(ValueError, "patched"):
                    mobi.install(archive, root)


if __name__ == "__main__":
    unittest.main()
