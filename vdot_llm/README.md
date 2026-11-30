# vdot-llm：基于 VDOT 指令集运行 Qwen2.5-0.5B-Instruct

本目录是 `vdot-llm` 分支的独立实验：用本项目的自定义 RISC-V 向量点积指令
`vdot.vv`（INT8，8 路点积）承载一个小千问模型（Qwen2.5-0.5B-Instruct）的线性层计算，
并在 NEMU + vdot 语义扩展上真实执行指令、逐位验证。

> 诚实边界（先看这里）
> - Transformer 的控制流（embedding / RMSNorm / RoPE / GQA / SwiGLU / KV cache / lm_head）
>   在宿主侧用 NumPy 完成；**线性层使用 INT8 量化，算术口径与 `vdot8` 内核完全一致**。
> - NEMU 裸机内核**真实执行** `vdot.vv`，并已在**真实 Qwen 权重**上逐位比对通过（`max_abs_diff=0`）。
> - 完整 0.5B 模型（权重 943 MiB）**无法**一次性装入 NEMU 的 8 MiB 裸机 RAM，因此不是
>   “整模型在 NEMU 内一次性跑完”。预填充在 NumPy 上完成，**解码步可以真正切换到 NEMU**
>   逐 matvec 执行（实测约 63 s/token）。
> - INT8 W8A8 量化在顶层 token 上与 float 一致，但长文本的流畅度/事实性会低于原模型。

## 1. 思路

```
文本 ──tokenizer──► token ids
                       │
              ┌────────▼─────────┐
              │  Qwen2 前向控制流 │   NumPy：RMSNorm / RoPE / GQA / KV cache / SwiGLU
              └────────┬─────────┘
                       │  每个线性层 = W(int8, 行量化) × x(int8, 向量量化)
              ┌────────▼─────────┐
              │   vdot 后端       │
              │  numpy: int32 累加 │  ← 与 vdot8 算术等价的参考实现
              │  nemu : 裸机指令   │  ← 真实在 NEMU 上执行 vdot.vv
              └────────┬─────────┘
                       │
                  反量化 + argmax ──► 下一个 token（greedy）
```

- 权重按**输出通道（行）**对称量化到 int8，范围 [-127,127]，每行一个 scale；
- 激活按**token 向量**对称量化到 int8，每向量一个 scale；
- 点积为 `int8 × int8 → int32` 累加（即 `vdot8` 的算术），反量化 `y = acc * (x_scale * w_scale)`；
- `lm_head` 与 `embed_tokens` 绑定（`tie_word_embeddings=true`）。

## 2. 目录结构

```
vdot_llm/
├── host/
│   ├── quant.py       # safetensors 读取（BF16/F16/F32）+ INT8 量化
│   ├── model.py       # Qwen2 NumPy 前向 + QLinear（numpy/nemu 两种后端）
│   └── generate.py    # 端到端生成 CLI
├── runtime/
│   ├── start.S        # 裸机入口（置 mstatus.VS=Initial）
│   ├── vdot.S         # vdot8 汇编封装（vdot.vv v3,v1,v2）
│   ├── vdot_matvec.c  # 裸机矩阵-向量内核（读 job，写 UART 结果）
│   ├── link.ld        # 链接脚本（RAM 0x80000000，栈顶 0x8000F000）
│   └── build.sh       # 交叉编译出 vdot_matvec.bin
├── tools/nemu_vdot.py # 构造 job 镜像、调用 NEMU、解析结果；量化工具
├── tests/verify_nemu.py # 真实权重的 NEMU 逐位验证
└── models/            # 权重下载目录（已 gitignore）
```

## 3. 快速开始

依赖：`numpy`、`tokenizers`（宿主）。NEMU 与 RISC-V 工具链使用仓库内已有版本。

```bash
# 1) 下载 Qwen2.5-0.5B-Instruct 到 vdot_llm/models/qwen2.5-0.5b-instruct/
#    config.json / tokenizer.json 等可从 HF；model.safetensors（约 943MiB）可用 ModelScope 加速：
curl -L -o vdot_llm/models/qwen2.5-0.5b-instruct/model.safetensors \
  https://modelscope.cn/models/Qwen/Qwen2.5-0.5B-Instruct/resolve/master/model.safetensors

# 2) 构建 NEMU 裸机 vdot 内核（生成 runtime/build/vdot_matvec.bin）
bash vdot_llm/runtime/build.sh

# 3) 端到端生成（NumPy 后端，INT8 / vdot 算术）
build/pdfenv/bin/python vdot_llm/host/generate.py \
  --prompt "你好，请用一句话介绍你自己。" --max-new-tokens 24

# 4) 用真实权重在 NEMU 上逐位验证 vdot 内核
build/pdfenv/bin/python vdot_llm/tests/verify_nemu.py

# 5) 解码步真正切到 NEMU 执行（很慢，适合演示 1~2 步）
build/pdfenv/bin/python vdot_llm/host/generate.py \
  --prompt "你好，请用一句话介绍你自己。" --backend nemu --max-new-tokens 2
```

## 4. 实测结果

### 4.1 单 token 预测（INT8 与 float 对照）

| 输入 | INT8 top-1 | float top-1 |
| --- | --- | --- |
| `1+1=` | `2` | `2` |
| `The capital of France is` | ` Paris` | ` Paris` |
| `中国的首都是` | `北京`（top-3） | `北京`（top-3） |

### 4.2 端到端生成（NumPy 后端，greedy）

```
prompt: 你好，请用一句话介绍你自己。
输出:   我是一个人工智能助手，可以帮助您解答问题、提供信息、处理任务等。
```

约 8 s/token（宿主 CPU，int32 累加，未做性能优化）。

### 4.3 NEMU 真实权重逐位验证（verify_nemu.py）

| 层 | 行数 | k | max_abs_diff | NEMU 耗时 |
| --- | --- | --- | --- | --- |
| `layers.0.self_attn.q_proj` | 896 | 896 | 0 | 0.12 s |
| `layers.0.self_attn.o_proj` | 896 | 896 | 0 | 0.11 s |
| `layers.0.mlp.gate_proj` | 2048 | 896 | 0 | 0.23 s |
| `layers.12.mlp.down_proj` | 896 | 4864 | 0 | 0.51 s |
| `embed_tokens`（lm_head 行切片） | 4096 | 896 | 0 | 0.47 s |

`RESULT: PASS` —— 真实 Qwen 权重/真实激活下，NEMU 的 `vdot` 结果与 NumPy int32 参考**逐位一致**。

### 4.4 解码步在 NEMU 上执行（--backend nemu）

```
[prefill] 26 tokens (numpy)
[decode ] 切换到 NEMU 后端，解码步将在裸机 vdot 内核上执行
[gen 01] id=35946 '我'      (63.41s)
[gen 02] id=101909 '是一个'  (63.02s)
```

与 NumPy 后端生成的 token 序列完全一致（`我`、`是一个`），证明 NEMU 上的 vdot 执行路径正确。

## 5. NEMU 裸机内核

- **vdot 编码**：`opcode=0x57`、`funct3=000`、`funct6=111111`、`vm=1`；
  `vdot.vv v3,v1,v2` 机器码 `0xFE2081D7`，仅支持 `SEW=8 / LMUL=1 / vm=1`。
- **启动**：裸机入口必须先将 `mstatus.VS` 置为 Initial（`0x200`），否则向量指令非法。
- **job 镜像布局**：代码从 `0x80000000`；job 固定在 `0x80010000`；
  头 24 字节 `<6I>(m,k,w_off,x_off,y_off,reserved)`；权重 int8 `[m,k]`（k 补齐到 8 的倍数）；
  输入 int8 `[k]`；输出 int32 `[m]`；结果以 8 位十六进制行写入 UART（`0x310B0000`）。
- **退出**：`nemu_trap` 机器码 `0x0000006B`。

## 6. 已知限制与后续

- 整模型无法一次性驻留 NEMU 8 MiB RAM（权重 943 MiB），故采用“NumPy 预填充 + 可按层/按步路由到 NEMU”的方式；
- 逐 matvec 启动 NEMU 进程有固定开销，完整解码在 NEMU 上约 63 s/token，仅适合演示与验证；
- 若要把整模型放进硬件/仿真，需要：更大的片上存储或权重流式加载、把多 token 批量 matmul 放进内核、
  或将线性层映射到具备片上权重缓存的加速器上；
- 量化可进一步采用分组/离群值处理，以改善长文本质量。
