#!/usr/bin/env python3
"""用真实 Qwen2.5 权重在 NEMU 上验证 vdot 内核。

流程：
  1. 用 NumPy 后端跑一次前向，记录各线性层收到的真实激活；
  2. 对选定的真实层，取真实权重与真实激活做 INT8 量化；
  3. 把同一组 int8 权重/激活送入 NEMU 裸机 vdot 内核，与 NumPy int32 累加逐位对比。
"""
from __future__ import annotations

import os
import sys
import time

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, os.path.join(ROOT, "vdot_llm", "host"))
sys.path.insert(0, os.path.join(ROOT, "vdot_llm", "tools"))

from model import Qwen2Model  # noqa: E402
from quant import quantize_activation  # noqa: E402
from nemu_vdot import run_vdot  # noqa: E402

DEFAULT_MODEL = os.path.join(ROOT, "vdot_llm", "models", "qwen2.5-0.5b-instruct")


def build_prompt(user: str) -> str:
    return (
        "<|im_start|>system\nYou are a helpful assistant.<|im_end|>\n"
        f"<|im_start|>user\n{user}<|im_end|>\n"
        "<|im_start|>assistant\n"
    )


def main() -> int:
    from tokenizers import Tokenizer

    model_dir = sys.argv[1] if len(sys.argv) > 1 else DEFAULT_MODEL
    tok = Tokenizer.from_file(os.path.join(model_dir, "tokenizer.json"))
    ids = tok.encode(build_prompt("用一句话介绍你自己。"), add_special_tokens=False).ids
    print(f"[prompt] {len(ids)} tokens")

    rec = {}
    model = Qwen2Model(model_dir, backend="numpy", act_quant="int8")
    model.set_recorder(lambda name, x: rec.__setitem__(name, x.copy()))
    model.forward(ids, None, 0)
    print(f"[record] {len(rec)} linear layers captured")

    suffix = {"q": "self_attn.q_proj", "k": "self_attn.k_proj", "v": "self_attn.v_proj",
              "o": "self_attn.o_proj", "gate": "mlp.gate_proj", "up": "mlp.up_proj",
              "down": "mlp.down_proj"}
    # (层索引或 embed, 线性层键, NEMU 行数上限)；行数越多 NEMU 越慢，取代表性前若干行。
    targets = [
        (0, "q", 896),
        (0, "o", 896),
        (0, "gate", 2048),
        (12, "down", 896),
        ("embed", None, 4096),
    ]

    all_ok = True
    for layer, key, row_limit in targets:
        if layer == "embed":
            lin = model.embed
            name = "embed_tokens"
        else:
            lin = model.layers[layer][key]
            name = f"model.layers.{layer}.{suffix[key]}"
        x = rec[name]
        x_i8, _ = quantize_activation(x)
        t = 0
        rows = min(row_limit, lin.out_dim)
        w_sub = lin.w_i8[:rows]
        ref = (x_i8[t].astype(np.int32) @ w_sub.astype(np.int32).T).astype(np.int32)
        t0 = time.time()
        got = run_vdot(w_sub, x_i8[t])
        dt = time.time() - t0
        diff = np.abs(got.astype(np.int64) - ref.astype(np.int64))
        ok = bool(np.array_equal(got, ref))
        all_ok &= ok
        print(f"[{'PASS' if ok else 'FAIL'}] {name:38s} rows={rows:5d} k={lin.in_dim:5d} "
              f"max_abs_diff={int(diff.max())} nemu={dt:.2f}s")

    print(f"\nRESULT: {'PASS' if all_ok else 'FAIL'}")
    return 0 if all_ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
