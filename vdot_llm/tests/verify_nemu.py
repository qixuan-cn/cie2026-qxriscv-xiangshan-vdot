#!/usr/bin/env python3
"""用真实 Qwen2.5 权重在 NEMU 上验证 vdot 家族三条指令。

流程（对 int8 / int4 / ternary 三种权重格式各做一遍）：
  1. 用对应 weight_quant 的 NumPy 后端跑一次前向，记录各线性层收到的真实激活；
  2. 对选定的真实层，取真实权重与真实激活做同口径量化（int4 模式激活也是 int4）；
  3. 把同一组级别值送入 NEMU 裸机内核，与 NumPy int32 累加逐位对比。

用法：python vdot_llm/tests/verify_nemu.py [model_dir]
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
from nemu_vdot import run_vdot  # noqa: E402

DEFAULT_MODEL = os.path.join(ROOT, "vdot_llm", "models", "qwen2.5-0.5b-instruct")

# (weight_quant, NEMU mode, 指令名, 每 64 个 MAC 的组数)
MODES = [
    ("int8", 0, "vdot.vv"),
    ("int4", 1, "vdot4x2.vv"),
    ("ternary", 2, "vtdot.vv"),
]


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
    for wq, mode, insn in MODES:
        rec = {}
        model = Qwen2Model(model_dir, backend="numpy", act_quant="int8", weight_quant=wq)
        model.set_recorder(lambda name, x: rec.__setitem__(name, x.copy()))
        model.forward(ids, None, 0)
        print(f"\n=== {wq:7s} ({insn}) : {len(rec)} linear layers captured ===")

        for layer, key, row_limit in targets:
            if layer == "embed":
                lin = model.embed
                name = "embed_tokens"
            else:
                lin = model.layers[layer][key]
                name = f"model.layers.{layer}.{suffix[key]}"
            x = rec[name]
            xq, _ = lin._quant_act(x)          # int4 模式激活同步量化到 int4
            rows = min(row_limit, lin.out_dim)
            w_sub = lin.w_i8[:rows]
            ref = (xq[0].astype(np.int32) @ w_sub.astype(np.int32).T).astype(np.int32)
            t0 = time.time()
            got = run_vdot(w_sub, xq[0], mode)
            dt = time.time() - t0
            diff = np.abs(got.astype(np.int64) - ref.astype(np.int64))
            ok = bool(np.array_equal(got, ref))
            all_ok &= ok
            print(f"[{'PASS' if ok else 'FAIL'}] {name:38s} rows={rows:5d} "
                  f"k={lin.in_dim:5d} max_abs_diff={int(diff.max())} nemu={dt:.2f}s")

    print(f"\nRESULT: {'PASS' if all_ok else 'FAIL'}")
    return 0 if all_ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
