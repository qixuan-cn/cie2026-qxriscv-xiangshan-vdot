"""INT8 量化与 safetensors 读取。

量化口径与 NEMU 裸机 vdot 内核严格一致：
  - 权重按输出通道（行）对称量化到 int8，范围 [-127, 127]，每行一个 scale；
  - 激活按 token 向量对称量化到 int8，范围 [-127, 127]，每向量一个 scale；
  - 点积使用 int8 x int8 -> int32 累加（即 vdot8 的算术）；
  - 反量化：y = acc * (x_scale * w_scale)。
"""
from __future__ import annotations

import json
import mmap
import struct

import numpy as np


class SafeTensors:
    """按需读取 safetensors（支持 BF16/F16/F32），返回 float32 视图。"""

    def __init__(self, path: str):
        self.path = path
        self._f = open(path, "rb")
        n = struct.unpack("<Q", self._f.read(8))[0]
        self.header = json.loads(self._f.read(n))
        self.data_off = 8 + n
        self._mm = mmap.mmap(self._f.fileno(), 0, access=mmap.ACCESS_READ)

    def names(self):
        return [k for k in self.header if k != "__metadata__"]

    def get(self, name: str) -> np.ndarray:
        info = self.header[name]
        b, e = info["data_offsets"]
        dt = info["dtype"]
        shape = info["shape"]
        count = e - b
        if dt == "F32":
            arr = np.frombuffer(self._mm, dtype="<f4", count=count // 4, offset=self.data_off + b)
        elif dt == "BF16":
            u16 = np.frombuffer(self._mm, dtype="<u2", count=count // 2, offset=self.data_off + b)
            arr = (u16.astype(np.uint32) << 16).view(np.float32)
        elif dt == "F16":
            arr = np.frombuffer(self._mm, dtype="<f2", count=count // 2, offset=self.data_off + b).astype(np.float32)
        else:
            raise ValueError(f"unsupported dtype {dt} for {name}")
        return np.ascontiguousarray(arr.reshape(shape), dtype=np.float32)


def quantize_weights_rowwise(w: np.ndarray):
    """float32 [m,k] -> (int8 [m,k], float32 scale [m])。"""
    w = np.asarray(w, dtype=np.float32)
    amax = np.maximum(np.max(np.abs(w), axis=1), 1e-8)
    scale = (amax / 127.0).astype(np.float32)
    q = np.clip(np.rint(w / scale[:, None]), -127, 127).astype(np.int8)
    return q, scale


def quantize_activation(x: np.ndarray):
    """float32 [...,k] -> (int8 [...], float32 scale [...])，按最后一维。"""
    x = np.asarray(x, dtype=np.float32)
    amax = np.maximum(np.max(np.abs(x), axis=-1), 1e-8)
    scale = (amax / 127.0).astype(np.float32)
    q = np.clip(np.rint(x / np.expand_dims(scale, -1)), -127, 127).astype(np.int8)
    return q, scale


def quantize_activation_w4a8(x: np.ndarray):
    """float32 [...,k] -> (int8 值域 [-119,119], float32 scale [...])，按最后一维。

    vdot4x2.vv 的两个源操作数都按 4-bit nibble 解释，做不到真正的 W4A8；
    这里用“高低 nibble 分解”把 8-bit 激活无损拆成两个 4-bit 有符号数：
        a = 16*ah + al,  ah = (a+8)>>4 ∈ [-7,7], al = a-16*ah ∈ [-8,7]
    为保证 ah 不越界，激活级别限制在 [-119,119]（16*7+7=119）。
    这样 16*dot(w,ah) + dot(w,al) 与 int4 权重 x int8 激活逐位等价。
    """
    x = np.asarray(x, dtype=np.float32)
    amax = np.maximum(np.max(np.abs(x), axis=-1), 1e-8)
    scale = (amax / 119.0).astype(np.float32)
    q = np.clip(np.rint(x / np.expand_dims(scale, -1)), -119, 119).astype(np.int8)
    return q, scale


def split_int8_to_nibbles(levels: np.ndarray):
    """int8 [...，值域 [-119,119]] -> (ah, al)，均 ∈ [-8,7]，满足 a = 16*ah + al。"""
    a = np.asarray(levels, dtype=np.int16)
    ah = (a + 8) >> 4
    al = a - (ah << 4)
    return ah.astype(np.int8), al.astype(np.int8)


def quantize_weights_int4_rowwise(w: np.ndarray):
    """float32 [m,k] -> (int8 [m,k] 值域 [-7,7], float32 scale [m])。"""
    w = np.asarray(w, dtype=np.float32)
    amax = np.maximum(np.max(np.abs(w), axis=1), 1e-8)
    scale = (amax / 7.0).astype(np.float32)
    q = np.clip(np.rint(w / scale[:, None]), -7, 7).astype(np.int8)
    return q, scale


def quantize_weights_ternary_rowwise(w: np.ndarray):
    """BitNet b1.58 风格：float32 [m,k] -> (int8 值域 {-1,0,1}, float32 scale [m])。

    scale 取按行绝对值均值（术语 absmean），再对 w/scale 四舍五入到 {-1,0,1}。
    """
    w = np.asarray(w, dtype=np.float32)
    scale = np.maximum(np.mean(np.abs(w), axis=1), 1e-8).astype(np.float32)
    q = np.clip(np.rint(w / scale[:, None]), -1, 1).astype(np.int8)
    return q, scale


def pack_int4(levels: np.ndarray) -> np.ndarray:
    """int8 [...,k]（k 偶数，值域 [-8,7]）-> uint8 [...,k//2]。

    字节 b 的低 nibble = 第 2b 个元素，高 nibble = 第 2b+1 个元素，
    与 vdot4x2.vv 的 nibble 编号一致。
    """
    lv = (np.asarray(levels, dtype=np.int16) & 0xF).astype(np.uint8)
    return (lv[..., 0::2] | (lv[..., 1::2] << 4)).astype(np.uint8)


def pack_ternary(levels: np.ndarray) -> np.ndarray:
    """int8 [...,k]（k 为 4 的倍数，值域 {-1,0,1}）-> uint8 [...,k//4]。

    码值：+1 -> 01，-1 -> 10，0 -> 00；第 i 个码在 bits[2i+1:2i]，
    与 vtdot.vv 的码布局一致。
    """
    lv = np.asarray(levels, dtype=np.int8)
    c = np.zeros(lv.shape, dtype=np.uint8)
    c[lv > 0] = 1
    c[lv < 0] = 2
    return (c[..., 0::4] | (c[..., 1::4] << 2) | (c[..., 2::4] << 4)
            | (c[..., 3::4] << 6)).astype(np.uint8)
