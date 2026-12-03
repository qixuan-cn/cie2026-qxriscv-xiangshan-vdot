#!/usr/bin/env python3
"""Qwen2.5-0.5B-Instruct 的端到端生成 demo（INT8 / vdot 算术）。

用法示例：
  python vdot_llm/host/generate.py --prompt "你好，请介绍一下你自己" --max-new-tokens 32
  python vdot_llm/host/generate.py --backend nemu --max-new-tokens 2
"""
from __future__ import annotations

import argparse
import os
import sys
import time

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)

from model import Qwen2Model  # noqa: E402

DEFAULT_MODEL = os.path.join(ROOT, "vdot_llm", "models", "qwen2.5-0.5b-instruct")


def build_prompt(user: str, system: str | None = None) -> str:
    sys_msg = system if system else "You are a helpful assistant."
    return (
        f"<|im_start|>system\n{sys_msg}<|im_end|>\n"
        f"<|im_start|>user\n{user}<|im_end|>\n"
        f"<|im_start|>assistant\n"
    )


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", default=DEFAULT_MODEL)
    ap.add_argument("--prompt", default="你好，请用一句话介绍你自己。")
    ap.add_argument("--backend", choices=["numpy", "nemu"], default="numpy")
    ap.add_argument("--act-quant", choices=["int8", "float"], default="int8")
    ap.add_argument("--weight-quant", choices=["int8", "int4", "ternary"], default="int8")
    ap.add_argument("--max-new-tokens", type=int, default=32)
    ap.add_argument("--no-chat-template", action="store_true")
    args = ap.parse_args()

    from tokenizers import Tokenizer

    tok = Tokenizer.from_file(os.path.join(args.model, "tokenizer.json"))
    eos_id = 151645

    text = args.prompt if args.no_chat_template else build_prompt(args.prompt)
    ids = tok.encode(text, add_special_tokens=False).ids
    if not ids:
        print("empty prompt", file=sys.stderr)
        return 1
    print(f"[prompt] {args.prompt}")
    print(f"[tokens] {len(ids)} ids: {ids}")

    t0 = time.time()
    # 预填充统一用 NumPy（INT8 算术与 vdot 逐位一致）；解码阶段可切到 NEMU 真正执行 vdot。
    model = Qwen2Model(args.model, backend="numpy", act_quant=args.act_quant,
                       weight_quant=args.weight_quant)
    print(f"[load ] {time.time() - t0:.2f}s backend={args.backend} "
          f"act_quant={args.act_quant} weight_quant={args.weight_quant}")

    t0 = time.time()
    logits, cache = model.forward(ids, None, 0)
    next_id = int(np.argmax(logits))
    print(f"[prefill] {len(ids)} tokens, {time.time() - t0:.2f}s (numpy)")

    if args.backend == "nemu":
        model.set_backend("nemu")
        print("[decode] 切换到 NEMU 后端，解码步将在裸机 vdot 内核上执行")

    out_ids = []
    pos = len(ids)
    for step in range(args.max_new_tokens):
        if next_id == eos_id:
            break
        out_ids.append(next_id)
        t0 = time.time()
        logits, cache = model.forward([next_id], cache, pos)
        pos += 1
        next_id = int(np.argmax(logits))
        dt = time.time() - t0
        piece = tok.decode([out_ids[-1]], skip_special_tokens=False)
        print(f"[gen {step + 1:02d}] id={out_ids[-1]:6d} {piece!r} ({dt:.2f}s)")

    answer = tok.decode(out_ids, skip_special_tokens=True)
    print("\n===== 输出 =====")
    print(answer)
    print("=================")
    print(f"[done] {len(out_ids)} tokens, total {time.time() - t0:.2f}s (last step)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
