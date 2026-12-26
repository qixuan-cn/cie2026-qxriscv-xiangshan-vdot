# vdot 指令族工具链使用指南

> 提交版：2026-12-26。对应整体设计中的“工具链与上游生态”环节。

> 目标：让开发者**不改工具链、不手查编码**就能在 C / 汇编里使用 `vdot` 指令族。
> 本文档描述的两条路径均为**零依赖**——不需要给 binutils / LLVM 打补丁。

---

## 1. 三条指令速查

| 指令 | funct6 | 编码示例 | 语义 | 结果 |
|---|---|---|---|---|
| `vdot.vv` | `111111` | `vdot.vv v3,v1,v2` = `0xFE2081D7` | 8 × int8 点积 | `vd[31:0]`，高位零 |
| `vdot4x2.vv` | `111110` | `vdot4x2.vv v3,v1,v2` = `0xFA2081D7` | 16 × int4（每字节 2 nibble） | `vd[31:0]`=r0，`vd[63:32]`=r1 |
| `vtdot.vv` | `111101` | `vtdot.vv v3,v1,v2` = `0xF62081D7` | 16 × 三值（2-bit 码） | 同上 |

公共约束：`SEW=8`、`LMUL=1`、`vm=1`、`vstart=0`。其他配置触发非法指令。

---

## 2. 路径 A：C intrinsic（推荐）

头文件：[include/riscv_vdot.h](../include/riscv_vdot.h)

```c
#include <riscv_vector.h>
#include "riscv_vdot.h"

size_t vl = __riscv_vsetvl_e8m1(16);
vint8m1_t a = __riscv_vle8_v_i8m1(pa, vl);
vint8m1_t b = __riscv_vle8_v_i8m1(pb, vl);
vint32m1_t r = __riscv_vdot_vv_i8m1(a, b);
int32_t sum = vdot_result_lo(r);            // 单结果
int32_t hi  = vdot_result_hi(r);            // 双结果模式的 r1
```

**可用函数**：

| 函数 | 说明 |
|---|---|
| `__riscv_vdot_vv_i8m1(vs1, vs2)` | `vdot.vv` |
| `__riscv_vdot4x2_vv_i8m1(vs1, vs2)` | `vdot4x2.vv` |
| `__riscv_vtdot_vv_i8m1(vs1, vs2)` | `vtdot.vv` |
| `vdot_result_lo(r)` | 取 `vd[31:0]` |
| `vdot_result_hi(r)` | 取 `vd[63:32]` |

**实现原理**：用 `register vint8m1_t r asm("v1")` 把操作数固定到 `v1`/`v2`，
结果读 `v3`，指令用 `.word <常量编码>` 发出。GCC 会直接把数据装进固定寄存器
（实测 `vle8.v v1,(a0)` 零额外搬运），因此**没有性能损失**。

---

## 3. 路径 B：汇编宏

宏文件：[include/vdot_macros.inc](../include/vdot_macros.inc)

```asm
.include "vdot_macros.inc"

VDOT_VV     3, 1, 2       # vdot.vv    v3, v1, v2
VDOT4X2_VV  12, 4, 5      # vdot4x2.vv v12, v4, v5
VTDOT_VV    13, 10, 11    # vtdot.vv   v13, v10, v11
```

寄存器参数必须是**数字字面量**（0–31），因为 `.word` 表达式里无法对 `v3` 求值。

---

## 4. 端到端示例

[examples/vdot_demo.c](../examples/vdot_demo.c) 演示完整用法：

```bash
bash examples/build.sh                    # 默认 UART = NEMU 的 0x310b0000
.tools/nemu/build/riscv64-nemu-interpreter -b examples/build/vdot_demo.bin
```

预期输出：

```
vdot     = 00000078 (expect 00000078)
vtdot    = 00000008 (expect 00000008)
RESULT: PASS
```

在香山 emu 上运行需换 UART 基址：

```bash
UART_BASE=0x40600004 bash examples/build.sh
```

---

## 5. 编码计算方式（手写时参考）

```
insn = (funct6 << 26) | (1 << 25) | (vs2 << 20) | (vs1 << 15) | (vd << 7) | 0x57
       └ [31:26]        └ vm=1    └ [24:20]    └ [19:15]    └ [11:7]  └ opcode
```

例：`vdot.vv v3, v1, v2`

```
(0x3F << 26) = 0xFC000000
(1    << 25) = 0x02000000
(2    << 20) = 0x00200000
(1    << 15) = 0x00008000
(3    <<  7) = 0x00000180
              0x00000057
-------------------------
              0xFE2081D7
```

---

## 6. 上游补丁路径（可选，非必需）

若要 `vdot.vv v3,v1,v2` 直接被汇编器识别（而非宏或 `.word`），需要：

| 项 | 位置 | 状态 |
|---|---|---|
| GNU as 指令定义 | `opcodes/riscv-opc.c` + `include/opcode/riscv-opc.h` | **已做（2026-12-15）**：`patches/binutils-riscv-vdot.patch`，`as`/`objdump` 实测 `vdot.vv v3,v1,v2`→`fe2081d7` |
| LLVM MC 定义 | `llvm/lib/Target/RISCV/RISCVInstrInfoV.td` + `RISCVFeatures.td` + `IntrinsicsRISCV.td` | **已做（2026-12-15）**：`patches/llvm-riscv-vdot.patch`（3 文件 +53 行）；Xcievdot feature gate（未启用报 requires）；llvm-mc 实测汇编/反汇编。**IR intrinsic 部分已打通**：`int_riscv_vdot_vv`/`vdot4x2_vv`/`vtdot_vv` + 选择模式；llc 实测三条 intrinsic 均选出 `vdot.vv`/`vdot4x2.vv`/`vtdot.vv`（源类型 `<vscale x 8 x i8>` = vint8m1/nxv8i8，结果类型 `<vscale x 2 x i32>` = vint32m1/nxv2i32）；未启用 Xcievdot 时拒绝 |
| LLVM 端到端 | `tests/llvm/vdot_intrinsic.ll` + `harness.S` | **已做（2026-12-16）**：`scripts/llvm_e2e_check.sh`，IR→llc→GNU as→ld→spike 实跑 PASS（结果 0x78）；注：IR 类型用 `<vscale x 8 x i8>`、链接需 `-code-model=medium`、harness 需先 `vsetvli e8,m1` |
| LLVM 回归测试 | `tests/llvm/vdot-mc.s` + `tests/llvm/vdot-intrinsic.ll` | **已做（2026-12-16）**：`scripts/llvm_lit_vdot_check.sh`（FileCheck），MC 正/负例 + CodeGen 正/负例 4 项 PASS |
| Clang RVV builtin | `clang/include/clang/Basic/riscv_vector.td` | **已做（2026-12-16）**：`patches/clang-riscv-vdot.patch`（1 文件 +19 行）；三条 `RVVBuiltin`（`HasMasked=false, HasVL=false, RequiredFeatures=["xcievdot"]`，返回 `vint32m1_t`）：`__riscv_vdot_vv_i8m1` / `__riscv_vdot4x2_vv_i8m1` / `__riscv_vtdot_vv_i8m1`；`clang -march=rv64gcv_xcievdot -S` 直接出三条指令，未启用报 `builtin requires at least one of the following extensions: xcievdot`；`scripts/clang_vdot_builtin_check.sh` 正例/负例/端到端 3 项 PASS（日志 `docs/phase3/17_clang_vdot_builtin.log`） |
| GCC/LLVM intrinsic | 编译器内置函数 | **已做（Clang，2026-12-16）**：见上「Clang RVV builtin」；GCC 侧仍需 `include/riscv_vdot.h` 头文件路径 |

> 结论：**路径 A/B 已足以让第三方开发者使用本指令族**；上游补丁是锦上添花，
> 且依赖上游接受，不宜作为可用性的前置条件。

---

## 7. 已知限制

| 限制 | 说明 |
|---|---|
| 多条 vdot 背靠背 | **已修复（2026-12-15）**：根因是 FU 用当前输入的 vs1/vs2 计算而 pdest 来自 3 拍后的 ctrlPipe；现已用 `pipeReg` 把源操作数流水，`chain=4` 三模式全 PASS。无需再插读回依赖 |
| 无掩码 / LMUL>1 | 指令本身不支持（会触发非法指令） |
| `vstart != 0` | 不支持断点续传，触发非法指令（RVV 1.0 §3.7 允许） |
| 累加器位宽 | INT8 20-bit、INT4/三值 12-bit；多次累加需软件处理溢出 |
