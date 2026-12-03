# vdot-llm：基于 VDOT 指令集运行 Qwen2.5-0.5B-Instruct

本目录是 `vdot-llm` 分支的独立实验：用本项目的自定义 RISC-V 向量点积指令族
（`vdot.vv` INT8 / `vdot4x2.vv` INT4 / `vtdot.vv` 三值）承载一个小千问模型
（Qwen2.5-0.5B-Instruct）的线性层计算，并在 NEMU + vdot 语义扩展上真实执行指令、逐位验证。

> 诚实边界（先看这里）
> - Transformer 的控制流（embedding / RMSNorm / RoPE / GQA / SwiGLU / KV cache / lm_head）
>   在宿主侧用 NumPy 完成；**线性层使用 INT8 量化，算术口径与 `vdot8` 内核完全一致**。
> - NEMU 裸机内核**真实执行** `vdot` 家族指令，并已在**真实 Qwen 权重**上对三种模式逐位比对通过（`max_abs_diff=0`）。
> - 完整 0.5B 模型（权重 943 MiB）**无法**一次性装入 NEMU 的 8 MiB 裸机 RAM，因此不是
>   “整模型在 NEMU 内一次性跑完”。预填充在 NumPy 上完成，**解码步可以真正切换到 NEMU**
>  逐 matvec 执行（实测约 63 s/token）。
> - INT8 W8A8 量化在顶层 token 上与 float 一致，但长文本的流畅度/事实性会低于原模型。
> - `vdot4x2.vv` 的**两个源操作数都按 4-bit 解释**（INT4×INT4，见 RTL/NEMU/ref_vdot.py）。
>   为得到 W4A8，本实现把 int8 激活按 `a = 16*ah + al` 无损拆成两个 4-bit 流，权重 nibble
>   只加载一次、被两个流复用；因此**不是**单条指令完成 W4A8，而是每 16 个元素发 2 条 vdot4x2。
> - `vtdot.vv` 的指令语义逐位正确，但对 Qwen2.5-0.5B 做**后训练三值化**会崩溃（greedy 输出空白）。
>   BitNet 类三值模型需要三值感知训练，本实验只证明指令可用，不宣称现成模型可直接三值化。

## 1. 思路

```
文本 ──tokenizer──► token ids
                       │
              ┌────────▼─────────┐
              │  Qwen2 前向控制流 │   NumPy：RMSNorm / RoPE / GQA / KV cache / SwiGLU
              └────────┬─────────┘
                       │  每个线性层 = W(量化, 行 scale) × x(量化, 向量 scale)
              ┌────────▼─────────┐
              │   vdot 后端       │
              │  numpy: int32 累加 │  ← 与裸机内核算术等价的参考实现
              │  nemu : 裸机指令   │  ← 真实在 NEMU 上执行 vdot 家族指令
              └────────┬─────────┘
                       │
                  反量化 + argmax ──► 下一个 token（greedy）
```

三条指令与量化口径：

| `--weight-quant` | 指令 | 权重 | 激活 | 整数算术 |
| --- | --- | --- | --- | --- |
| `int8` | `vdot.vv`（K=8） | int8 行量化，[-127,127] | int8 向量量化 | `int8 × int8 → int32` |
| `int4` | `vdot4x2.vv`（K=16） | int4 行量化，[-7,7]，nibble 打包 | int8 限制在 ±119，拆成 `ah/al` 两个 4-bit 流 | `16·(w×ah) + (w×al)` |
| `ternary` | `vtdot.vv`（K=16） | 三值 {-1,0,1}，absmean scale，2-bit 码 | int8 向量量化 | `w ∈ {-1,0,1} 的加减` |

- 权重每行一个 scale；激活每 token 向量一个 scale；反量化统一为 `y = acc * (x_scale * w_scale)`；
- `lm_head` 与 `embed_tokens` 绑定（`tie_word_embeddings=true`）。

## 2. 目录结构

```
vdot_llm/
├── host/
│   ├── quant.py       # safetensors 读取 + int8/int4/三值量化与打包
│   ├── model.py       # Qwen2 NumPy 前向 + QLinear（numpy/nemu 两种后端）
│   └── generate.py    # 端到端生成 CLI
├── runtime/
│   ├── start.S        # 裸机入口（置 mstatus.VS=Initial）
│   ├── vdot.S         # vdot / vdot4x2 / vtdot 汇编封装（4 组展开）
│   ├── vdot_matvec.c  # 裸机矩阵-向量内核（读 job，写 UART 结果）
│   ├── link.ld        # 链接脚本（RAM 0x80000000，栈顶 0x8000F000）
│   └── build.sh       # 交叉编译出 vdot_matvec.bin
├── tools/nemu_vdot.py # 构造 job 镜像、调用 NEMU、解析结果；三模式打包
├── tests/verify_nemu.py # 真实权重 × 三模式的 NEMU 逐位验证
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

# 3) 端到端生成（NumPy 后端；可切换 int8 / int4 / ternary 三种权重格式）
build/pdfenv/bin/python vdot_llm/host/generate.py \
  --prompt "你好，请用一句话介绍你自己。" --max-new-tokens 24
build/pdfenv/bin/python vdot_llm/host/generate.py \
  --prompt "你好，请用一句话介绍你自己。" --weight-quant int4 --max-new-tokens 24
build/pdfenv/bin/python vdot_llm/host/generate.py \
  --prompt "你好，请用一句话介绍你自己。" --weight-quant ternary --max-new-tokens 24

# 4) 用真实权重在 NEMU 上对三种模式逐位验证
build/pdfenv/bin/python vdot_llm/tests/verify_nemu.py

# 5) 三种模式的随机数据自检（含边界形状）
build/pdfenv/bin/python vdot_llm/tools/nemu_vdot.py --rows 8 --cols 64 --mode -1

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

### 4.3 NEMU 真实权重逐位验证（verify_nemu.py，三模式）

对同样的 5 个真实层，分别用三种权重格式量化后送入 NEMU 裸机内核，与 NumPy int32 参考比对：

| 层 | 行数 | k | int8 `vdot` | int4 `vdot4x2` | ternary `vtdot` |
| --- | --- | --- | --- | --- | --- |
| `layers.0.self_attn.q_proj` | 896 | 896 | 0 | 0 | 0 |
| `layers.0.self_attn.o_proj` | 896 | 896 | 0 | 0 | 0 |
| `layers.0.mlp.gate_proj` | 2048 | 896 | 0 | 0 | 0 |
| `layers.12.mlp.down_proj` | 896 | 4864 | 0 | 0 | 0 |
| `embed_tokens`（lm_head 行切片） | 4096 | 896 | 0 | 0 | 0 |

表中数字为 `max_abs_diff`，三模式全部为 0，`RESULT: PASS`。日志见 `out/verify_3mode.log`。

### 4.4 三种量化口径的生成质量（同一 prompt，greedy）

| `--weight-quant` | 输出 |
| --- | --- |
| `int8` | 我是一个人工智能助手，可以帮助您解答问题、提供信息、处理任务等。 |
| `int4`（W4A8） | 你好，这是一句基本的回答，但可以说很多种。 |
| `ternary` | （全空格，模型崩溃） |

- `int4` 走“int8 激活高低 nibble 分解 + int4 权重”，输出仍可读，只是语义变浅；
- `ternary` 即使把激活保留为 float（`--act-quant float`）也输出空白，说明退化来自**对现成模型做后训练三值化**，
  而不是 `vtdot` 指令本身：该指令面向 BitNet 类三值感知训练的模型。

### 4.5 指令密度（NEMU 动态统计，只计计算、扣除 UART/启动开销）

用同一 `m`、`k=64` 与 `k=128` 两次运行的指令数差分得到每 MAC 的指令数：

| 模式 | instr/MAC | MAC/instr | 权重字节/元素 | 激活字节/元素 |
| --- | --- | --- | --- | --- |
| `vdot.vv` | 1.16 | 0.86 | 1.0 | 1.0 |
| `vdot4x2.vv`（W4A8 分解） | 1.16 | 0.86 | 0.5 | 1.0 |
| `vtdot.vv` | 0.67 | 1.49 | 0.25 | 1.0 |

结论要如实看：
- 4 组展开 + 向量归约后，INT8 的指令密度约 0.86 MAC/指令，相对早期“每次 8 MAC 约 9–10 条指令”（≈0.8）
  提升有限——瓶颈不在函数调用，而在 **`vdot` 不累加、结果只落在单个 32-bit 标量**，
  K>8 时必然退化为“每 8 个元素取一次标量再相加”；
- `vdot4x2`/`vtdot` 每条处理 16 个元素，三值路径做到 1.49 MAC/指令；
- INT4 路径为了精度采用 W4A8 分解（每 16 个元素 2 条 `vdot4x2`），指令密度回到 INT8 水平，
  但权重带宽减半（1.5 B/元素 vs 2 B/元素）。

### 4.6 解码步在 NEMU 上执行（--backend nemu）

```
[prefill] 26 tokens (numpy)
[decode ] 切换到 NEMU 后端，解码步将在裸机 vdot 内核上执行
[gen 01] id=35946 '我'      (63.41s)
[gen 02] id=101909 '是一个'  (63.02s)
```

与 NumPy 后端生成的 token 序列完全一致（`我`、`是一个`），证明 NEMU 上的 vdot 执行路径正确。

## 5. NEMU 裸机内核

- **指令编码**：`opcode=0x57`、`funct3=000`、`vm=1`，用 `funct6` 区分三种模式：
  - `111111` `vdot.vv`（INT8，K=8），`vdot.vv v3,v1,v2` = `0xFE2081D7`；
  - `111110` `vdot4x2.vv`（INT4，K=16，双结果），`v3,v1,v2` = `0xFA2081D7`；
  - `111101` `vtdot.vv`（三值，K=16，双结果），`v3,v1,v2` = `0xF62081D7`。
  三者均仅支持 `SEW=8 / LMUL=1 / vm=1`。
- **装载注意**：RVV 的向量装载**没有立即数偏移**（`vle8.v v1, 8(a0)` 非法），4 组展开时用
  `addi` 推进地址；`vdot` 只消费源寄存器低 VLEN 位，不能用 LMUL=4 一次装载 4 组。
- **启动**：裸机入口必须先将 `mstatus.VS` 置为 Initial（`0x200`），否则向量指令非法。
- **job 镜像布局**：代码从 `0x80000000`；job 固定在 `0x80010000`；
  头 24 字节 `<6I>(m,k,w_off,x_off,y_off,mode)`；
  - mode 0：权重 int8 `[m,k]`，激活 int8 `[k]`；
  - mode 1：权重 nibble 打包 `[m,k/2]`，激活为 `[xh 打包 | xl 打包]`（各 `k/2` 字节）；
  - mode 2：权重 2-bit 码打包 `[m,k/4]`，激活 int8 `[k]`；
  输出 int32 `[m]`；结果以 8 位十六进制行写入 UART（`0x310B0000`）；k 统一补齐到 64 的倍数。
- **退出**：`nemu_trap` 机器码 `0x0000006B`。

## 6. 已知限制与后续

- **指令层缺口**：`vdot` 家族都是“不累加 + 结果只落在一个 32-bit 标量”，K>8 时必须由软件
  逐组取回标量再相加，无法在向量寄存器里跨组累加；这是 LLM matvec 指令密度上不去的主因。
  后续可考虑增加 `vdot` 的累加形式（`vd += …`）或返回向量化部分和。
- `vdot4x2.vv` 是 INT4×INT4，不是 W4A8；本实验用 nibble 分解模拟 W4A8，代价是每 16 元素 2 条指令。
  若要单指令 W4A8，需要改 RTL/NEMU 的第二个操作数为 int8。
- 对现成 Qwen2.5-0.5B 做后训练三值化会崩溃；三值路径只在“指令可用性/逐位正确性”层面成立。
- 整模型无法一次性驻留 NEMU 8 MiB RAM（权重 943 MiB），故采用“NumPy 预填充 + 可按层/按步路由到 NEMU”的方式；
- 逐 matvec 启动 NEMU 进程有固定开销，完整解码在 NEMU 上约 63 s/token，仅适合演示与验证；
- 若要把整模型放进硬件/仿真，需要：更大的片上存储或权重流式加载、把多 token 批量 matmul 放进内核、
  或将线性层映射到具备片上权重缓存的加速器上。
