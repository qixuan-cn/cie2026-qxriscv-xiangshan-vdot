#!/usr/bin/env python3
"""QAT 三值化小实验（VDOT-LLM 未闭环项：三值化需要三值感知训练）

实验：
  1. 合成任务：x ∈ {-1,+1}^64，标签 = 一个随机 teacher MLP(64→32→8) 的 argmax
  2. 训练 float MLP（64→32→8，ReLU）
  3. PTQ：把 float 权重直接三值化（sign）→ 精度
  4. QAT：STE 训练三值权重 → 精度
  5. 用 vdotlang 的 gemv_ternary（vtdot.vv）跑 QAT 模型第一层，与 numpy 逐位比对

用法： python3 examples/qat_ternary_mlp.py
"""
import os
import sys

import numpy as np

_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, _ROOT)

from vdotlang import Buffer                                  # noqa: E402
from vdotlang.kernels import gemv                            # noqa: E402
from vdotlang.kernels.lib import pack_ternary                # noqa: E402

rng = np.random.default_rng(20261225)


def make_data(n=3000, d=64, c=8):
    # 线性 teacher：y = argmax(x @ Wt) —— 学生用 2 层 MLP 去学
    x = rng.integers(0, 2, size=(n, d)).astype(np.float32) * 2 - 1
    Wt = rng.normal(scale=0.3, size=(d, c)).astype(np.float32)
    y = np.argmax(x @ Wt, axis=1)
    return x, y


def ternarize(W):
    # 三值 + 每张量 scale（BitNet 做法：alpha = mean(|W|)）
    a = float(np.mean(np.abs(W))) + 1e-8
    return (np.sign(W) * a).astype(np.float32)


class MLP:
    def __init__(self, d=64, h=64, c=8):
        self.W1 = (rng.normal(scale=0.1, size=(d, h))).astype(np.float32)
        self.b1 = np.zeros(h, np.float32)
        self.W2 = (rng.normal(scale=0.1, size=(h, c))).astype(np.float32)
        self.b2 = np.zeros(c, np.float32)

    def forward(self, x, ternary=False):
        W1 = ternarize(self.W1) if ternary else self.W1
        W2 = ternarize(self.W2) if ternary else self.W2
        z1 = x @ W1 + self.b1
        a1 = np.maximum(z1, 0)
        z2 = a1 @ W2 + self.b2
        return z1, a1, z2

    def acc(self, x, y, ternary=False):
        _, _, z2 = self.forward(x, ternary)
        return float((z2.argmax(1) == y).mean())


def train(model, x, y, epochs=60, lr=0.05, ternary=False, batch=256):
    n = len(x)
    for ep in range(epochs):
        idx = rng.permutation(n)
        for s in range(0, n, batch):
            b = idx[s:s + batch]
            xb, yb = x[b], y[b]
            z1, a1, z2 = model.forward(xb, ternary)
            # softmax CE
            z2 = z2 - z2.max(1, keepdims=True)
            p = np.exp(z2); p /= p.sum(1, keepdims=True)
            dz2 = p.copy()
            dz2[np.arange(len(b)), yb] -= 1.0
            dz2 /= len(b)
            W2 = ternarize(model.W2) if ternary else model.W2
            dW2 = a1.T @ dz2
            db2 = dz2.sum(0)
            da1 = dz2 @ W2.T
            dz1 = da1 * (z1 > 0)
            W1 = ternarize(model.W1) if ternary else model.W1
            dW1 = xb.T @ dz1
            db1 = dz1.sum(0)
            model.W1 -= lr * dW1; model.b1 -= lr * db1
            model.W2 -= lr * dW2; model.b2 -= lr * db2
    return model


def main():
    x, y = make_data()
    xtr, ytr, xte, yte = x[:2000], y[:2000], x[2000:], y[2000:]

    m = train(MLP(), xtr, ytr, ternary=False, epochs=120, lr=0.1)
    print(f"[float]   test acc = {m.acc(xte, yte, ternary=False):.3f}")

    ptq = m.acc(xte, yte, ternary=True)
    print(f"[PTQ]     float 权重直接三值化 test acc = {ptq:.3f}")

    q = MLP()
    q.W1, q.b1, q.W2, q.b2 = m.W1.copy(), m.b1.copy(), m.W2.copy(), m.b2.copy()
    train(q, xtr, ytr, ternary=True, lr=0.1, epochs=300)
    qat = q.acc(xte, yte, ternary=True)
    print(f"[QAT]     STE 训练三值权重 test acc = {qat:.3f}")

    # ---- 用 vtdot（vdotlang gemv_ternary）跑 QAT 模型第一层
    W1t = ternarize(q.W1)                       # (64,32) 三值
    K, N = W1t.shape
    wt = W1t.T.astype(np.int8)                  # (32,64) 每行一个输出通道
    wp = pack_ternary(wt)
    xi = xte[:4].astype(np.int8)
    ok = True
    for t in range(4):
        r = gemv.gemv_ternary.run(
            x=Buffer("x", "int8", (K,), data=xi[t]),
            wp=Buffer("wp", "int8", (K // 4 * N,), data=wp),
            out=Buffer("out", "int32", (2 * N,)), backend="ref")
        got = np.array(r.sim["out"], dtype=np.int64)
        got = got[0::2] + got[1::2]              # r0 + r1 = 整行点积
        exp = (xi[t].astype(np.int32) @ wt.T.astype(np.int32))
        if not np.array_equal(got, exp):
            ok = False
            print("  mismatch sample", t, got[:4], exp[:4])
    print(f"[vtdot]   gemv_ternary(QAT W1) 与 numpy 逐位一致: {ok}")
    print(f"\n结论：float={m.acc(xte, yte):.3f}  PTQ={ptq:.3f}  QAT={qat:.3f}")


if __name__ == "__main__":
    main()
