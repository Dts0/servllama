"""Exercise the patched CPU route attribution and per-request DEBUG reports."""

from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


PATCH = Path(__file__).resolve().parents[1] / "patches/llama.cpp/0002-partial-preload.patch"
HARNESS = r"""
#include <cassert>
#include <cstddef>
#include <cstdint>

#define LLAMA_API
#define LOG_DBG std::printf
struct llama_context;
struct llama_batch_ext;
struct ggml_tensor {
    int64_t ne[2];
    size_t nb[2];
    void * data;
};

#include "tools/server/servllama-stats.h"

int main() {
    servllama_hit cells[6]; // Logical rows: decode A, prompt B, prompt B. Two layers.
    {
        servllama_trace trace(cells, 3, 2);
        assert(servllama_trace::current == &trace);
        const int8_t outputs[] = {1, 0, 1};
        trace.map_rows({2, 1, 0}, outputs);

        // Strided top-2 IDs, including a masked expert and padding.
        int32_t full[][5] = {{2, 0, -1}, {1, 0, 3}, {0, 0, 3}};
        ggml_tensor ids = {{2, 3}, {2 * sizeof(int32_t), sizeof(full[0])}, full};
        trace.account(0, {true, false, true, false}, &ids);
        int32_t cropped[][5] = {{1, 0, 0}, {2, 0, -1}};
        ids.data = cropped;
        ids.ne[1] = 2;
        trace.account(1, {false, true, false, true}, &ids);

        // The next physical batch has no output rows. Never reuse the previous crop.
        trace.map_rows({0}, nullptr);
        trace.account(1, {true, true, true, true}, &ids);
    }
    assert(!servllama_trace::current);
    const servllama_hit expected[] = {{2, 1}, {1, 0}, {2, 0}, {}, {1, 1}, {2, 1}};
    for (int i = 0; i < 6; ++i) {
        assert(cells[i].routes == expected[i].routes && cells[i].hits == expected[i].hits);
    }

    servllama_stats a(0, 7, 2), b(1, 8, 2);
    const servllama_hit prompt[] = {{2, 0}, {1, 1}};
    a.add(prompt, true, 0, 1000000);
    a.add(cells, false, 1000000, 1100000);
    b.add(cells + 2, true, 1000000, 1100000);
    b.add(cells + 4, true, 1000000, 1100000);
    b.finish(); // Prompt-only request completes while A is still generating.

    const servllama_hit later[] = {{1, 0}, {3, 3}};
    int64_t end = 1100000;
    for (int token = 2; token <= 35; ++token) {
        end += token <= 32 ? 100000 : 200000;
        a.add(token <= 32 ? cells : later, false, end - 10000, end);
    }
    a.finish();
    servllama_stats dense(0, 9, 2);
    const servllama_hit empty[2] = {};
    for (int i = 0; i < 33; ++i) {
        dense.add(empty, false, 0, i + 1);
    }
    dense.finish(); // No routes, no report even after a full window.
}
"""


@unittest.skipUnless(sys.platform.startswith("linux"), "Linux/Android CPU patch")
class ExpertDebugTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            subprocess.run(["git", "apply", "--include=src/servllama-routes.h",
                            "--include=tools/server/servllama-stats.h", PATCH], cwd=root, check=True)
            for name in ("llama.h", "log.h"):
                (root / name).touch()
            subprocess.run(["g++", "-std=c++17", "-Wall", "-Wextra", "-Werror",
                            "-I.", "-x", "c++", "-", "-o", "test"],
                           cwd=root, input=HARNESS, text=True, check=True)
            cls.lines = subprocess.check_output(["./test"], cwd=root, text=True, timeout=10).splitlines()

    def report(self, slot, request):
        prefix = f"hot experts: slot={slot} request={request} "
        return [line[len(prefix):] for line in self.lines if line.startswith(prefix)]

    def test_mixed_batch_prompt_only_and_empty_requests(self):
        self.assertEqual(self.report(1, 8), [
            "summary prompt_tokens=2 prompt=2/5(40.00%) decode_tokens=0 decode=n/a",
            "compare first32=n/a later=n/a last32=n/a",
            "lowest prompt_layer=0 1/3(33.33%) decode_layer=n/a",
            "layer=0 prompt=1/3(33.33%) decode=n/a first32=n/a later=n/a",
            "layer=1 prompt=1/2(50.00%) decode=n/a first32=n/a later=n/a",
        ])
        self.assertEqual(self.report(0, 9), [])

    def test_decode_windows_and_weighted_totals(self):
        self.assertEqual(self.report(0, 7), [
            "decode=1-32 routes=96 hits=32 mmap_fallback=64 hit_rate=33.33% speed=10.00 tok/s",
            "decode=33-35 routes=12 hits=9 mmap_fallback=3 hit_rate=75.00% speed=5.00 tok/s",
            "summary prompt_tokens=1 prompt=1/3(33.33%) decode_tokens=35 decode=41/108(37.96%)",
            "compare first32=32/96(33.33%) later=9/12(75.00%) last32=38/99(38.38%)",
            "lowest prompt_layer=0 0/2(0.00%) decode_layer=1 9/41(21.95%)",
            "layer=0 prompt=0/2(0.00%) decode=32/67(47.76%) first32=32/64(50.00%) later=0/3(0.00%)",
            "layer=1 prompt=1/1(100.00%) decode=9/41(21.95%) first32=0/32(0.00%) later=9/9(100.00%)",
        ])


if __name__ == "__main__":
    unittest.main()
