"""Exercise the patched CPU runtime's profile across separate Linux processes."""

import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


PATCH = Path(__file__).resolve().parents[1] / "patches/llama.cpp/0002-partial-preload.patch"
HARNESS = r"""
#include "servllama-profile.h"
#include <cassert>
#include <iostream>
#include <thread>

int main(int argc, char ** argv) {
    const std::string mode = argv[1];
    const std::vector<std::string> paths(argv + 2, argv + argc);
    const int64_t hits[] = {2, 0, 3};
    const unsigned width = mode == "reshape" ? 2 : 3;
    servllama_profile profile(paths, 6 / width, width);
    assert(!profile.has_changes());
    if (mode == "record") {
        profile.record(2, hits, 3);
        profile.record(0, hits, 2);
        assert(!profile.save());
        profile.record(0, hits, 3);
        assert(profile.has_changes() && profile.save());
        assert(!profile.has_changes() && !profile.save());
        const int64_t more[] = {-1, 4, 0};
        profile.record(1, more, 3);  // Flushed on destruction.
    } else if (mode == "blocked") {
        profile.record(0, hits, 3);
        assert(!profile.save() && profile.has_changes());
    } else if (mode == "parallel") {
        auto update = [&]() {
            for (int i = 0; i < 500; ++i) {
                profile.record(1, hits, 3);
                if (i % 100 == 0) {
                    profile.save();
                }
            }
        };
        std::thread first(update), second(update);
        first.join();
        second.join();
    } else if (mode == "limits") {
        servllama_profile invalid(paths, UINT32_MAX, UINT32_MAX);
        invalid.record(0, hits, 3);
        assert(!invalid.save());
        const int64_t large[] = {INT64_MAX, 0, 0};
        for (int i = 0; i < 3; ++i) {
            profile.record(0, large, 3);
        }
    }
    for (unsigned i = 0; i < 6; ++i) {
        std::cout << profile.count(i / width, i % width) << ' ';
    }
}
"""


@unittest.skipUnless(sys.platform.startswith("linux"), "Linux/Android CPU patch")
class ExpertProfileTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        build = tempfile.TemporaryDirectory()
        cls.addClassCleanup(build.cleanup)
        cls.binary = Path(build.name) / "profile"
        subprocess.run(["git", "apply", "--include=src/servllama-profile.h", PATCH],
                       cwd=build.name, check=True)
        subprocess.run(["g++", "-std=c++17", "-Wall", "-Wextra", "-Werror", "-pthread",
                        "-Isrc", "-x", "c++", "-", "-o", cls.binary],
                       cwd=build.name, input=HARNESS, text=True, check=True)

    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)
        self.shards = [self.root / name for name in ("a.gguf", "b.gguf")]
        for shard in self.shards:
            shard.write_bytes(b"model")
        self.cache = self.root / "a.gguf.experts.bin"

    def counts(self, mode="read"):
        result = subprocess.check_output([self.binary, mode, *self.shards], timeout=10)
        return list(map(int, result.split()))

    def test_restart_accumulates_per_layer_and_only_writes_when_dirty(self):
        self.assertEqual(self.counts(), [0] * 6)
        self.assertFalse(self.cache.exists())
        self.counts("record")
        self.assertEqual(self.counts(), [2, 0, 3, 0, 4, 0])
        self.assertEqual(self.cache.stat().st_mode & 0o077, 0)
        self.counts("record")
        self.assertEqual(self.counts(), [4, 0, 6, 0, 8, 0])

    def test_stale_shape_or_replaced_shard_is_ignored(self):
        self.counts("record")
        self.assertEqual(self.counts("reshape"), [0] * 6)
        for shard in reversed(self.shards):
            with self.subTest(shard=shard.name):
                replacement = self.root / "replacement"
                replacement.write_bytes(b"other")
                stamp = shard.stat().st_mtime_ns
                os.utime(replacement, ns=(stamp, stamp))
                replacement.replace(shard)
                self.assertEqual(self.counts(), [0] * 6)
                self.counts("record")
                self.assertEqual(self.counts(), [2, 0, 3, 0, 4, 0])

    def test_invalid_profile_starts_cold_and_recovers(self):
        self.counts("record")
        data = self.cache.read_bytes()
        for invalid in (data[:-1], data + b"x", b"?" + data[1:], data[:-1] + b"?"):
            with self.subTest(invalid=invalid):
                self.cache.write_bytes(invalid)
                self.assertEqual(self.counts(), [0] * 6)
                self.counts("record")
                self.assertEqual(self.cache.read_bytes(), data)

    def test_failed_publish_leaves_no_temporary_files(self):
        self.cache.mkdir()
        self.assertEqual(self.counts("blocked"), [2, 0, 3, 0, 0, 0])
        self.assertCountEqual(self.root.iterdir(), [self.cache, *self.shards])

    def test_concurrent_saves_and_updates(self):
        self.counts("parallel")
        self.assertEqual(self.counts(), [0, 0, 0, 2000, 0, 3000])

    def test_long_gguf_name_leaves_room_for_atomic_save(self):
        self.shards[0] = self.shards[0].rename(self.root / ("q" * 250 + ".gguf"))
        self.counts("record")
        self.assertEqual(self.counts(), [2, 0, 3, 0, 4, 0])

    def test_counts_saturate(self):
        self.counts("limits")
        self.assertEqual(self.counts(), [2**64 - 1, 0, 0, 0, 0, 0])


if __name__ == "__main__":
    unittest.main()
