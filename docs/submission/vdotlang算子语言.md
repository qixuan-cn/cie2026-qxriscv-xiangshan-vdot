# vdotlang —— vdot 指令族的 Python 层

> 提交版：2026-12-26。对应整体设计中的“Python 层 kernel 语言与工具链”环节。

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
| `ol.load(buf, off=0)`（float32） | `vsetivli t0, 4, e32, m1` + `vle32.v vd, 0(addr)` → `FVec`（4 lane） |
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

### 3.5 控制流、循环携带值与 SPMD

| 写法 | 说明 |
|---|---|
| `ol.static_range(n)` | trace 期**展开**（直线代码，指令数随 n 线性增长） |
| `ol.range(n)` | **运行期循环**：body 只 trace 一遍，汇编里是 `li/loop/…/addi/blt`；迭代变量是 `Scalar`，可直接做下标（`ol.load(x, i*8)`）。`n` 可以是 Python int（静态边界）或 `Scalar`（运行期边界，见动态形状） |
| `ol.local(init)` | **循环携带的标量变量**（固定寄存器，不参与回收）；`acc += x` / `acc -= x` / `acc *= x` / `acc.set(x)` 原地更新 |
| `ol.program_id()` | 恒为 0（本机 1 个 program） |
| `ol.num_programs()` | 恒为 1 |

```python
@ol.jit
def gemv_loop(x, w, out):
    K, N = int(x.shape[0]), int(out.shape[0])
    for j in ol.range(N):              # 运行期循环
        acc = ol.local(0)              # 循环携带的累加器
        for k in ol.range(K // 8):
            acc += ol.vdot(ol.load(x, k * 8), ol.load(w, j * K + k * 8))
        ol.store(out, acc, j)
```

生成的汇编（节选，循环体只出现一次）：

```asm
    li   a0, 0          # j = 0
.Lloop1:
    li   a1, 0          # acc = 0
    li   a2, 0          # k = 0
.Lloop2:
    li   t2, 8
    mul  a3, a2, t2     # k*8
    vsetivli t0, 16, e8, m1, tu, ma
    add  t1, s1, a3
    vle8.v v1, 0(t1)
    ...
    vdot.vv v30, v1, v2
    vmv.x.s a7, v30
    add  a1, a1, a7     # acc += vdot(...)
    addi a2, a2, 1
    li   t0, 4
    blt  a2, t0, .Lloop2
    ...
    addi a0, a0, 1
    li   t0, 3
    blt  a0, t0, .Lloop1
```

`ol.range` 的 `n`：Python int 时要求 `>= 1`；`Scalar` 时是运行期边界（动态形状）。
循环变量从 loop 开始活到 loop 结束，`ol.local` 钉住不回收。

**动态形状**（P2-3）：把 N 放在内存里，`ol.range(ol.load(shape, 0))` 就能让同一个 kernel
按运行期边界循环：

```python
@ol.jit
def dyn_gemv(x, w, out, shape):
    n = ol.load(shape, 0)          # 运行期边界（int32 buffer）
    for j in ol.range(n):
        acc = ol.local(0)
        for k in ol.range(int(x.shape[0]) // 8):
            acc += ol.vdot(ol.load(x, k * 8), ol.load(w, j * int(x.shape[0]) + k * 8))
        ol.store(out, acc, j)
```

此时 `res.stats` 里会有 `dynamic_loops` 计数（静态展开不了，体按一遍计）。

保留 `program_id()` / `num_programs()` 是为了与 openTPU 的 SPMD kernel 写法对齐：
kernel 可以原样写 `if ol.program_id() == 0: ...`。

### 3.7 tile 级库函数（建在同一 IR 上）

| 写法 | 说明 |
|---|---|
| `ol.matvec(x, w, out)` | int8 GEMV：`out[j] = Σ_k x[k]·w[j·K+k]`，用 `vdot.vv` + 运行期循环 |
| `ol.gemv(x, w, out)` | `matvec` 的别名（对标 openTPU 的 `ol.dot` 名字） |
| `ol.matvec_i4(xp, wp, out)` | INT4 GEMV：`vdot4x2.vv`，`out` 长度 2N（r0/r1 交替） |
| `ol.matvec_ternary(x, wp, out)` | 三值 GEMV：`vtdot.vv`，`out` 长度 2N |

kernel 里一行 `ol.gemv(x, w, out)` 即可：

```python
@ol.jit
def kernel_gemv(x, w, out):
    ol.gemv(x, w, out)
```

IR 里能看到 `loop`（不是展开），所以 K/N 变大时汇编不膨胀。

### 3.8 host 侧帮助函数（numpy，不进 kernel）

`vdotlang.kernels.lib`：

| 函数 | 说明 |
|---|---|
| `rmsnorm(x, gamma, eps)` | float32 RMSNorm |
| `silu(x)` | x·sigmoid(x) |
| `quantize_i8(x, scale=None)` | 对称量化到 int8，返回 `(q, scale)` |
| `pack_int4(q)` | int4 值 → 每字节 2 nibble（低 nibble 在前） |
| `pack_ternary(w)` | -1/0/+1 → 2-bit 码（`01`=+1、`10`=-1），每字节 4 个码 |

`ol.quantize(x, scale)` 有两种用法：

| 场景 | 行为 |
|---|---|
| kernel 内，`x` 是 `FVec`（`ol.load` 一个 float32 buffer） | **降级成 RVV FP 指令**：`vfdiv.vf` → `vfcvt.rtz.x.f.v` → `vnclip.wx` ×2；语义 `q = clip(trunc(x/scale), -128, 127)`，4 个 float32 lane → int8 向量低 4 lane |
| host 侧，`x` 是 numpy 数组 | 对称量化，返回 `(q, scale)`；`scale` 缺省 `max|x|/127`，舍入用 `rint` |

kernel 内必须显式给 `scale`（不做 max-abs 归约；动态 scale 请在 host 算好再传进来）。

```python
@ol.jit
def quant8(xf, out):
    v = ol.quantize(ol.load(xf), 0.01)   # float32 buffer -> int8 向量
    ol.store(out, v, 0)
```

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
IR（Op 列表，含 loop 体）
   ├── runtime.interpret()  → numpy 参考解释器（逐条 IR 按硬件语义算）
   └── compiler.lower(target)  → RISC-V 汇编文本
                                 │  GNU as（patches/binutils-riscv-vdot.patch）
                                 │  riscv-none-elf-gcc -nostdlib -T tests/spike/link_spike.ld
                                 ├─ target="spike"：ELF → spike --isa=rv64gcv
                                 │    HTIF 控制台（device 1 cmd 1）打十六进制，tohost=1 退出
                                 └─ target="nemu"：objcopy -O binary → nemu -b
                                      UART16550 MMIO 0x310b0000 打十六进制，nemu_trap 退出
                                 ▼
                              stdout 十六进制 → Result.sim（numpy 数组）
```

### 5.1 三个后端

| backend | 执行 | 输出 | 退出 |
|---|---|---|---|
| `"spike"`（默认） | ELF → spike | **HTIF syscall 64（write）整行输出**（先在内存拼好十六进制串，一次 syscall 写一行） | `tohost = 1` |
| `"nemu"` | 平面镜像 → NEMU | UART16550 MMIO `0x310b0000` | `nemu_trap`（`0x0000006B`） |
| `"llvm"` | LLVM IR → `llc` → 汇编 → GNU as → ld → spike | 同 spike（HTIF syscall 整行） | `tohost = 1` |
| `"ref"` | numpy 参考解释器（不生成汇编） | — | — |

三个后端结果互相对拍：`res.ref` vs `res.sim`，`res.match` 为逐位一致。

### 5.2 LLVM IR 后端（P3-2）

`backend="llvm"` 不再手写汇编，而是发 LLVM IR（`vdotlang/llvm.py`）：

| 项 | 做法 |
|---|---|
| 值 | `Vec` = `<vscale x 8 x i8>`（vint8m1）；`Scalar` 用 alloca 存（循环变量与 `ol.local` 天然可用） |
| vdot | 调 `llvm.riscv.vdot.vv.nxv2i32.nxv8i8.nxv8i8` 等 intrinsic（`patches/llvm-riscv-vdot.patch`） |
| vtype | intrinsic 不带 vl/policy，LLVM 不会自动发 `vsetvli`；这里把 `llvm.riscv.vsetvli.i64(16,0,0)` 与 intrinsic 包进 **noinline 包装函数**，防止 LLVM 的 RVV pass 在循环里把 e8 的 vsetvli 与 e32 的 `vmv.x.s` 重排 |
| harness | 复用汇编后端的打印/退出代码（`AsmGen(external_call="kernel", emit_buffer_data=False)`），由它 `call kernel` 并提供栈 |

未支持：`ol.quantize` / float32 buffer（LLVM 后端会报 `CompileError`）。

### 5.3 批量回读（P2-2）

**批量回读（P2-2）**：spike 侧不再逐字符走 bcd 控制台，而是把一整行十六进制字符串拼在 `hexbuf` 里，
用 HTIF syscall 64（`write`，fd=1）一次写出——一个 N 元素的 buffer 从 N×9 次 tohost 往返降到 **1 次**。
`Result.asm` 里能看到 `htif_syscall` 块（magicmem：`[64, 1, buf, len]`）。

### 5.2 指令计数与周期估算

`Result` 带统计字段（从 IR 直接数，循环按迭代次数展开）：

| 字段 | 含义 |
|---|---|
| `res.stats` | 各类 IR 指令的**动态**条数：`vdot` / `vdot4x2` / `vtdot` / `vle8` / `sadd` / `sw` … |
| `res.asm_insns` | 生成汇编里真实指令行数（不含指令/标签） |
| `res.ir` | IR 指令树（含 `loop` 体） |

例：`gemv` N=3、K=32 → `stats={'smov': 3, 'smul': 36, 'vle8': 24, 'sadd': 24, 'vdot': 12, 'sw': 3}`，
即动态 `vdot` 12 条 = N × (K/8) = 3 × 4。

周期估算口径（沿用项目实测）：vdot 3 cycle 延迟、1.0 inst·cycle⁻¹ 吞吐；
因此 `vdot` 条数 × 1 cycle 是**发射下界**（未计依赖链与访存），只能作为量级参考，
不得当作实测性能。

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

结果（2026-12-21，`docs/phase3/18_vdotlang.log`）：**28/28 PASS**（spike）／27/27（ref，汇编相关项跳过）／27/27（llvm，quantize 跳过），包括：

- `dot8 = 0x78`（单条 `vdot.vv`）
- `vdot4x2` 双结果、逐 lane `vadd`/`vmul`/`vmax`、`sum(8 lane)`
- `gemv_i8` / `gemv_i4` / `gemv_ternary`（与 numpy 公式逐位一致）
- `mlp`（openTPU 风格）
- **参考解释器 == `tests/ref_vdot.py` 黄金模型**（vdot4x2 / vtdot 交叉验证）
- host 侧量化与打包（`pack_int4` / `pack_ternary`）
- **`ol.range` 运行期循环**（结果与展开版一致；汇编里 `vdot.vv` 只出现 1 次）
- **指令计数**（`stats` 里 vdot = N×(K/8)）
- **`backend="nemu"`**（dot8 = 0x78、gemv 循环，与 spike/参考一致）
- **tile 级 `ol.gemv` / `ol.matvec_i4` / `ol.matvec_ternary`**
- **`ol.quantize` 降级（RVV FP）**：float32 buffer → int8 向量，与 numpy `clip(trunc(x/scale))` 一致
- **批量回读**：16 个 int32 输出一次 syscall 取回；汇编里没有逐字符的 `0x0101000000000000` 写
- **动态形状**：`ol.range(Scalar)` 运行期边界；`stats` 记 `dynamic_loops`
- **LLVM IR 后端**：`backend="llvm"` 跑通 dot8 / gemv 循环 / mlp（IR → llc → as → ld → spike）

---

## 8. 限制与后续

| 限制 | 说明 |
|---|---|
| 形状 | `Buffer.shape` 在 trace 期固定；**循环边界**可以是运行期 `Scalar`（P2-3），**下标**也可以是运行期 `Scalar`；未做 stride/多维形状 |
| 单 program | `program_id()` 恒 0；没有 `all_gather` / `all_reduce` |
| 标量/向量寄存器有限 | 活跃值超过 12（标量）/ 29（向量）会报 `CompileError`（`ol.local` 与循环变量是钉住的） |
| 后端 | 已接 **spike / NEMU / numpy 参考 / LLVM IR**；未接香山 emu 与 RiscvTpu |
| LLVM 后端限制 | 不支持 `ol.quantize` / float32 buffer；vdot 走 noinline 包装（intrinsic 不带 vl/policy） |
| 浮点只有量化这一步 | kernel 内唯一可用的浮点路径是 `ol.quantize`（`vfdiv`/`vfcvt`/`vnclip`）；RMSNorm/SiLU 仍在 host 侧，kernel 内其余运算都是整数 |
| 回读已批量 | spike 一行一次 HTIF syscall（P2-2）；NEMU 走 UART `sb` |

后续（P2/P3，见 `ar/28_vdotlang路线图与计划.md`）：

1. ~~`ol.quantize` 降级成 RVV FP 指令~~ ✓（P2-1，2026-12-21）
2. ~~批量回读（HTIF syscall `write`）~~ ✓（P2-2，2026-12-21）
3. ~~动态形状（运行期边界）~~ ✓（P2-3，2026-12-21）；stride / 多维形状仍未做；
4. 映射到 RiscvTpu（`program_id` = tile 号，`all_gather`/`all_reduce` 走 NoC/L2）；
5. ~~换后端到 LLVM IR~~ ✓（P3-2，2026-12-21）；后续：给 intrinsic 加 vl/policy 操作数（去掉包装函数）、LLVM 后端补 quantize。

---

## 9. tile 级 SPMD：映射到 RiscvTpu（P3-1）

向量级（`vdotlang.language`）之上再加一层 **tile 级 SPMD**：`from vdotlang import tpu as tl`，
对应 RiscvTpu 的 tile 阵列（V2：4 个 tile + NoC + L2）。

```python
from vdotlang import tpu as tl

@tl.kernel(S=4)                       # S 个 slice = S 个 tile
def mlp(h, gamma, w_gate, w_up, w_down, out):
    pid = tl.program_id()             # tile 号 0..S-1
    h  = tl.load(x)
    xs = tl.quantize(rmsnorm(h.astype(np.float32), tl.load(gamma), 1e-5))[0]
    g  = tl.dot(xs, w_gate)           # [M, F/S]
    u  = tl.dot(xs, w_up)
    a  = tl.all_gather(tl.relu(g) * u)         # [M, F]
    C  = a.shape[1] // tl.num_programs()
    y  = tl.all_reduce(tl.dot(a[:, pid*C:(pid+1)*C].astype(np.int8), w_down))
    if pid == 0:
        tl.store(out, h + y)
```

| 原语 | 语义 | 对应 RiscvTpu |
|---|---|---|
| `tl.program_id()` / `tl.num_programs()` | slice 编号 / slice 数 | tile 号 / tile 数 |
| `tl.dot(a, w)` | a[M,K] int8 × w[N,K] int8 → [M,N] int32 | MXU prec=0 的整数域 |
| `tl.all_gather(x)` | 各 slice 的 x 沿最后一维拼接 | 跨 tile 汇聚（V2 NoC/L2） |
| `tl.all_reduce(x)` | 各 slice 的 x 求和 | 跨 tile 归约 |
| `tl.load(t)` / `tl.store(out, v)` | tile 读写 | DRAM/TMEM 搬运 |
| `tl.quantize` / `tl.rmsnorm` / `tl.silu` / `tl.relu` | host 侧数值 | 量化前端 / epilogue |

**执行模型**：S 个 slice = S 个 Python 线程 + `threading.Barrier`；入参是长度 S 的 list 时按 slice 分片。

**边界（诚实口径）**：`dot` 是 numpy 精确整数矩阵乘（模拟 MXU），`all_gather`/`all_reduce` 用共享内存
（模拟 NoC/L2），**不是 Verilator RTL**；真 RTL 回归见 `RiscvTpu/tests/run_tpu_tests.py`。
数值契约与 `RiscvTpu/tests/ref_tpu.py` 一致——测试里用 `ref_tpu.group_sum`（prec=0）做了交叉验证。

```bash
python3 tests/test_vdotlang_tpu.py     # 7/7 PASS
```
