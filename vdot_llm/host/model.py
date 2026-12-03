"""Qwen2 的 NumPy 推理实现。

transformer 控制流（embedding / RMSNorm / RoPE / GQA attention / SwiGLU / KV cache /
lm_head）全部用 NumPy 完成；所有线性层走 INT8 量化，算术口径与 NEMU 裸机 vdot 内核一致。

两种计算后端：
  - numpy：在宿主 CPU 上用 int32 累加，等价于 vdot8 的算术；
  - nemu ：每个线性层分块后真正送入 NEMU 执行 vdot8 内核（慢，但为真实指令执行）。
"""
from __future__ import annotations

import json
import math
import os
import sys

import numpy as np

_HERE = os.path.dirname(os.path.abspath(__file__))
_ROOT = os.path.dirname(os.path.dirname(_HERE))
_TOOLS = os.path.join(_ROOT, "vdot_llm", "tools")

from quant import (  # noqa: E402
    SafeTensors,
    quantize_activation,
    quantize_activation_w4a8,
    quantize_weights_int4_rowwise,
    quantize_weights_rowwise,
    quantize_weights_ternary_rowwise,
)

# 权重格式 -> (NEMU 内核 mode, 每行字节数相对 in_dim 的比例)
_WEIGHT_MODE = {"int8": (0, 1), "int4": (1, 2), "ternary": (2, 4)}


def _load_run_vdot():
    if _TOOLS not in sys.path:
        sys.path.insert(0, _TOOLS)
    from nemu_vdot import run_vdot  # noqa

    return run_vdot


class QLinear:
    """量化线性层。权重按行量化，激活按 token 向量量化。

    weight_quant:
      int8    vdot.vv     权重 int8，K=8/组
      int4    vdot4x2.vv  权重 int4（每行一个 scale），K=16/组
      ternary vtdot.vv    权重三值 {-1,0,1}（absmean scale），K=16/组
    vdot4x2.vv 的两个源操作数都按 4-bit 解释；int4 模式下把 int8 激活按
    “高低 nibble 分解”成两个 4-bit 流（a = 16*ah + al），得到 W4A8 口径；
    int8 / ternary 模式的激活保持 int8。
    三种口径的整数累加均为 level(激活) x level(权重) -> int32，
    反量化 y = acc * (x_scale * w_scale)，与裸机内核逐位一致。
    """

    def __init__(self, name, weight, bias=None, backend="numpy", act_quant="int8",
                 weight_quant="int8"):
        self.name = name
        self.weight_quant = weight_quant
        if act_quant == "none":  # 调试用：保留原始 float32 权重
            self.w_f32 = np.asarray(weight, dtype=np.float32)
            self.w_i8 = None
            self.w_scale = None
            self.out_dim, self.in_dim = self.w_f32.shape
        else:
            self.w_f32 = None
            if weight_quant == "int4":
                self.w_i8, self.w_scale = quantize_weights_int4_rowwise(weight)
            elif weight_quant == "ternary":
                self.w_i8, self.w_scale = quantize_weights_ternary_rowwise(weight)
            else:
                self.w_i8, self.w_scale = quantize_weights_rowwise(weight)
            self.out_dim = int(self.w_i8.shape[0])
            self.in_dim = int(self.w_i8.shape[1])
        self.bias = None if bias is None else np.asarray(bias, dtype=np.float32)
        self.backend = backend
        self.act_quant = act_quant
        self.recorder = None  # callable(name, x_float)

    def _quant_act(self, x2: np.ndarray):
        """按权重格式选择激活量化口径：int4 模式为 W4A8（nibble 分解），其余为 A8。"""
        if self.weight_quant == "int4":
            return quantize_activation_w4a8(x2)
        return quantize_activation(x2)

    def __call__(self, x: np.ndarray) -> np.ndarray:
        orig = x.shape
        x2 = np.asarray(x, dtype=np.float32).reshape(-1, orig[-1])
        n = x2.shape[0]
        if self.recorder is not None:
            self.recorder(self.name, x2)

        out = np.empty((n, self.out_dim), dtype=np.float32)
        if self.act_quant == "none":
            chunk = 8192
            for s in range(0, self.out_dim, chunk):
                e = min(s + chunk, self.out_dim)
                out[:, s:e] = x2 @ self.w_f32[s:e].T
        elif self.backend == "nemu":
            self._run_nemu(x2, out)
        else:
            if self.act_quant == "int8":
                x_i8, x_scale = self._quant_act(x2)
            else:
                x_i8, x_scale = None, None
            chunk = 8192
            for s in range(0, self.out_dim, chunk):
                e = min(s + chunk, self.out_dim)
                w = self.w_i8[s:e]
                if self.act_quant == "int8":
                    acc = x_i8.astype(np.int32) @ w.astype(np.int32).T
                    out[:, s:e] = acc.astype(np.float32) * (x_scale[:, None] * self.w_scale[None, s:e])
                else:  # 仅权重 int8、激活 float，用于对照模型实现是否正确
                    wf = w.astype(np.float32) * self.w_scale[s:e, None]
                    out[:, s:e] = x2 @ wf.T
        if self.bias is not None:
            out += self.bias[None, :]
        return out.reshape(*orig[:-1], self.out_dim)

    def _run_nemu(self, x2: np.ndarray, out: np.ndarray):
        run_vdot = _load_run_vdot()
        x_i8, x_scale = self._quant_act(x2)
        mode, div = _WEIGHT_MODE.get(self.weight_quant, (0, 1))
        row_bytes = max(1, self.in_dim // div)
        # NEMU 裸机 RAM 约 8 MiB，job 区从 0x80010000 起，按每行字节数计算分块行数。
        chunk = max(8, 6_000_000 // row_bytes)
        chunk = min(chunk, self.out_dim)
        for s in range(0, self.out_dim, chunk):
            e = min(s + chunk, self.out_dim)
            w = self.w_i8[s:e]
            ws = self.w_scale[s:e]
            for t in range(x2.shape[0]):
                acc = run_vdot(w, x_i8[t], mode)  # int32 [e-s]
                out[t, s:e] = acc.astype(np.float32) * (x_scale[t] * ws)


def _rmsnorm(x: np.ndarray, w: np.ndarray, eps: float) -> np.ndarray:
    x = np.asarray(x, dtype=np.float32)
    var = np.mean(x * x, axis=-1, keepdims=True)
    return (x / np.sqrt(var + eps)) * w


def _softmax(x: np.ndarray, axis: int) -> np.ndarray:
    m = np.max(x, axis=axis, keepdims=True)
    e = np.exp(x - m)
    return e / np.sum(e, axis=axis, keepdims=True)


def _silu(x: np.ndarray) -> np.ndarray:
    return x / (1.0 + np.exp(-x))


class Qwen2Model:
    def __init__(self, model_dir: str, backend: str = "numpy", act_quant: str = "int8",
                 max_pos: int = 4096, weight_quant: str = "int8"):
        with open(os.path.join(model_dir, "config.json")) as f:
            cfg = json.load(f)
        self.cfg = cfg
        self.hidden = cfg["hidden_size"]
        self.n_layers = cfg["num_hidden_layers"]
        self.n_heads = cfg["num_attention_heads"]
        self.n_kv = cfg["num_key_value_heads"]
        self.head_dim = self.hidden // self.n_heads
        self.eps = float(cfg["rms_norm_eps"])
        self.rope_theta = float(cfg.get("rope_theta", 1e6))
        self.backend = backend
        self.act_quant = act_quant
        self.weight_quant = weight_quant
        self.recorder = None

        st = SafeTensors(os.path.join(model_dir, "model.safetensors"))
        wq = dict(weight_quant=weight_quant)
        self.embed = QLinear("embed_tokens", st.get("model.embed_tokens.weight"),
                             backend=backend, act_quant=act_quant, **wq)
        self.layers = []
        for i in range(self.n_layers):
            p = f"model.layers.{i}"
            self.layers.append(
                {
                    "input_norm": st.get(f"{p}.input_layernorm.weight"),
                    "post_norm": st.get(f"{p}.post_attention_layernorm.weight"),
                    "q": QLinear(f"{p}.self_attn.q_proj", st.get(f"{p}.self_attn.q_proj.weight"),
                                 st.get(f"{p}.self_attn.q_proj.bias"), backend=backend,
                                 act_quant=act_quant, **wq),
                    "k": QLinear(f"{p}.self_attn.k_proj", st.get(f"{p}.self_attn.k_proj.weight"),
                                 st.get(f"{p}.self_attn.k_proj.bias"), backend=backend,
                                 act_quant=act_quant, **wq),
                    "v": QLinear(f"{p}.self_attn.v_proj", st.get(f"{p}.self_attn.v_proj.weight"),
                                 st.get(f"{p}.self_attn.v_proj.bias"), backend=backend,
                                 act_quant=act_quant, **wq),
                    "o": QLinear(f"{p}.self_attn.o_proj", st.get(f"{p}.self_attn.o_proj.weight"),
                                 backend=backend, act_quant=act_quant, **wq),
                    "gate": QLinear(f"{p}.mlp.gate_proj", st.get(f"{p}.mlp.gate_proj.weight"),
                                    backend=backend, act_quant=act_quant, **wq),
                    "up": QLinear(f"{p}.mlp.up_proj", st.get(f"{p}.mlp.up_proj.weight"),
                                  backend=backend, act_quant=act_quant, **wq),
                    "down": QLinear(f"{p}.mlp.down_proj", st.get(f"{p}.mlp.down_proj.weight"),
                                    backend=backend, act_quant=act_quant, **wq),
                }
            )
        self.final_norm = st.get("model.norm.weight")
        self._set_recorder(self.recorder)
        self._build_rope(max_pos)

    def _set_recorder(self, rec):
        self.embed.recorder = rec
        for layer in self.layers:
            for key in ("q", "k", "v", "o", "gate", "up", "down"):
                layer[key].recorder = rec

    def set_recorder(self, rec):
        self.recorder = rec
        self._set_recorder(rec)

    def set_backend(self, backend: str):
        """切换计算后端（用于“NumPy 预填充 + NEMU 解码”的混合演示）。"""
        self.backend = backend
        self.embed.backend = backend
        for layer in self.layers:
            for key in ("q", "k", "v", "o", "gate", "up", "down"):
                layer[key].backend = backend

    def _build_rope(self, max_pos: int):
        hd = self.head_dim
        inv_freq = 1.0 / (self.rope_theta ** (np.arange(0, hd, 2, dtype=np.float32) / hd))
        pos = np.arange(max_pos, dtype=np.float32)[:, None]
        freqs = pos * inv_freq[None, :]  # [P, hd/2]
        emb = np.concatenate([freqs, freqs], axis=-1)  # [P, hd]
        self.rope_cos = np.cos(emb).astype(np.float32)
        self.rope_sin = np.sin(emb).astype(np.float32)

    def _rope(self, x: np.ndarray, cos: np.ndarray, sin: np.ndarray) -> np.ndarray:
        # x: [T, H, hd]，cos/sin: [T, 1, hd]
        half = self.head_dim // 2
        x1 = x[..., :half]
        x2 = x[..., half:]
        rot = np.concatenate([-x2, x1], axis=-1)
        return x * cos + rot * sin

    def embed_ids(self, ids: np.ndarray) -> np.ndarray:
        ids = np.asarray(ids, dtype=np.int64).reshape(-1)
        if self.embed.w_f32 is not None:
            return self.embed.w_f32[ids]
        return self.embed.w_i8[ids].astype(np.float32) * self.embed.w_scale[ids][:, None]

    def forward(self, ids, caches=None, start_pos: int = 0):
        """ids: [T] token id；返回 (last_logits [vocab], caches)。"""
        ids = np.asarray(ids, dtype=np.int64).reshape(-1)
        T = ids.shape[0]
        H, KV, hd = self.n_heads, self.n_kv, self.head_dim
        h = self.embed_ids(ids)
        if caches is None:
            caches = [{"k": None, "v": None} for _ in range(self.n_layers)]
        cos = self.rope_cos[start_pos:start_pos + T][:, None, :]
        sin = self.rope_sin[start_pos:start_pos + T][:, None, :]

        for li, layer in enumerate(self.layers):
            x = _rmsnorm(h, layer["input_norm"], self.eps)
            q = layer["q"](x).reshape(T, H, hd)
            k = layer["k"](x).reshape(T, KV, hd)
            v = layer["v"](x).reshape(T, KV, hd)
            q = self._rope(q, cos, sin)
            k = self._rope(k, cos, sin)

            if caches[li]["k"] is not None:
                k_all = np.concatenate([caches[li]["k"], k], axis=0)
                v_all = np.concatenate([caches[li]["v"], v], axis=0)
            else:
                k_all, v_all = k, v
            caches[li]["k"], caches[li]["v"] = k_all, v_all
            S = k_all.shape[0]

            rep = H // KV
            k_rep = np.repeat(k_all, rep, axis=1)  # [S, H, hd]
            v_rep = np.repeat(v_all, rep, axis=1)
            scores = np.einsum("thd,shd->hts", q, k_rep) / math.sqrt(hd)
            if T > 1:
                base = S - T
                mask = np.triu(np.ones((T, S), dtype=bool), k=base + 1)
                scores = np.where(mask[None, :, :], -np.inf, scores)
            probs = _softmax(scores, axis=-1)
            attn = np.einsum("hts,shd->thd", probs, v_rep).reshape(T, H * hd)
            h = h + layer["o"](attn)

            x2 = _rmsnorm(h, layer["post_norm"], self.eps)
            g = layer["gate"](x2)
            u = layer["up"](x2)
            h = h + layer["down"](_silu(g) * u)

        h = _rmsnorm(h, self.final_norm, self.eps)
        logits = self.lm_head(h[-1:])[0]
        return logits, caches

    def lm_head(self, h: np.ndarray) -> np.ndarray:
        # 与 embedding 绑定（tie_word_embeddings=true）
        return self.embed(h)
