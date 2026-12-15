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

## 两种 emu 校验模式

- **`--diff=<NEMU .so>`（逐拍 difftest）**：emu 内部逐条比对 vd/CSR/内存。`chain=1` 的 3 个
  配置 16 用例全绿（`docs/phase3/06_fu_difftest.log`）；`chain≥2` 会报 `v*_low` 错位 ——
  **这是真实缺陷，不是参考模型假报**（见下节）。
- **`--emu-no-diff`（程序自检）**：不看 difftest，只由 emu 跑程序、程序自己打印异或累加器，
  再与 Python 参考模型比对。`chain≥2` 同样错 —— 两条独立路径同时指向 DUT，交叉确认了缺陷真实存在。

退出码与日志：`chain=1` 全绿日志 `docs/phase3/06_fu_difftest.log`；早期 4 配置诊断
（含 `int8:4` FAIL）保留在 `06_fu_difftest_diff16.log` 作为缺陷证据。

> 更正说明：本文件 2026-12-14 早前版本把 `chain≥2` 的失败解释为「NEMU 参考模型向量寄存器
> 提交状态滞后」。P0 阶段用 `--no-diff` 程序自检 + `vmul` 对照 + 加载校验三方交叉后确认：
> **参考模型没有滞后，是 DUT 写回确实丢了结果**。该错误解释已删除。

> **已定位的缺陷（2026-12-14，P0 阶段）**
>
> 程序级 difftest 发现：**多条 `vdot.vv` 同时在飞时，写回结果会丢失/重复**。最小复现是
> 两条背靠背 vdot 写不同目的寄存器：
>
> | 场景 | 期望 | emu 实测 |
> |---|---|---|
> | 2 条 vdot | `78 10` | `10 10`（第 1 条丢失，第 2 条写两次） |
> | 3 条 vdot | `78 10 60` | `78 60 60`（第 2 条丢失，第 3 条写两次） |
>
> 单条 vdot（`chain=1`）与 `vmul.vv` 背靠背均正确，4 条背靠背 `vle8.v` 也正确，
> 不是测试程序问题、不是加载问题、不是延迟声明问题（latency 3→2 决定性实验仍错）。
> 完整定位见 [ar/12_P0_chain根因定位记录.md](../../../ar/12_P0_chain根因定位记录.md)。
>
> **根因（2026-12-15 锁定）**：多条 `vdot` **无任何依赖地背靠背**时，第二条的结果会覆盖
> 第一条的目的寄存器。**在两条之间插入形成 RAW 依赖的读回（`vmv.x.s`）即可规避** ——
> `diag_vdot2_staged.py` 在 emu 上输出 `00000078 | 00000078 00000010`，与 NEMU 完全一致。
> 规避零成本（累加本来就要读回），`lib/` API 天然满足。
>
> 诊断脚本：`diag_vdot2.py`（2 条）、`diag_vdot3.py`（3 条）、`diag_loads.py`（加载校验）、
> `diag_ctrl_vadd.py`（vmul 对照）、`diag_vdot2_staged.py`（分阶段读回，规避验证）。
>
> 已排除 7 类假设：延迟声明、背靠背干扰、读回太早、加载错误、地址 WAR、写回端口竞争、
> 通用向量路径。**不得宣称**多条 vdot 无依赖背靠背时结果正确，也不得把单元级
> 「背靠背 1.0 inst/cycle」外推为系统级吞吐。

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

## 用例选择与实验开关

| 选项 | 作用 |
|---|---|
| `--select first`（默认） | 按文件顺序取前 N 条 |
| `--select boundary` | 边界优先：`TC-4B*`（极值/双结果/nibble 序）→ `TC-4F*`（正/负/混合/零）→ 其余 |
| `--select random --seed N` | 按种子随机抽样，可复现 |
| `--gap` | 背靠背 vdot 之间插 `vsetvli` |
| `--pad N` | 读回前插 N 条 nop |
| `--same-src` / `--dup-src` | 复用同一对源寄存器 / 同一用例不同寄存器 |
| `--inline-acc` | 每条 vdot 后立即读回累加（强制 1 条在飞） |

这些开关用于定位 P0 缺陷（见上节），正常回归不需要。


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