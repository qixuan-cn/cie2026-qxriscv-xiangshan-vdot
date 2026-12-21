"""vdotlang.kernels.lib —— host 侧（numpy）帮助函数。

这些函数在 **host** 上跑，不在 kernel 的 trace 里：vdot 指令只做整数 MAC，
浮点的 RMSNorm / SiLU / 量化都在进 kernel 之前完成。
"""
from __future__ import annotations

import numpy as np


def rmsnorm(x, gamma=None, eps: float = 1e-5):
    """RMSNorm：x / sqrt(mean(x^2) + eps) * gamma（float32）。"""
    a = np.asarray(x, dtype=np.float32)
    rms = np.sqrt(np.mean(a * a) + eps)
    y = a / rms
    if gamma is not None:
        y = y * np.asarray(gamma, dtype=np.float32)
    return y


def silu(x):
    """SiLU / Swish：x * sigmoid(x)。"""
    a = np.asarray(x, dtype=np.float32)
    return a / (1.0 + np.exp(-a))


def quantize_i8(x, scale=None):
    """对称量化到 int8，返回 (q, scale)。"""
    a = np.asarray(x, dtype=np.float32)
    if scale is None:
        amax = float(np.max(np.abs(a))) if a.size else 0.0
        scale = amax / 127.0 if amax > 0 else 1.0
    q = np.rint(a / scale).clip(-128, 127).astype(np.int8)
    return q, scale


def pack_int4(q: np.ndarray) -> np.ndarray:
    """把 int4 值（-8..7）按低 nibble 在前打包成字节数组。"""
    a = np.asarray(q).reshape(-1).astype(np.int8) & 0xF
    if a.size % 2:
        a = np.concatenate([a, np.zeros(1, dtype=np.int8)])
    lo = a[0::2] & 0xF
    hi = (a[1::2] & 0xF) << 4
    return (lo | hi).astype(np.int8)


def pack_ternary(w: np.ndarray) -> np.ndarray:
    """三值权重打包：-1/0/+1 → 2-bit 码（0→00、+1→01、-1→10），每字节 4 个码。"""
    a = np.asarray(w).reshape(-1).astype(np.int8)
    code = np.where(a > 0, 1, np.where(a < 0, 2, 0)).astype(np.uint8)
    if code.size % 4:
        code = np.concatenate([code, np.zeros(4 - code.size % 4, dtype=np.uint8)])
    out = (code[0::4] | (code[1::4] << 2) | (code[2::4] << 4) | (code[3::4] << 6)).astype(np.uint8)
    return out.view(np.int8)
