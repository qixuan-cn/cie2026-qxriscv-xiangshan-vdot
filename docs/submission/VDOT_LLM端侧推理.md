# VDOT-LLM：用自定义 vdot 指令运行 Qwen2.5-0.5B-Instruct

本文件对应仓库 `vdot-llm` 分支（已合入 `main`），记录在既有 `vdot.vv` 指令与 NEMU 语义扩展之上，
承载一个小千问模型（Qwen2.5-0.5B-Instruct）线性层计算的完整实验：量化口径、裸机内核、
NEMU 真实指令执行、逐位验证与端到端生成结果。

> 诚实边界（请先阅读）
>
> - Transformer 控制流（embedding / RMSNorm / RoPE / GQA attention / SwiGLU / KV cache /
>   lm_head）在宿主侧由 NumPy 完成；**所有线性层使用 INT8 量化，算术口径与 `vdot8` 内核完全一致**。
> - NEMU 裸机内核**真实执行** `vdot.vv`，已在**真实 Qwen 权重与真实激活**上逐位比对通过
>   （`max_abs_diff = 0`）。
> - 完整模型权重约 943 MiB，**无法**一次性装入 NEMU 8 MiB 的裸机 RAM，因此并非
>   “整模型在 NEMU 内一次性跑完”。采用“NumPy 预填充 + 解码步按步路由到 NEMU”的方式：
>   解码阶段每个线性层的矩阵-向量乘在 NEMU 上逐条执行 `vdot.vv`（实测约 63 s/token）。
> - INT8 W8A8 量化在顶层 token 上与原模型一致，但长文本的流畅度与事实性会低于原模型。
> - 模型权重不随提交包分发，仅提供可复现的下载与运行步骤。

## 1. 目标与定位

赛题核心是自定义向量点积指令 `vdot.vv`（INT8，单指令完成 8 组乘累加，结果写 32 位累加器）。
前三阶段已用单元回归、NEMU 协同仿真与 RTL 等价证明该指令的正确性与性能；
本实验进一步回答一个系统性问题：**这条指令能否真正承载一个大语言模型的推理工作负载**。

选择 Qwen2.5-0.5B-Instruct 作为目标模型：它是结构完整的现代 decoder-only Transformer
（GQA、RoPE、SwiGLU、RMSNorm、KV cache），参数量适中（约 0.5B），且带有对话模板，
可以在不引入采样随机性的前提下用贪心解码做可复现的端到端演示。

## 2. 系统结构

```
文本 ──tokenizer──► token ids
                       │
              ┌────────▼──────────┐
              │ Qwen2 前向控制流  │  NumPy：RMSNorm / RoPE / GQA / KV cache / SwiGLU
              └────────┬──────────┘
                       │  每个线性层 = W(int8, 按行量化) × x(int8, 按向量量化)
              ┌────────▼──────────┐
              │    vdot 后端      │
              │ numpy：int32 累加 │  ← 与 vdot8 算术等价的参考实现，用于预填充
              │ nemu ：裸机指令   │  ← 真实在 NEMU 上执行 vdot.vv，用于解码验证
              └────────┬──────────┘
                       │
                反量化 + argmax ──► 下一个 token（greedy）
```

- 宿主侧只实现与硬件无关的逐元素/归约算子，所有矩阵乘都收敛到 `QLinear`；
- `QLinear` 有三种口径：`int8`（W8A8，与 vdot 内核一致，默认）、`float`（仅权重量化，用于对照）、
  `none`（全 float32，用于定位实现错误）；
- `backend` 可在运行中切换：算完预填充后调用 `set_backend("nemu")`，解码步即路由到裸机内核。

## 3. 量化方案

| 对象 | 粒度 | 取值范围 | 缩放 |
| --- | --- | --- | --- |
| 权重 W | 输出通道（每行一个 scale） | 对称量化 [-127, 127] | `s_w = max(abs(row)) / 127` |
| 激活 x | 每个 token 向量一个 scale | 对称量化 [-127, 127] | `s_x = max(abs(x)) / 127` |
| 累加 | `int8 × int8 → int32` | 与 `vdot8` 指令一致 | — |
| 输出 | 反量化 | float32 | `y = acc × (s_x × s_w)` |

- `tie_word_embeddings = true`，`lm_head` 复用 `embed_tokens` 权重；
- `q_proj / k_proj / v_proj` 带 bias（已按 HF 权重加载），其余线性层无 bias；
- lm_head 分块计算（每块 8192 行），避免一次物化 151936 × 896 的 int32 中间结果。

模型关键超参：hidden 896、24 层、14 个注意力头、2 个 KV 头（head_dim 64）、
intermediate 4864、vocab 151936、rms_norm_eps 1e-6、rope_theta 1e6。

## 4. NEMU 裸机 vdot 内核

### 4.1 指令编码

- `vdot.vv`：`opcode = 0x57`、`funct3 = 000`、`funct6 = 111111`、`vm = 1`；
- 仅支持 `SEW = 8 / LMUL = 1 / vm = 1`；`vdot.vv v3, v1, v2` 机器码为 `0xFE2081D7`；
- 一次调用完成 8 组 `int8 × int8` 乘累加，结果写 `vd[31:0]`。

### 4.2 启动与内存布局

NEMU 裸机从 `0x80000000` 开始执行；向量指令要求 `mstatus.VS = Initial`，
因此在 `start.S` 中先置 `mstatus.VS = 0x200`，否则向量指令非法。

| 地址 | 内容 |
| --- | --- |
| `0x80000000` | 内核代码 `vdot_matvec.bin`（远小于 64 KiB） |
| `0x80010000` | job：24 字节头 + int8 权重 + int8 输入 + int32 输出 |
| UART `0x310B0000` | 结果输出（每行 8 位十六进制） |
| — | 退出用 `nemu_trap`（机器码 `0x0000006B`） |

job 头为 `<6I>(m, k, w_off, x_off, y_off, reserved)`；权重按 `[m, k]`，k 补齐到 8 的倍数；
内核按行调用 `vdot8` 累加，结果写回并通过 UART 输出，宿主侧解析为 int32。

### 4.3 分块

NEMU 裸机 RAM 约 8 MiB，job 区从 `0x80010000` 起。`nemu` 后端按
`chunk = max(8, 6_000_000 // in_dim)` 计算每次可放入的行数，再逐 token、逐块调用内核；
`lm_head` 同样分块，保证单次镜像不超过 RAM 上限。

## 5. 端到端生成结果

命令（NumPy 后端，INT8 / vdot 算术，贪心解码）：

```bash
build/pdfenv/bin/python vdot_llm/host/generate.py \
  --prompt "你好，请用一句话介绍你自己。" --max-new-tokens 24
```

实测输出：
```
prompt: 你好，请用一句话介绍你自己。
输出:   我是一个人工智能助手，可以帮助您解答问题、提供信息、处理任务等。
```

单 token 预测对照（INT8 与 float）：

| 输入 | INT8 top-1 | float top-1 |
| --- | --- | --- |
| `1+1=` | `2` | `2` |
| `The capital of France is` | ` Paris` | ` Paris` |
| `中国的首都是` | `北京`（top-3） | `北京`（top-3） |

宿主 CPU 上约 7.5–8.5 s/token（int32 累加，未做性能优化），17 个 token 端到端输出连贯中文。

## 6. NEMU 真实权重逐位验证

命令：

```bash
build/pdfenv/bin/python vdot_llm/tests/verify_nemu.py
```

脚本用 NumPy 后端完整前向一次，记录各线性层的**真实输入激活**，
再用该层**真实权重**构造 NEMU 镜像执行内核，与 NumPy int32 参考逐位比较：

| 层 | 行数 | k | max_abs_diff | NEMU 耗时 |
| --- | --- | --- | --- | --- |
| `layers.0.self_attn.q_proj` | 896 | 896 | 0 | 0.12 s |
| `layers.0.self_attn.o_proj` | 896 | 896 | 0 | 0.11 s |
| `layers.0.mlp.gate_proj` | 2048 | 896 | 0 | 0.23 s |
| `layers.12.mlp.down_proj` | 896 | 4864 | 0 | 0.51 s |
| `embed_tokens`（lm_head 行切片） | 4096 | 896 | 0 | 0.47 s |

结果 `RESULT: PASS`：真实权重与真实激活下，NEMU 的 `vdot` 结果与 NumPy int32 参考逐位一致。

## 7. 解码步在 NEMU 上执行

命令：

```bash
build/pdfenv/bin/python vdot_llm/host/generate.py \
  --prompt "你好，请用一句话介绍你自己。" --backend nemu --max-new-tokens 2
```

实测输出：
```
[prefill] 26 tokens, 110.64s (numpy)
[decode] 切换到 NEMU 后端，解码步将在裸机 vdot 内核上执行
[gen 01] id= 35946 '我'       (63.21s)
[gen 02] id=101909 '是一个'   (62.95s)
```

与 NumPy 后端生成的 token 序列完全一致（`我`、`是一个`），说明解码路径在 NEMU 上
逐 matvec 执行 `vdot.vv` 时结果正确。

## 8. 性能与开销

| 阶段 | 后端 | 耗时 |
| --- | --- | --- |
| 单层 matvec（896×896） | NEMU | 约 0.12 s |
| 单层 matvec（896×4864） | NEMU | 约 0.51 s |
| 预填充 26 token | NumPy | 约 110 s |
| 解码 1 token（全层） | NEMU | 约 63 s |
| 解码 1 token（全层） | NumPy | 约 8 s |

NEMU 上每个线性层对应一次进程启动与镜像加载，固定开销占主导；
单次内核本身只执行数百到数千条 `vdot.vv`。该数据用于证明**正确性**，不代表硬件性能。

## 9. 与赛题要求的对应

| 赛题要素 | 本实验的对应证据 |
| --- | --- |
| 自定义 vdot 指令 | 解码阶段每个线性层在 NEMU 上执行 `vdot.vv`（`0xFE2081D7`） |
| NEMU 语义扩展 | 内核与验证全部运行在 NEMU + vdot 扩展上 |
| INT8 量化推理 | 权重按行、激活按向量 INT8 对称量化，`int8×int8→int32` 累加 |
| 端侧 AI 大模型推理 | Qwen2.5-0.5B-Instruct 端到端生成连贯中文 |
| 可复现性 | 仓库提供下载、构建、生成、逐位验证脚本与原始日志 |

## 10. 复现步骤

```bash
# 0) 依赖：numpy、tokenizers；NEMU 与 RISC-V 工具链使用仓库内已有版本
# 1) 下载 Qwen2.5-0.5B-Instruct（约 943 MiB，权重不入库）
curl -L -o vdot_llm/models/qwen2.5-0.5b-instruct/model.safetensors \
  https://modelscope.cn/models/Qwen/Qwen2.5-0.5B-Instruct/resolve/master/model.safetensors

# 2) 构建 NEMU 裸机 vdot 内核
bash vdot_llm/runtime/build.sh

# 3) NumPy 后端端到端生成
build/pdfenv/bin/python vdot_llm/host/generate.py --prompt "你好，请用一句话介绍你自己。" --max-new-tokens 24

# 4) NEMU 真实权重逐位验证
build/pdfenv/bin/python vdot_llm/tests/verify_nemu.py

# 5) 解码步切到 NEMU 执行（较慢，适合演示 1~2 步）
build/pdfenv/bin/python vdot_llm/host/generate.py --backend nemu --max-new-tokens 2
```

## 11. 已知限制与后续

- 整模型无法驻留 NEMU 8 MiB 裸机 RAM（权重 943 MiB），当前为“NumPy 预填充 + 解码可按步路由 NEMU”；
- 逐 matvec 启动 NEMU 进程的固定开销大，完整解码约 63 s/token，仅适合演示与验证；
- 若要把整模型放进硬件或仿真，需要更大的片上存储或权重流式加载、把多 token 批量矩阵乘放进内核，
  或将线性层映射到具备片上权重缓存的加速器（可复用 RiscvTpu V1.5/V2 的 tile 级结构）；
- 量化可进一步采用分组量化与离群值处理，以改善长文本质量；
- 模型权重遵循 Qwen2.5 的 Apache-2.0 许可，不随提交包分发。
