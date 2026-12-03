#!/usr/bin/env python3
"""在 NEMU 上执行 vdot 家族矩阵-向量内核。

镜像布局（与 runtime/link.ld、runtime/vdot_matvec.c 一致）：
  0x80000000  内核代码（build/vdot_matvec.bin，< 64 KiB）
  0x80010000  job：24 B 头 + 权重 + int8 输入 + int32 输出

job 头为 <6I>(m, k, w_off, x_off, y_off, mode)：
  mode 0  vdot.vv     权重 int8，每行 k 字节
  mode 1  vdot4x2.vv  权重 int4 nibble 打包，每行 k/2 字节
  mode 2  vtdot.vv    权重三值码打包，每行 k/4 字节
本脚本对外接收“int8 级别值”，内部按 mode 打包；k 统一补齐到 64 的倍数。
"""
from __future__ import annotations

import argparse
import os
import re
import struct
import subprocess
import sys

import numpy as np

_HERE = os.path.dirname(os.path.abspath(__file__))
_ROOT = os.path.dirname(os.path.dirname(_HERE))
_HOST = os.path.join(_ROOT, "vdot_llm", "host")
if _HOST not in sys.path:
    sys.path.insert(0, _HOST)
from quant import pack_int4, pack_ternary, split_int8_to_nibbles  # noqa: E402

KERNEL = os.path.join(_ROOT, "vdot_llm", "runtime", "build", "vdot_matvec.bin")
NEMU = os.path.join(_ROOT, ".tools", "nemu", "build", "riscv64-nemu-interpreter")
JOB_BASE_OFF = 0x10000
HEXLINE = re.compile(r"^[0-9a-f]{8}$")


def _pad(x: np.ndarray, n: int) -> np.ndarray:
    if x.shape[-1] >= n:
        return x
    pad = [(0, 0)] * (x.ndim - 1) + [(0, n - x.shape[-1])]
    return np.pad(x, pad)


def build_image(wb: np.ndarray, xb: np.ndarray, k: int, mode: int) -> bytes:
    """wb/xb: 已按 mode 打包的权重 [m, row_bytes] 与激活 [x_bytes]。"""
    wb = np.ascontiguousarray(wb, dtype=np.uint8)
    x = np.ascontiguousarray(xb, dtype=np.uint8).reshape(-1)
    m = int(wb.shape[0])
    if x.size == 0:
        raise ValueError("empty activation")
    with open(KERNEL, "rb") as f:
        code = f.read()
    if len(code) > JOB_BASE_OFF:
        raise RuntimeError(f"kernel image {len(code)} exceeds job offset {JOB_BASE_OFF}")

    w_off = 24
    x_off = (w_off + wb.size + 7) // 8 * 8
    y_off = (x_off + x.size + 7) // 8 * 8
    total = y_off + 4 * m

    buf = bytearray(JOB_BASE_OFF + total)
    buf[:len(code)] = code
    struct.pack_into("<6I", buf, JOB_BASE_OFF, m, k, w_off, x_off, y_off, mode)
    base = JOB_BASE_OFF
    buf[base + w_off:base + w_off + wb.size] = wb.tobytes()
    buf[base + x_off:base + x_off + x.size] = x.tobytes()
    return bytes(buf)


def run_vdot(w, x, mode: int = 0, max_instr: int = 400_000_000) -> np.ndarray:
    """返回 int32 [m] 累加结果。

    w    : int8 [m,k]，元素为量化后的“级别值”
           （mode0 ∈[-127,127]；mode1 ∈[-7,7]；mode2 ∈{-1,0,1}）
    x    : int8 [k]，激活级别值
           （mode0 ∈[-127,127]；mode1 ∈[-119,119]（nibble 分解）；mode2 ∈[-127,127]）
    mode : 0/1/2，分别对应 vdot.vv / vdot4x2.vv / vtdot.vv
    """
    w = np.asarray(w, dtype=np.int8)
    x = np.asarray(x, dtype=np.int8).reshape(-1)
    m, k = w.shape
    if x.size != k:
        raise ValueError(f"w k={k} 与 x size={x.size} 不一致")
    kp = (k + 63) // 64 * 64

    wp = _pad(w, kp).astype(np.int8)
    xp = _pad(x, kp).astype(np.int8)
    if mode == 0:
        wb = wp.view(np.uint8)
        xb = xp.view(np.uint8)
    elif mode == 1:
        # W4A8：权重 nibble 打包；激活先无损拆成 xh/xl 两个 4-bit 流再各自打包，
        # 镜像中按 [xh 打包 | xl 打包] 连续存放（内核用 x + k/2 定位 xl）。
        wb = pack_int4(wp)
        ah, al = split_int8_to_nibbles(xp)
        xb = np.concatenate([pack_int4(ah).reshape(-1),
                             pack_int4(al).reshape(-1)]).astype(np.uint8)
    elif mode == 2:
        wb = pack_ternary(wp)
        xb = xp.view(np.uint8)
    else:
        raise ValueError(f"未知 mode {mode}")

    img = build_image(wb, xb, kp, mode)
    path = os.path.join(_ROOT, "vdot_llm", "out", f"job_m{mode}.bin")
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
    ap.add_argument("--cols", type=int, default=64)
    ap.add_argument("--seed", type=int, default=0)
    ap.add_argument("--mode", type=int, default=-1, help="-1 表示三种模式全测")
    args = ap.parse_args()
    rng = np.random.default_rng(args.seed)

    modes = [0, 1, 2] if args.mode < 0 else [args.mode]
    ok_all = True
    for mode in modes:
        if mode == 0:
            w = rng.integers(-128, 128, size=(args.rows, args.cols),
                             dtype=np.int16).astype(np.int8)
            x = rng.integers(-128, 128, size=args.cols,
                             dtype=np.int16).astype(np.int8)
            tag = "vdot.vv"
        elif mode == 1:
            # W4A8：权重 int4，激活 int8（限制在 ±119 以内保证 nibble 分解精确）
            w = rng.integers(-8, 8, size=(args.rows, args.cols),
                             dtype=np.int16).astype(np.int8)
            x = rng.integers(-119, 120, size=args.cols,
                             dtype=np.int16).astype(np.int8)
            tag = "vdot4x2.vv"
        else:
            w = rng.integers(-1, 2, size=(args.rows, args.cols),
                             dtype=np.int16).astype(np.int8)
            x = rng.integers(-128, 128, size=args.cols,
                             dtype=np.int16).astype(np.int8)
            tag = "vtdot.vv"
        got = run_vdot(w, x, mode)
        ref = (w.astype(np.int32) @ x.astype(np.int32)).astype(np.int32)
        ok = np.array_equal(got, ref)
        ok_all &= ok
        print(f"{tag:12s} {'PASS' if ok else 'FAIL'}  m={args.rows} k={args.cols}")
        if not ok:
            bad = np.flatnonzero(got != ref)[:5]
            for i in bad:
                print(f"  row {i}: nemu={got[i]} ref={ref[i]}")
    return 0 if ok_all else 1


if __name__ == "__main__":
    raise SystemExit(main())
