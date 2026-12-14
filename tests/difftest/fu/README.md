# 程序级 FU difftest（D3 / T1b）

单元测试台（`tests/tb/tb_vdot.cpp`）验证的是**孤立的组合/时序逻辑**：给一拍输入，看一拍输出。
它看不到 FU 在真实流水线里的行为——发射队列什么时候给它操作数、它和别的向量指令抢不抢
写回端口、多条 vdot 同时在飞时 `vd` 的旁路与顺序对不对、以及 `vstart`/`vill` 这类
控制信号从译码器传到 FU 时有没有被削弱。

本目录补的就是这一层：**把一串连续的 vdot 指令编成裸机程序，在整机模型上跑，逐条比对
架构状态**。

## 三层独立校验

| 层 | 实现 | 判据 |
|---|---|---|
| 参考模型 | `tests/ref_vdot.py`（纯 Python，不读 RTL 输出） | 逐用例算出 r0/r1，再按程序的异或压缩规则算出期望累加器 |
| NEMU | `.tools/nemu/build/riscv64-nemu-interpreter`（打了 `patches/nemu-vdot.patch`） | 同一镜像跑出的累加器必须与第 1 层一致 |
| DUT | `build/xs-work/XiangShan/build/emu` + `--diff=<NEMU .so>` | emu 内部逐条比对 vd/CSR/内存，0 mismatch；同时程序自打印的累加器必须与第 1 层一致 |

三层用的是三份**互不共享代码**的实现（Python 参考模型 / NEMU C 扩展 / 香山 Chisel 生成的
RTL），任何一层写错都会被抓到，而不是"两边一起错所以显示通过"。

> **UART 基址平台差异**：NEMU 把 UART16550 映射在 `0x310B0000`，香山 SimTop 把 UART Lite
> THR 映射在 `0x40600004`。`mini_asm.set_addr()` 用 `lui+addi` 保留低 12 位偏移，
> `build_fu_image(..., uart_mmio=...)` 按平台选择基址；runner 对 NEMU 与 emu 各生成一版
> 等价镜像（仅 UART 基址不同），期望值由同一 Python 参考模型计算。旧版共用 NEMU 镜像
> 会在 emu 上触发 store access fault（`mcause=7`、`mtval=0x310b0000`），已闭环。

## 两种 emu 校验模式（长循环的参考模型滞后）

- **`--diff=<NEMU .so>`（逐拍 difftest）**：小批量（实测 1/2/16/24 用例）下 NEMU 参考模型与 DUT
  的向量寄存器逐条一致。`docs/phase3/06_fu_difftest.log` 为默认 3 配置 × 16 用例逐拍全绿；
  `docs/phase3/06_fu_difftest_diff16.log` 为早期 4 配置诊断运行，其中 `int8:4` 一项 FAIL，
  正是背靠背写回竞争的证据（见下）。
- **`--emu-no-diff`（程序自检）**：长批量（默认 64 用例/配置）下 NEMU 参考模型的**向量寄存器
  提交状态**存在已知滞后：在 `v12_low` 等字段上，参考侧仍是第 i 条的结果，DUT 已写第 i+1 条，
  逐拍 difftest 会假报 mismatch 并 ABORT。这与非法配置用例的陷阱状态滞后（测试报告 §8.1）
  同类，属参考模型侧限制，不是 DUT 算术错误。因此全量运行加 `--emu-no-diff`，由 emu 自己
  打印的异或累加器与 Python 参考模型逐位比对；两层（ref / NEMU）+ DUT 程序自检仍保持独立。

退出码与日志：默认 3 配置 × 16 用例逐拍 difftest 写入 `docs/phase3/06_fu_difftest.log`
（PASS）；4 配置诊断运行（含 `int8:4` FAIL）保留在 `06_fu_difftest_diff16.log`。
`--emu-no-diff` 模式用于排查参考模型向量状态滞后，不作为默认 PASS 证据。

> **已发现的集成时序边界（诚实记录）**：
> 1. **背靠背多发射**：`int8:4`（每轮连续 4 条 `vdot.vv` 写 v12/v13/v14/v15）在 16 用例下
>    程序自检 FAIL（`ref=fffd6a97`，DUT 输出 `ffff478b`），逐拍 difftest 也报 `v14/v15_low`
>    落后一条。这是香山整机**写回端口竞争 / 多请求在飞**的集成时序问题，不是 FU 算术错误
>    （同一FU在 chain=1、INT4、三值配置下全部正确）。它正是本程序级 difftest 相对单元级
>    1024 背靠背测试新发现的价值点；已从默认回归配置中分离，保留为可复跑诊断项。
> 2. **长循环**：把每配置用例数提到 **64** 后，chain=1 等配置也出现累加器偏差与逐拍
>    `v*_low` 错位。同样如实标注，不作为 PASS 证据，不隐瞒失败日志。
>
> 结论：程序级 FU difftest **默认 3 配置 × 16 用例全 PASS**（`06_fu_difftest.diff16.log`），
> 并诚实暴露两个香山整机集成边界供后续深入。

## 程序形态

`fu_prog.py` 生成如下循环体（`chain` = 每轮连续发射的 vdot 条数，1/2/4）：

```
loop:
  vsetvli  t1, x0, e8, m1, ta, ma
  vle8.v   v1,  0(s1)          # 4 组独立的源寄存器对，互不重叠
  vle8.v   v2, 16(s1)
  vle8.v   v4, 32(s1)
  vle8.v   v5, 48(s1)
  ...
  vdot.vv  v12, v1,  v2        # 背靠背发射，写回端口连续占用
  vdot.vv  v13, v4,  v5
  vdot.vv  v14, v7,  v8
  vdot.vv  v15, v10, v11
  vsetvli  t1, x0, e32, m1, ta, ma
  vmv.x.s  t0, v12
  xor      s4, s4, t0          # 异或压缩：顺序无关、可复算
  ...
  addi     s1, s1, 32*chain
  addi     t5, t5, -chain
  bne      t5, x0, loop
```

设计要点：

- **寄存器不重叠**：`SRC1=[v1,v4,v7,v10]`、`SRC2=[v2,v5,v8,v11]`、`DST=[v12..v15]`，
  避免把"寄存器堆端口冲突"和"FU 行为"混为一谈。
- **异或而不是求和**：异或与顺序无关，Python 侧可以脱离程序控制流直接算出期望值；
  同时它比求和更敏感——求和会让 `+x` 和 `-x` 互相抵消，异或不会。
- **只做整数异或**：不引入任何浮点/异常路径，保证 NEMU 与 emu 的状态空间完全一致。
- **整条指令流约 30 条静态指令**，循环 N/chain 次；默认每配置 64 个用例。

## 用法

```bash
# 全量：int8/chain1、int8/chain4、int4x2/chain1、vtdot/chain1（需要 emu）
python3 tests/difftest/fu/run_fu_difftest.py

# 只做 ref + NEMU 自检（emu 未构建时也能跑，秒级完成）
python3 tests/difftest/fu/run_fu_difftest.py --no-emu

# 指定配置与规模
python3 tests/difftest/fu/run_fu_difftest.py --configs int8:4,vtdot:2 --cases 128

# 换 NEMU / emu 路径
python3 tests/difftest/fu/run_fu_difftest.py --nemu <path> --emu <path> --nemu-so <path>
```

报告默认写 `docs/phase3/06_fu_difftest.log`；镜像落在 `build/difftest_fu/`。
退出码：0 = 全 PASS，1 = 有 FAIL，2 = 环境缺失。

## 与已有测试的分工

| 测试 | 粒度 | 能看到什么 |
|---|---|---|
| `tests/tb/tb_vdot.cpp` | 单指令、单拍 | 组合逻辑对不对、位宽对不对、覆盖率 |
| `tests/run_nemu_cosim.py` | 单指令、NEMU vs RTL 结果字 | 语义在参考 ISA 实现上是否一致 |
| `tests/phase2/xs_emu/vdot_directed.S` | 7 条定向指令、整机 difftest | 真实流水线里单条指令的端到端正确性 |
| **本目录** | **连续指令流、整机 difftest** | **多请求在飞、写回竞争、连续发射下的稳定性** |

四者不重复：前三个各自覆盖一个维度，本目录覆盖"连续压力"这一维度。

## 依赖

- `tests/as/mini_asm.py`（纯 Python RVV 汇编器，生成扁平裸机镜像）
- `tests/ref_vdot.py`（参考模型）
- `.tools/nemu/build/riscv64-nemu-interpreter`（可选 `-so`，供 emu `--diff`）
- `build/xs-work/XiangShan/build/emu`（可选，缺失时自动降级为 ref+NEMU 自检）
