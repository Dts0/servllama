"""Run the patched expert planner and CPU lookup against tiny synthetic banks."""

from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


PATCH = Path(__file__).resolve().parents[1] / "patches/llama.cpp/0002-partial-preload.patch"
HARNESS = r"""
#include <array>
#include <cassert>
#include <cstddef>
#include <cstdint>

#define LLAMA_API
struct llama_context;
struct llama_batch_ext;
#define GGML_ASSERT assert
#define GGML_PAD(n, a) (((n) + (a) - 1) & ~((a) - 1))
void LLAMA_LOG_DEBUG(const char *, ...) {}
void LLAMA_LOG_INFO(const char *, ...) {}
void LLAMA_LOG_WARN(const char *, ...) {}
int64_t ggml_time_us() { return 1; }

struct ggml_tensor {
    void *buffer = nullptr, *view_src = nullptr, *data = nullptr, *extra = nullptr;
    int flags = 0;
    const char *name = "bank";
    int64_t ne[4] = {1, 1, 3, 1};
    size_t nb[3] = {1, 1, 5};
};
using ggml_context = std::array<ggml_tensor, 5>;
auto ggml_get_first_tensor(ggml_context *ctx) { return ctx->begin(); }
auto ggml_get_next_tensor(ggml_context *ctx, ggml_tensor *t) { return ++t == ctx->end() ? nullptr : t; }
bool ggml_is_contiguous(const ggml_tensor *) { return true; }
size_t ggml_nbytes(const ggml_tensor *t) { return t->nb[2] * t->ne[2]; }
struct llama_layer {
    ggml_tensor *ffn_down_exps, *ffn_gate_exps, *ffn_up_exps, *ffn_gate_up_exps;
};
struct llama_model_loader {
    struct file { const char *path() const { return "model.gguf"; } } shard;
    const file *files[1] = {&shard};
    bool get_weight(const char *) const { return true; }
};

#include "servllama-hot.h"

void check(size_t budget, size_t used, std::array<int, 5> offsets, bool collect = false) {
    ggml_context t;
    t[1].nb[2] = t[2].nb[2] = 3;
    t[4].nb[2] = 6;
    const std::vector<llama_layer> layers = {
        {&t[0], &t[1], &t[2], nullptr}, {&t[3], nullptr, nullptr, &t[4]}
    };
    servllama_hot hot(&t, {}, layers, 3, 8);
    assert(hot.plan(budget) == used);
    alignas(8) char resident[40], mapped[5][18];
    hot.bind(resident, used, 8);
    if (collect) { // Cold start. One complete preloaded bank group and one partial.
        t[0].buffer = t[1].buffer = t[2].buffer = t[3].buffer = resident;
    }
    hot.finalize(8);
    for (int b = 0; b < 5; ++b) {
        t[b].data = mapped[b];
        auto *bank = servllama_bank(&t[b]);
        assert(bank && bool(bank->record) == (b == 0 || b == 3));
        for (int e = 0; e < 3; ++e) {
            int offset = e == (b < 3 ? 1 : 2) ? offsets[b] : -1;
            auto *expected = offset < 0 ? mapped[b] + e * t[b].nb[2] : resident + offset;
            assert(servllama_expert_data(&t[b], e) == expected);
        }
    }
    if (collect) {
        auto *split = servllama_bank(&t[0]), *fused = servllama_bank(&t[3]);
        const int64_t warmup[] = {100, 0, 0}, first[] = {1, 4, 0}, second[] = {0, 1, 9};
        int32_t picked[] = {0, 1, 2};
        ggml_tensor ids;
        ids.data = picked;
        ids.ne[0] = 3;
        ids.nb[0] = sizeof(int32_t);
        servllama_hit cells[2];
        servllama_trace trace(cells, 1, 2);
        trace.map_rows({0}, nullptr);
        split->record(split->user, warmup, 3, &ids);
        assert(cells[0].routes == 0);
        hot.checkpoint(true);
        assert(access("model.gguf.experts.bin", F_OK) != 0);
        hot.start();
        split->record(split->user, first, 3, &ids);
        fused->record(fused->user, second, 3, &ids);
        assert(cells[0].routes == 3 && cells[0].hits == 3);
        assert(cells[1].routes == 3 && cells[1].hits == 0);
        hot.checkpoint(true);
        servllama_profile saved({"model.gguf"}, 2, 3);
        assert(saved.count(0, 0) == 1 && saved.count(0, 1) == 4 && saved.count(1, 2) == 9);
    }
}

int main() {
    ggml_tensor off;
    char data[15];
    off.data = data;
    off.extra = &off;
    assert(!servllama_bank(&off) && servllama_expert_data(&off, 2) == data + 10);
    check(40, 0, {-1, -1, -1, -1, -1}, true); // No history.
    check(15, 0, {-1, -1, -1, -1, -1});       // Cannot fit a full expert.
    check(24, 16, {-1, -1, -1, 0, 8});         // Prefer the later layer's hotter expert.
    check(40, 40, {0, 8, 16, 24, 32});         // Exact fit including per-bank padding.
}
"""


@unittest.skipUnless(sys.platform.startswith("linux"), "Linux/Android CPU patch")
class HotExpertsTest(unittest.TestCase):
    def test_plan_bind_and_dispatch(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            subprocess.run(["git", "apply", "--include=src/servllama-*.h",
                            "--include=ggml/include/servllama-experts.h", PATCH], cwd=root, check=True)
            for name in ("llama.h", "llama-impl.h", "llama-model.h", "llama-model-loader.h", "ggml.h", "model.gguf"):
                (root / name).touch()
            subprocess.run(["g++", "-std=c++17", "-Wall", "-Wextra", "-Werror", "-pthread",
                            "-I.", "-Isrc", "-Iggml/include", "-x", "c++", "-", "-o", "test"],
                           cwd=root, input=HARNESS, text=True, check=True)
            subprocess.run(["./test"], cwd=root, timeout=10, check=True)


if __name__ == "__main__":
    unittest.main()
