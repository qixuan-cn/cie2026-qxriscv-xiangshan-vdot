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
