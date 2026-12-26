# VDot 形式化验证（Yosys sat）

> 提交版：2026-12-26。对应整体设计中的“形式化验证”环节；证明对象为模块级 `VDot.v`。

> 工具：Yosys 0.52 自带 `sat`（内置 SAT 求解器，无需 z3/boolector）。
> 平台：[formal/vdot_formal.v](../formal/vdot_formal.v)；脚本：[scripts/formal_vdot.sh](../scripts/formal_vdot.sh)；
> 日志：[docs/phase4/10_formal_vdot.log](phase4/10_formal_vdot.log)。

## 1. 证明了什么

形式化平台实例化 `rtl/verilog/VDot.v`，另写一份**组合参考模型**（三条指令的语义，逐位对应
`tests/ref_vdot.py`），把参考结果延迟 3 拍与 DUT 的 EX1→EX2→WB 流水对齐，然后对以下性质做证明：

| 性质 | 内容 |
|---|---|
| **P1 写回正确性** | `out_valid` 时 `out_vd` 等于参考结果（三模式：vdot / vdot4x2 / vtdot） |
| **P2 valid 对齐** | `out_valid == 延迟后的 (in_valid && legal && !vl_zero)` |
| **P3 非法指令** | `out_illegal == 延迟后的 (in_valid && !legal)` |
| **P4 互斥** | `out_valid` 与 `out_illegal` 不同时为 1 |
| **P5 dirty** | `out_dirty == out_valid` |
| **P6 高位清零** | INT8 模式 `out_vd[127:32] == 0`；双结果模式 `out_vd[127:64] == 0` |
| **P7 vl=0 不写回** | `in_vl_zero` 延迟 3 拍后不会出现 `out_valid` |

其中 `legal = in_vm && in_sew==0 && in_lmul==0 && in_mode!=3`（与 RTL 的合法性判定一致）。

## 2. 怎么证的

```bash
bash scripts/formal_vdot.sh
```

内部命令：

```
read_verilog -formal -sv formal/vdot_formal.v rtl/verilog/VDot.v
prep -top vdot_formal -flatten
sat -seq 4 -tempinduct -set-init-zero -set-at 1..4 reset 0 \
    -prove p1 1 -prove p2 1 -prove p3 1 -prove p4 1 \
    -prove p5 1 -prove p6a 1 -prove p6b 1 -prove p7 1
```

- **时间归纳（temporal induction）**：`-seq 4 -tempinduct`。工具从 induction length 1 起逐步加长，
  在 **length 3** 收敛（`Induction step proven: SUCCESS!`）——即 **无界证明**：从复位状态出发，
  对**所有**输入序列、**所有**时刻都成立。
- **初态**：`-set-init-zero`。VDot 的复位分支把所有寄存器都清 0，因此「初态全 0」= 复位后的状态；
  证明期间 `reset=0`。
- **输入**：`in_vs1/in_vs2/in_valid/in_vm/in_sew/in_lmul/in_mode/in_vl_zero` 全部自由（未加约束）。

## 3. 结果

```
Induction step proven: SUCCESS!
FORMAL VDot (induction): PASS
MUTATION: PASS（改错参考模型 → 证明失败，harness 非空真）
FORMAL VDot: PASS
```

日志：[docs/phase4/10_formal_vdot.log](phase4/10_formal_vdot.log)（约 3.5 分钟，SAT 211 s）。

## 4. 非空真（变异测试）

把参考模型的三值码映射改错（`2'b11` 也当作 +a），同一 harness 立刻报
`SAT temporal induction proof finished - model found for base case: FAIL!`（12 秒）。
说明证明不是「永远成立」的空真。

## 5. 边界（未覆盖）

| 未覆盖 | 说明 |
|---|---|
| 香山集成层 | 形式化只针对模块级 `VDot.v`；`FuType`/译码/VFEX0 集成、`ctrlPipe`/写回竞争由程序级 difftest 覆盖（chain=4） |
| Chisel 包装 | `rtl/chisel/VDot.scala` 与 `VDotCore.sv` 未纳入形式化（用同向量仿真等价回归 3047 条） |
| 非法指令的架构行为 | P3/P4 只证明 `out_illegal` 脉冲与不写回；异常注入/流水线冲刷在香山侧 |
| 时序/面积 | 形式化只证功能；时序见 OpenSTA（pre-layout，非签核） |
| 参数化 | 证明用的是默认参数（VLEN=128/K=8/ACC_W=20/DUAL_W=12/TERN_W=9） |

## 6. 与其它验证的关系

| 手段 | 覆盖 |
|---|---|
| 形式化（本页） | **穷尽**所有输入组合、所有时刻的模块级功能性质 |
| 单元仿真（3047 条） | 具体向量的逐位比对 + 覆盖率 55/55 |
| NEMU 协同（3032 条） | RTL ↔ NEMU 模型一致 |
| FU difftest（48 条 × chain=1/4） | 香山 emu 内程序级行为 |
| 随机压力（1,050,000 条） | 长序列随机输入 |
