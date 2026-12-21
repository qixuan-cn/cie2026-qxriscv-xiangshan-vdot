# vdotlang —— vdot 指令族的 Python 层

> 参考 openTPU 的做法（`from opentpu import language as ol` + `@ol.jit` kernel），
> 把本项目的三条自定义指令封装成 Python kernel 语言：`from vdotlang import language as ol`。

代码在 [vdotlang/](../vdotlang/)，测试 [tests/test_vdotlang.py](../tests/test_vdotlang.py)，
演示 [examples/vdotlang_demo.py](../examples/vdotlang_demo.py)。

---

## 1. 为什么

| 层 | 现在能怎么用 vdot |
|---|---|
| 汇编 | `include/vdot_macros.inc`（`.word` 常量） |
| C | `include/riscv_vdot.h`（内联汇编 intrinsic） |
| 工具链 | `patches/binutils-riscv-vdot.patch` / `spike` / `llvm` / `clang` |
| **Python** | **`vdotlang`（本页）**：`@ol.jit` kernel → 汇编 → spike 执行 → numpy 比对 |

Python 层的目标是让"写一个用 vdot 的 kernel"像写 numpy 一样自然，同时**每条 op
都看得见它对应哪条指令**（和 openTPU 的 language.py 一样：*Everything the hardware
does is visible here*）。

---

## 2. 快速开始

```python
import numpy as np
from vdotlang import language as ol, Buffer

@ol.jit
def dot8(x, w, out):
    ol.store(out, ol.vdot(ol.load(x), ol.load(w)), 0)

x = Buffer("x", "int8", (16,), data=np.array([1,2,3,4,5,6,7,8,0,0,0,0,0,0,0,0], np.int8))
w = Buffer("w", "int8", (16,), data=np.array([8,7,6,5,4,3,2,1,0,0,0,0,0,0,0,0], np.int8))
out = Buffer("out", "int32", (1,))

res = dot8.run(x=x, w=w, out=out)      # trace → 汇编 → GNU as → ld → spike
print(res.match)                       # True
print(res.sim["out"])                  # [120]  (0x78)
```

`res` 是 `Result`：

| 字段 | 含义 |
|---|---|
| `res.ref` | numpy 参考解释器跑 IR 的结果 |
| `res.sim` | spike 上执行的结果（按写过的 buffer 组织） |
| `res.match` | 两者逐位一致 |
| `res.asm` | 生成的 RISC-V 汇编文本 |
| `res.ir` | trace 出来的 IR 指令列表 |

`kernel.run(..., backend="ref")` 只跑参考解释器（不需要 spike）；
`kernel.compile(...)` 只生成汇编文本。

---

## 3. API 参考

### 3.1 kernel 与值类型

| 名字 | 说明 |
|---|---|
| `@ol.jit` | 把 Python 函数变成 `Kernel`（可 `.trace()` / `.compile()` / `.run()`） |
| `Buffer(name, dtype, shape, data=None)` | 程序内存里的数组；`dtype` 为 `"int8"` 或 `"int32"` |
| `Vec` | 一个 128-bit 向量寄存器（16 个 int8 lane；vdot 只用低 8 个） |
| `Scalar` | 一个 int32 标量（寄存器或编译期常量） |
| `ol.CompileError` | trace / 降级期的错误 |

### 3.2 访存

| 写法 | 指令 |
|---|---|
| `ol.load(buf, off=0)`（int8） | `vsetivli t0, 16, e8, m1` + `vle8.v vd, 0(addr)` |
| `ol.load(buf, off=0)`（int32） | `lw rd, off(base)` |
| `ol.store(buf, value, off=0)`（int8） | `vse8.v vs3, 0(addr)` |
| `ol.store(buf, value, off=0)`（int32） | `sw rs2, off(base)` |

`off` 是**元素下标**（int8 buffer 即字节偏移），可以是常量也可以是 `Scalar`（运行期下标）。

### 3.3 vdot 指令族

| 写法 | 指令 | 语义 |
|---|---|---|
| `ol.vdot(a, b)` → `Scalar` | `vdot.vv` | 8 个 int8 MAC，结果 `vd[31:0]` |
| `ol.vdot4x2(a, b)` → `(r0, r1)` | `vdot4x2.vv` | 16 个 int4 MAC（每字节 2 nibble），`vd[31:0]` / `vd[63:32]` |
| `ol.vtdot(a, b)` → `(r0, r1)` | `vtdot.vv` | 16 个三值 MAC（2-bit 码），同上 |
| `ol.dot(a, b)` | 同 `ol.vdot` | openTPU 同名别名 |

读回标量的序列（编译器生成）：

```asm
vsetivli t0, 16, e8, m1, tu, ma
vdot.vv  v30, v1, v2
vsetivli t0, 1, e32, m1, tu, ma
vmv.x.s  a0, v30            # r0
vslidedown.vi v30, v30, 1   # 双结果才有
vmv.x.s  a1, v30            # r1
```

### 3.4 算术与归约

| 写法 | 指令 |
|---|---|
| `a + b` / `a - b` / `a * b`（Scalar） | `add` / `sub` / `mul`（`addi` 常量折叠） |
| `a + b` / `a * b`（Vec） | `vadd.vv` / `vmul.vv` |
| `ol.max(a, b)`（Scalar / Vec） | `mv`+`bge` / `vmax.vv` |
| `ol.relu(x)` | `ol.max(x, 0)` |
| `ol.sum(v)` | `vmv.v.i v, 1` + `vdot.vv` + `vmv.x.s`（8 lane 求和） |
| `ol.ones()` | `vmv.v.x` 全 1 向量 |

### 3.5 控制流与 SPMD

| 写法 | 说明 |
|---|---|
| `ol.static_range(n)` / `ol.range(n)` | trace 期展开（当前两者等价，生成直线代码） |
| `ol.program_id()` | 恒为 0（本机 1 个 program） |
| `ol.num_programs()` | 恒为 1 |

保留 `program_id()` / `num_programs()` 是为了与 openTPU 的 SPMD kernel 写法对齐：
kernel 可以原样写 `if ol.program_id() == 0: ...`。

### 3.6 host 侧帮助函数（numpy，不进 kernel）

`vdotlang.kernels.lib`：

| 函数 | 说明 |
|---|---|
| `rmsnorm(x, gamma, eps)` | float32 RMSNorm |
| `silu(x)` | x·sigmoid(x) |
| `quantize_i8(x, scale=None)` | 对称量化到 int8，返回 `(q, scale)` |
| `pack_int4(q)` | int4 值 → 每字节 2 nibble（低 nibble 在前） |
| `pack_ternary(w)` | -1/0/+1 → 2-bit 码（`01`=+1、`10`=-1），每字节 4 个码 |

`ol.quantize(x)` 也提供（等价于 `quantize_i8`），但**不能在 `@ol.jit` 里调用**——
vdot 只做整数 MAC，浮点量化在 host 完成（调用时会明确报错）。

---

## 4. 与 openTPU 的对照

openTPU 的 kernel（tile 级、S 个 slice 的 SPMD）：

```python
@ol.jit
def mlp(h, gamma, w_gate, w_up, w_down, out, eps):
    x = ol.load(h)
    xs = ol.quantize(rmsnorm(x, ol.load(gamma), eps))
    g = ol.dot(xs, w_gate)
    u = ol.dot(xs, w_up)
    a = ol.all_gather(silu(g) * u)
    y = ol.all_gather(ol.dot(a, w_down))
    if ol.program_id() == 0:
        ol.store(out, x + y)
```

本项目的对应写法（[vdotlang/kernels/mlp.py](../vdotlang/kernels/mlp.py)）：

```python
@ol.jit
def mlp(x, gamma, w_gate, w_up, w_down, out):
    xs = ol.load(x)                     # Vec：16 个 int8 lane
    g  = ol.vdot(xs, ol.load(w_gate))   # vdot.vv -> 标量
    u  = ol.vdot(xs, ol.load(w_up))
    a  = ol.relu(g) * u                 # gated linear unit（标量）
    y  = ol.load(w_down) * a            # 标量广播乘向量（vmul.vv）
    if ol.program_id() == 0:            # 单 program，恒为真
        ol.store(out, xs + y)           # 残差（vadd.vv + vse8.v）
```

| 维度 | openTPU | vdotlang（本项目） |
|---|---|---|
| `ol.dot` | tile 级 MXU 矩阵乘（`[M,K] @ [N,K]^T`） | 向量级：一条 `vdot.vv`（8 个 int8 MAC） |
| 数据搬移 | DRAM ↔ TMEM（`ol.load(desc)`） | 内存 ↔ 向量寄存器（`vle8.v` / `vse8.v`） |
| 量化 | 硬件 QACT（MXU 前） | **host 侧** numpy（`quantize_i8`） |
| SPMD | S 个 slice，`all_gather` / `all_reduce` | 1 个 program（`program_id()` 恒 0） |
| 编译器 | `Builder` + 自定义 ISA | `Builder`（IR）+ 汇编发射（RISC-V + vdot） |
| 执行 | `isasim` / `bendsim` / `rtlsim` | **spike**（打过 vdot 补丁）+ numpy 参考解释器 |
| 目标硬件 | 自研 TPU | 香山昆明湖 V2 的 `vdot` 指令 |

---

## 5. 执行流程

```
kernel 函数（Python）
   │  @ol.jit → Kernel.trace()：按参数类型把 Buffer 注册进 Builder，
   │             每个 ol.* 调用记一条 IR（Op）
   ▼
IR（Op 列表）
   ├── runtime.interpret()  → numpy 参考解释器（逐条 IR 按硬件语义算）
   └── compiler.lower()     → RISC-V 汇编文本
                                 │  GNU as（patches/binutils-riscv-vdot.patch）
                                 │  riscv-none-elf-gcc -nostdlib -T tests/spike/link_spike.ld
                                 ▼
                              ELF → spike --isa=rv64gcv
                                 │  程序用 HTIF 控制台（device 1 cmd 1）把写过的 buffer
                                 │  以十六进制打印，最后 tohost=1 退出
                                 ▼
                              stdout 十六进制 → Result.sim（numpy 数组）
```

寄存器约定（[vdotlang/compiler.py](../vdotlang/compiler.py)）：

| 用途 | 寄存器 |
|---|---|
| IR 的 `Vec` | `v1..v29`（带活跃期回收） |
| IR 的 `Scalar` | `a0..a7, t3..t6` |
| Buffer 基址 | `s1..s9`（最多 9 个） |
| 十六进制字符表 / tohost | `s10` / `s11` |
| 临时 | `t0..t2`、`v30/v31` |

**寄存器分配**：按"最后一次使用"回收（`_liveness` / `_alloc` / `_free_after`），
所以展开的循环（如 GEMV 的 K/8 次 vdot）不会耗尽寄存器。

---

## 6. 内置 kernel

| kernel | 文件 | 指令 |
|---|---|---|
| `gemv_i8(x, w, out)` | [kernels/gemv.py](../vdotlang/kernels/gemv.py) | `vdot.vv`，`out[j] = Σ_k x[k]·w[j·K+k]` |
| `gemv_i4(xp, wp, out)` | 同上 | `vdot4x2.vv`，双结果交替写 `out[2j]` / `out[2j+1]` |
| `gemv_ternary(x, wp, out)` | 同上 | `vtdot.vv`，同上 |
| `mlp(x, gamma, w_gate, w_up, w_down, out)` | [kernels/mlp.py](../vdotlang/kernels/mlp.py) | `vdot` + `vmax` + `vmul` + `vadd` |

---

## 7. 验证

```bash
python3 tests/test_vdotlang.py                 # 默认 spike 后端
python3 tests/test_vdotlang.py --backend ref   # 只跑 numpy 参考
bash scripts/vdotlang_check.sh                 # 两个后端都跑，末行 VDOTLANG: PASS
python3 examples/vdotlang_demo.py              # 演示（6 段）
```

结果（2026-12-21，`docs/phase3/18_vdotlang.log`）：**12/12 PASS**（spike 后端与 ref 后端各一遍），包括：

- `dot8 = 0x78`（单条 `vdot.vv`）
- `vdot4x2` 双结果、逐 lane `vadd`/`vmul`/`vmax`、`sum(8 lane)`
- `gemv_i8` / `gemv_i4` / `gemv_ternary`（与 numpy 公式逐位一致）
- `mlp`（openTPU 风格）
- **参考解释器 == `tests/ref_vdot.py` 黄金模型**（vdot4x2 / vtdot 交叉验证）
- host 侧量化与打包（`pack_int4` / `pack_ternary`）

---

## 8. 限制与后续

| 限制 | 说明 |
|---|---|
| 没有运行期循环 | `ol.range` 目前是 trace 期展开；运行时循环（`Loop` IR + 分支）未实现 |
| 没有动态形状 | `K`/`N` 必须能在 trace 期算出来（来自 `Buffer.shape` 或常量） |
| 单 program | `program_id()` 恒 0；没有 `all_gather` / `all_reduce` |
| 标量/向量寄存器有限 | 活跃值超过 12（标量）/ 29（向量）会报 `CompileError` |
| 只跑 spike | 未接 NEMU / 香山 emu / RiscvTpu；参考解释器与 spike 是两条已打通路径 |
| 无浮点 | 量化/RMSNorm/SiLU 在 host 侧；kernel 内是纯整数 |

后续可以做的方向：

1. 运行期循环（`ol.range`）→ 支持任意 K/N，不用展开；
2. 把 `vdotlang` 的输出接到 NEMU / 香山 emu（复用 `tests/run_nemu_cosim.py` 的 UART 约定）；
3. 增加 `ol.gemv` 级别的 tile 抽象（`[N,K] × [K]`），对标 openTPU 的 `ol.dot`；
4. 用 `vdotlang` 重写 `bench/bench_vdot.c` 的四个内核，做 Python 侧的指令计数与性能估算。
