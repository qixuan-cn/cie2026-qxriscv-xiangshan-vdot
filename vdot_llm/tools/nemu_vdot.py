#!/usr/bin/env python3
"""在 NEMU 上执行 vdot 矩阵-向量内核。

镜像布局（与 runtime/link.ld、runtime/vdot_matvec.c 一致）：
  0x80000000  内核代码（build/vdot_matvec.bin，< 64 KiB）
  0x80010000  job：24 B 头 + int8 权重 [m,k] + int8 输入 [k] + int32 输出 [m]
"""
from __future__ import annotations

import argparse
import os
import re
import struct
import subprocess
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
KERNEL = os.path.join(ROOT, "vdot_llm", "runtime", "build", "vdot_matvec.bin")
NEMU = os.path.join(ROOT, ".tools", "nemu", "build", "riscv64-nemu-interpreter")
JOB_BASE_OFF = 0x10000
HEXLINE = re.compile(r"^[0-9a-f]{8}$")


def _pad8(a: np.ndarray) -> np.ndarray:
    pad = (-len(a)) % 8
    return np.pad(a, (0, pad)) if pad else a


def build_image(w: np.ndarray, x: np.ndarray) -> bytes:
    """w: int8 [m,k]；x: int8 [k]；返回 NEMU 可加载的平面镜像。"""
    w = np.asarray(w, dtype=np.int8)
    x = np.asarray(x, dtype=np.int8).reshape(-1)
    m, k = w.shape
    kp = (k + 7) // 8 * 8
    if kp != k:
        wp = np.zeros((m, kp), dtype=np.int8)
        wp[:, :k] = w
        xp = np.zeros(kp, dtype=np.int8)
        xp[:k] = x
        w, x, k = wp, xp, kp
    x = _pad8(x)

    with open(KERNEL, "rb") as f:
        code = f.read()
    if len(code) > JOB_BASE_OFF:
        raise RuntimeError(f"kernel image {len(code)} exceeds job offset {JOB_BASE_OFF}")

    w_off = 24
    x_off = w_off + w.size
    x_off = (x_off + 7) // 8 * 8
    y_off = (x_off + x.size + 7) // 8 * 8
    total = y_off + 4 * m

    buf = bytearray(JOB_BASE_OFF + total)
    buf[:len(code)] = code
    struct.pack_into("<6I", buf, JOB_BASE_OFF, m, k, w_off, x_off, y_off, 0)
    base = JOB_BASE_OFF
    buf[base + w_off:base + w_off + w.size] = w.tobytes()
    buf[base + x_off:base + x_off + x.size] = x.tobytes()
    return bytes(buf)


def run_vdot(w: np.ndarray, x: np.ndarray, max_instr: int = 200_000_000) -> np.ndarray:
    """返回 int32 [m] 累加结果。"""
    m = np.asarray(w).shape[0]
    img = build_image(w, x)
    path = os.path.join(ROOT, "vdot_llm", "out", "job.bin")
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(img)
    p = subprocess.run(
        [NEMU, "-b", "-I", str(max_instr), path],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
    )
    raw = p.stdout.decode("utf-8", "replace")
    lines = [ln for ln in raw.splitlines() if HEXLINE.match(ln)]
    if len(lines) < m:
        sys.stderr.write(raw[-4000:])
        raise RuntimeError(f"expected {m} hex lines, got {len(lines)}")
    vals = np.array([int(ln, 16) for ln in lines[:m]], dtype=np.uint32)
    return vals.view(np.int32)


def quantize_rowwise(w: np.ndarray):
    """float32 [m,k] -> int8 + 每行 scale。"""
    w = np.asarray(w, dtype=np.float32)
    scale = np.maximum(np.max(np.abs(w), axis=1), 1e-8) / 127.0
    q = np.clip(np.rint(w / scale[:, None]), -127, 127).astype(np.int8)
    return q, scale.astype(np.float32)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--rows", type=int, default=8)
    ap.add_argument("--cols", type=int, default=16)
    ap.add_argument("--seed", type=int, default=0)
    args = ap.parse_args()
    rng = np.random.default_rng(args.seed)
    w = rng.integers(-128, 128, size=(args.rows, args.cols), dtype=np.int16).astype(np.int8)
    x = rng.integers(-128, 128, size=args.cols, dtype=np.int16).astype(np.int8)
    got = run_vdot(w, x)
    ref = (w.astype(np.int32) @ x.astype(np.int32)).astype(np.int32)
    ok = np.array_equal(got, ref)
    print(f"vdot kernel {'PASS' if ok else 'FAIL'}  m={args.rows} k={args.cols}")
    if not ok:
        bad = np.flatnonzero(got != ref)[:5]
        for i in bad:
            print(f"  row {i}: nemu={got[i]} ref={ref[i]}")
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
