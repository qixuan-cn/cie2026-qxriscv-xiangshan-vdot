# QAT 三值化小实验（VDOT-LLM 未闭环项：三值化需要三值感知训练）

> 提交版：2026-12-26。对应整体设计中的“VDOT-LLM 三值化应用验证”环节。

> 日期：2026-12-25；脚本：`examples/qat_ternary_mlp.py`
> 复跑：`python3 examples/qat_ternary_mlp.py`

## 1. 背景

VDOT-LLM 的三值（BitNet 1.58）路径之前只证明了**指令可用**（`vtdot.vv` 逐位正确），
但把**现成 float 模型直接三值化**会崩——文档里写的是「需要三值感知训练（QAT）」。
本实验补上这一块的最小闭环：**PTQ 掉点 → QAT 恢复 → vtdot 推理与 numpy 逐位一致**。

## 2. 实验设置

| 项 | 值 |
|---|---|
| 任务 | 合成数据：x ∈ {-1,+1}^64，标签 = 线性 teacher（`argmax(x @ Wt)`，8 类） |
| 模型 | 2 层 MLP：64 → 64 → 8（ReLU） |
| 训练 | 2000 训练 / 1000 测试，SGD，交叉熵 |
| 三值化 | `sign(W) * alpha`，`alpha = mean(|W|)`（每张量 scale，BitNet 做法） |
| QAT | STE（直通估计）：前向用三值权重，反向用 `dL/dW` 直接更新 |
| 推理 | `vdotlang.kernels.gemv.gemv_ternary`（`vtdot.vv`），与 numpy 逐位比对 |

## 3. 结果（2026-12-25，本机）

```
[float]   test acc = 0.881
[PTQ]     float 权重直接三值化 test acc = 0.590
[QAT]     STE 训练三值权重 test acc = 0.687
[vtdot]   gemv_ternary(QAT W1) 与 numpy 逐位一致: True

结论：float=0.881  PTQ=0.590  QAT=0.687
```

| 口径 | 准确率 | 相对 float |
|---|---|---|
| float（基线） | 0.881 | — |
| **PTQ**（直接三值化） | 0.590 | −0.291 |
| **QAT**（STE 训练） | 0.687 | −0.194（比 PTQ **+0.097**） |

- 结论：**三值化必须 QAT**（PTQ 掉 29 个点），QAT 能拉回约 10 个点；
  但仍达不到 float 水平——与文档中「不宣称现成模型可直接三值化」一致。
- `vtdot` 推理：`gemv_ternary` 的 `r0+r1` 与 `x @ W1^T` 逐位一致（4 个样本 × 64×64）。

## 4. 诚实边界

- 这是**合成任务上的小实验**（64 维、8 类），不是 Qwen2.5-0.5B 的三值化；
  真实模型的三值化需要真正的 QAT 训练流程（GPU、超参、数据）。
- 只做了**权重**三值化，激活仍是 int8（vtdot 的输入）。
- 没有做训练时长/学习率的系统搜索，数字只用于证明「PTQ vs QAT」的方向性差异。
