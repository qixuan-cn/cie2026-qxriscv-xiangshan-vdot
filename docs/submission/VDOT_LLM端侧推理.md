# VDOT-LLM：用自定义 vdot 指令运行 Qwen2.5-0.5B-Instruct

本文件对应仓库 `vdot-llm` 分支（已合入 `main`），记录在既有 vdot 指令族
（`vdot.vv` INT8 / `vdot4x2.vv` INT4 / `vtdot.vv` 三值）与 NEMU 语义扩展之上，
承载一个小千问模型（Qwen2.5-0.5B-Instruct）线性层计算的完整实验：量化口径、裸机内核、
NEMU 真实指令执行、逐位验证与端到端生成结果。

> 诚实边界（请先阅读）
>
> - Transformer 控制流（embedding / RMSNorm / RoPE / GQA attention / SwiGLU / KV cache /
>   lm_head）在宿主侧由 NumPy 完成；**线性层分别用 int8 / int4(W4A8) / 三值三种量化口径，
>   整数算术与对应裸机内核逐位一致**。
> - NEMU 裸机内核**真实执行** `vdot` 家族指令，已在**真实 Qwen 权重与真实激活**上对
>   **三种模式**逐位比对通过（`max_abs_diff = 0`）。
> - 完整模型权重约 943 MiB，**无法**一次性装入 NEMU 8 MiB 的裸机 RAM，因此并非
>   “整模型在 NEMU 内一次性跑完”。采用“NumPy 预填充 + 解码步按步路由到 NEMU”的方式：
>   解码阶段每个线性层的矩阵-向量乘在 NEMU 上逐条执行 `vdot.vv`（实测约 63 s/token）。
> - INT8 W8A8 量化在顶层 token 上与原模型一致，但长文本的流畅度与事实性会低于原模型。
> - **`vdot4x2.vv` 的两个源操作数都是 4-bit**（INT4×INT4）。为得到 W4A8，本实验把 int8 激活
>   按 `a = 16·ah + al` 无损拆成两个 4-bit 流，权重 nibble 只加载一次、被两个流复用；
>   即每 16 个元素发 2 条 `vdot4x2`，而非单条指令完成 W4A8。
> - **`vtdot.vv` 指令逐位正确，但对现成 Qwen2.5-0.5B 做后训练三值化会崩溃**（贪心输出空白）。
>   BitNet 类三值模型需要三值感知训练；本实验只证明指令可用，不宣称现成模型可直接三值化。
> - 模型权重不随提交包分发，仅提供可复现的下载与运行步骤。

## 1. 目标与定位

赛题核心是自定义向量点积指令族：`vdot.vv`（INT8，单指令 8 组乘累加，结果写 32 位累加器）、
`vdot4x2.vv`（INT4 打包，单指令 16 组，双结果）与 `vtdot.vv`（BitNet 三值，单指令 16 组，双结果）。
前三阶段已用单元回归、NEMU 协同仿真与 RTL 等价证明指令的正确性与性能；
本实验进一步回答一个系统性问题：**这些指令能否真正承载一个大语言模型的推理工作负载**。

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
                       │  每个线性层 = W(量化, 行 scale) × x(量化, 向量 scale)
              ┌────────▼──────────┐
              │    vdot 后端      │
              │ numpy：int32 累加 │  ← 与裸机内核算术等价的参考实现，用于预填充
              │ nemu ：裸机指令   │  ← 真实在 NEMU 上执行 vdot 家族指令，用于解码验证
              └────────┬──────────┘
                       │
                反量化 + argmax ──► 下一个 token（greedy）
```

- 宿主侧只实现与硬件无关的逐元素/归约算子，所有矩阵乘都收敛到 `QLinear`；
- `QLinear` 的 `weight_quant` 有 `int8`（默认）、`int4`（W4A8 nibble 分解）、`ternary`（三值）三种；
  `act_quant` 另有 `float`（仅权重量化，用于对照）与 `none`（全 float32，用于定位实现错误）；
- `backend` 可在运行中切换：算完预填充后调用 `set_backend("nemu")`，解码步即路由到裸机内核。

## 3. 量化方案

| 对象 | 粒度 | 取值范围 | 缩放 |
| --- | --- | --- | --- |
| int8 权重 W | 输出通道（每行一个 scale） | 对称量化 [-127, 127] | `s_w = max(abs(row)) / 127` |
| int4 权重 W | 输出通道 | 对称量化 [-7, 7]，nibble 打包 | `s_w = max(abs(row)) / 7` |
| 三值权重 W | 输出通道 | {-1, 0, 1}，2-bit 码打包 | `s_w = mean(abs(row))`（absmean） |
| int8 激活 x | 每个 token 向量一个 scale | 对称量化 [-127, 127] | `s_x = max(abs(x)) / 127` |
| int4 模式激活 x | 每个 token 向量 | 限制在 [-119, 119]，拆成 `ah/al` 两个 4-bit 流 | `s_x = max(abs(x)) / 119` |
| 累加 | 按模式 | `vdot`/`vdot4x2`/`vtdot` 的整数语义 | — |
| 输出 | 反量化 | float32 | `y = acc × (s_x × s_w)` |

- int4 模式的 `a = 16·ah + al`（`ah=(a+8)>>4`，`al=a-16·ah`，均 ∈[-8,7]）是精确分解，
  因此 `16·dot(w,ah) + dot(w,al)` 与“int4 权重 × int8 激活”逐位等价；限制 ±119 是为保证 `ah` 不越界；

- `tie_word_embeddings = true`，`lm_head` 复用 `embed_tokens` 权重；
- `q_proj / k_proj / v_proj` 带 bias（已按 HF 权重加载），其余线性层无 bias；
- lm_head 分块计算（每块 8192 行），避免一次物化 151936 × 896 的 int32 中间结果。

模型关键超参：hidden 896、24 层、14 个注意力头、2 个 KV 头（head_dim 64）、
intermediate 4864、vocab 151936、rms_norm_eps 1e-6、rope_theta 1e6。

## 4. NEMU 裸机 vdot 内核

### 4.1 指令编码

- 三条指令同为 `opcode = 0x57`、`funct3 = 000`、`vm = 1`，用 `funct6` 区分：
  - `111111` `vdot.vv`（INT8，K=8），`v3, v1, v2` = `0xFE2081D7`，结果写 `vd[31:0]`；
  - `111110` `vdot4x2.vv`（INT4，K=16，双结果），`v3, v1, v2` = `0xFA2081D7`，
    `vd[31:0]=r0`、`vd[63:32]=r1`；
  - `111101` `vtdot.vv`（三值，K=16，双结果），`v3, v1, v2` = `0xF62081D7`，双结果布局同上。
- 三者均仅支持 `SEW = 8 / LMUL = 1 / vm = 1`；RVV 向量装载没有立即数偏移，
  4 组展开时用 `addi` 推进地址（不能用 LMUL=4 一次装载，因为 `vdot` 只消费源寄存器低 VLEN 位）。

### 4.2 启动与内存布局

NEMU 裸机从 `0x80000000` 开始执行；向量指令要求 `mstatus.VS = Initial`，
因此在 `start.S` 中先置 `mstatus.VS = 0x200`，否则向量指令非法。

| 地址 | 内容 |
| --- | --- |
| `0x80000000` | 内核代码 `vdot_matvec.bin`（远小于 64 KiB） |
| `0x80010000` | job：24 字节头 + int8 权重 + int8 输入 + int32 输出 |
| UART `0x310B0000` | 结果输出（每行 8 位十六进制） |
| — | 退出用 `nemu_trap`（机器码 `0x0000006B`） |

job 头为 `<6I>(m, k, w_off, x_off, y_off, mode)`，`mode` 选择指令与打包方式：

| mode | 指令 | 权重布局 | 激活布局 |
| --- | --- | --- | --- |
| 0 | `vdot.vv` | int8 `[m, k]` | int8 `[k]` |
| 1 | `vdot4x2.vv` | nibble 打包 `[m, k/2]` | `[xh 打包 | xl 打包]`，各 `k/2` 字节 |
| 2 | `vtdot.vv` | 2-bit 码打包 `[m, k/4]` | int8 `[k]` |

k 统一补齐到 64 的倍数；内核按行调用对应的 4 组展开封装，结果写回并通过 UART 输出。

### 4.3 分块

NEMU 裸机 RAM 约 8 MiB，job 区从 `0x80010000` 起。`nemu` 后端按
`chunk = max(8, 6_000_000 // in_dim)` 计算每次可放入的行数，再逐 token、逐块调用内核；
`lm_head` 同样分块，保证单次镜像不超过 RAM 上限。

## 5. 端到端生成结果

命令（NumPy 后端，贪心解码；`--weight-quant` 切换三种指令对应的量化口径）：

```bash
build/pdfenv/bin/python vdot_llm/host/generate.py \
  --prompt "你好，请用一句话介绍你自己。" --max-new-tokens 24
build/pdfenv/bin/python vdot_llm/host/generate.py \
  --prompt "你好，请用一句话介绍你自己。" --weight-quant int4 --max-new-tokens 24
build/pdfenv/bin/python vdot_llm/host/generate.py \
  --prompt "你好，请用一句话介绍你自己。" --weight-quant ternary --max-new-tokens 24
```

实测输出（同一 prompt）：

| `--weight-quant` | 输出 |
| --- | --- |
| `int8` | 我是一个人工智能助手，可以帮助您解答问题、提供信息、处理任务等。 |
| `int4`（W4A8） | 你好，这是一句基本的回答，但可以说很多种。 |
| `ternary` | （全空格，模型崩溃） |

- `int4` 走“int8 激活高低 nibble 分解 + int4 权重”，输出仍可读，语义变浅；
- `ternary` 即使把激活保留为 float 也输出空白，说明退化来自**对现成模型做后训练三值化**，
  不是 `vtdot` 指令本身——BitNet 类三值模型需要三值感知训练。

单 token 预测对照（INT8 与 float）：

| 输入 | INT8 top-1 | float top-1 |
| --- | --- | --- |
| `1+1=` | `2` | `2` |
| `The capital of France is` | ` Paris` | ` Paris` |
| `中国的首都是` | `北京`（top-3） | `北京`（top-3） |

宿主 CPU 上 INT8 约 7.5–8.5 s/token（int32 累加，未做性能优化）。

## 6. NEMU 真实权重逐位验证（三模式）

命令：

```bash
build/pdfenv/bin/python vdot_llm/tests/verify_nemu.py
```

脚本对每种 `weight_quant` 各做一次 NumPy 完整前向，记录线性层的**真实输入激活**，
再用该层**真实权重**构造 NEMU 镜像执行内核，与 NumPy int32 参考逐位比较：

| 层 | 行数 | k | int8 `vdot` | int4 `vdot4x2` | ternary `vtdot` |
| --- | --- | --- | --- | --- | --- |
| `layers.0.self_attn.q_proj` | 896 | 896 | 0 | 0 | 0 |
| `layers.0.self_attn.o_proj` | 896 | 896 | 0 | 0 | 0 |
| `layers.0.mlp.gate_proj` | 2048 | 896 | 0 | 0 | 0 |
| `layers.12.mlp.down_proj` | 896 | 4864 | 0 | 0 | 0 |
| `embed_tokens`（lm_head 行切片） | 4096 | 896 | 0 | 0 | 0 |

表中数字为 `max_abs_diff`，三模式全部为 0，`RESULT: PASS`。

指令密度（NEMU 动态统计，用 `k=64` 与 `k=128` 两次运行差分，扣除 UART/启动开销）：

| 模式 | instr/MAC | MAC/instr | 权重字节/元素 |
| --- | --- | --- | --- |
| `vdot.vv` | 1.16 | 0.86 | 1.0 |
| `vdot4x2.vv`（W4A8 分解） | 1.16 | 0.86 | 0.5 |
| `vtdot.vv` | 0.67 | 1.49 | 0.25 |

`vdot` 家族“不累加 + 结果只落在一个 32-bit 标量”的设计，使 K>8 时必然退化为逐组取回标量再相加，
这是 INT8 指令密度上不去的主因；`vdot4x2`/`vtdot` 因单指令处理 16 个元素，
三值路径达到 1.49 MAC/指令，INT4 路径则以 2 条指令换取 W4A8 精度与减半的权重带宽。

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
| vdot4x2 指令 | INT4 权重 + W4A8 nibble 分解，真实权重逐位验证通过（`0xFA2081D7`） |
| vtdot 三值指令 | 三值权重路径逐位验证通过（`0xF62081D7`），并实测后训练三值化退化 |
| NEMU 语义扩展 | 三模式内核与验证全部运行在 NEMU + vdot 扩展上 |
| 量化推理 | int8 / int4(W4A8) / 三值三种口径，整数算术与裸机内核逐位一致 |
| 端侧 AI 大模型推理 | Qwen2.5-0.5B-Instruct 端到端生成连贯中文（INT8 / INT4） |
| 可复现性 | 仓库提供下载、构建、生成、逐位验证脚本与原始日志 |

## 10. 复现步骤

```bash
# 0) 依赖：numpy、tokenizers；NEMU 与 RISC-V 工具链使用仓库内已有版本
# 1) 下载 Qwen2.5-0.5B-Instruct（约 943 MiB，权重不入库）
curl -L -o vdot_llm/models/qwen2.5-0.5b-instruct/model.safetensors \
  https://modelscope.cn/models/Qwen/Qwen2.5-0.5B-Instruct/resolve/master/model.safetensors

# 2) 构建 NEMU 裸机 vdot 内核
bash vdot_llm/runtime/build.sh

# 3) NumPy 后端端到端生成（可加 --weight-quant int4 / ternary）
build/pdfenv/bin/python vdot_llm/host/generate.py --prompt "你好，请用一句话介绍你自己。" --max-new-tokens 24
build/pdfenv/bin/python vdot_llm/host/generate.py --prompt "你好，请用一句话介绍你自己。" --weight-quant int4 --max-new-tokens 24
build/pdfenv/bin/python vdot_llm/host/generate.py --prompt "你好，请用一句话介绍你自己。" --weight-quant ternary --max-new-tokens 24

# 4) NEMU 真实权重三模式逐位验证
build/pdfenv/bin/python vdot_llm/tests/verify_nemu.py

# 5) 三模式随机数据自检（含边界形状）
build/pdfenv/bin/python vdot_llm/tools/nemu_vdot.py --rows 8 --cols 64 --mode -1

# 6) 解码步切到 NEMU 执行（较慢，适合演示 1~2 步）
build/pdfenv/bin/python vdot_llm/host/generate.py --backend nemu --max-new-tokens 2
```

## 11. 已知限制与后续

- **指令层缺口**：`vdot` 家族不累加、结果只落在一个 32-bit 标量，K>8 时必须逐组取回标量再相加，
  无法在向量寄存器内跨组累加；后续可考虑累加形式或向量化部分和。
- `vdot4x2.vv` 是 INT4×INT4，并非 W4A8；本实验用 nibble 分解模拟 W4A8，代价是每 16 元素 2 条指令。
  若要单指令 W4A8，需要把第二个操作数改成 int8（RTL/NEMU 同步修改）。
- 对现成 Qwen2.5-0.5B 做后训练三值化会崩溃；三值路径只在“指令可用性/逐位正确性”层面成立。
- 整模型无法驻留 NEMU 8 MiB 裸机 RAM（权重 943 MiB），当前为“NumPy 预填充 + 解码可按步路由 NEMU”；
- 逐 matvec 启动 NEMU 进程的固定开销大，完整解码约 63 s/token，仅适合演示与验证；
- 若要把整模型放进硬件或仿真，需要更大的片上存储或权重流式加载、把多 token 批量矩阵乘放进内核，
  或将线性层映射到具备片上权重缓存的加速器（可复用 RiscvTpu V1.5/V2 的 tile 级结构）；
- 模型权重遵循 Qwen2.5 的 Apache-2.0 许可，不随提交包分发。

## 12. 模拟环境体验路径（2026-12-26）

为了让评审在**不上板**的情况下也能快速复现，新增一条命令入口：

```bash
bash vdot_llm/tests/demo_sim.sh          # 生成 8 tokens + NEMU 三模式逐位验证
bash vdot_llm/tests/demo_sim.sh --fast   # 只跑 NEMU 验证（跳过生成）
```

脚本做两件事：

1. **宿主侧生成**：`vdot_llm/host/generate.py --max-new-tokens 8`（INT8 量化，NumPy 后端）；
2. **NEMU 逐位验证**：`vdot_llm/tests/verify_nemu.py`（int8 / int4 / ternary 三模式）。

实测输出（2026-12-26）：

```text
== [1/2] 宿主侧生成（int8 量化） ==
[gen 02] id=101909 '是一个' (1.28s)
[gen 03] id=104455 '人工智能' (1.36s)
...
===== 输出 =====
我是一个人工智能助手，可以帮助您解答
=================
[done] 8 tokens, total 1.34s (last step)

== [2/2] NEMU 逐位验证（三模式） ==
=== int8    (vdot.vv) : 169 linear layers captured ===
[PASS] model.layers.0.self_attn.q_proj   rows=  896 k=  896 max_abs_diff=0 nemu=0.14s
[PASS] model.layers.0.self_attn.o_proj   rows=  896 k=  896 max_abs_diff=0 nemu=0.13s
[PASS] model.layers.0.mlp.gate_proj      rows= 2048 k=  896 max_abs_diff=0 nemu=0.29s
[PASS] model.layers.12.mlp.down_proj     rows=  896 k= 4864 max_abs_diff=0 nemu=0.63s
[PASS] embed_tokens                      rows= 4096 k=  896 max_abs_diff=0 nemu=0.58s
=== int4    (vdot4x2.vv) : ... 全部 PASS max_abs_diff=0 ===
=== ternary (vtdot.vv)  : ... 全部 PASS max_abs_diff=0 ===
RESULT: PASS
```

三种量化口径：

| `--weight-quant` | 指令 | 权重 | 激活 | 整数算术 |
|---|---|---|---|---|
| `int8` | `vdot.vv` | int8 行量化 | int8 向量量化 | int8×int8 → int32 |
| `int4` | `vdot4x2.vv` | int4 nibble 打包 | int8 拆成 ah/al 两个 4-bit 流 | 16·(ah·w) + (al·w) |
| `ternary` | `vtdot.vv` | 三值 {-1,0,1} + absmean scale | int8 向量量化 | w∈{-1,0,1} 加减 |

详见 `docs/vdot_llm_sim_guide.md`。

## 13. 三值化 QAT 补充（2026-12-25）

第 11 节指出“现成模型直接三值化会崩，需要 QAT”。为补上这一块，新增最小闭环实验（合成任务，64→64→8 MLP，8 类）：

| 口径 | 准确率 | 相对 float |
|---|---|---|
| float（基线） | 0.881 | — |
| PTQ（直接三值化） | 0.590 | −0.291 |
| QAT（STE 训练） | 0.687 | −0.194（比 PTQ **+0.097**） |

`vdotlang.kernels.gemv.gemv_ternary`（`vtdot.vv`）与 numpy 逐位一致。脚本：`examples/qat_ternary_mlp.py`，详见《QAT 三值化实验报告》。边界：这是合成任务，不是 Qwen2.5-0.5B 的三值化。
