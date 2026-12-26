# cie2026-qxriscv-xiangshan-vdot

2026CIE 全国 RISC-V 高水平创新及应用大赛参赛作品：面向边缘 AI 推理的**香山昆明湖 V2 自定义向量点积指令族**。

- 目标平台：香山（XiangShan）昆明湖 V2
- 指令约束：`SEW = 8`，`VLEN = 128`，分组长度 `K = 8`
- 三条指令：`vdot.vv`（INT8）、`vdot4x2.vv`（INT4 打包、双结果）、`vtdot.vv`（BitNet b1.58 三值、双结果）
- 交付范围：环境验证 → 指令语义与 RTL 实现 → NEMU 协同仿真与性能分析 → 工具链与上游生态（GNU as / spike / LLVM / Clang）→ 形式化 / FPGA / 后端 RTL-to-GDS
- 后续演进：**RiscvTpu V1 → V1.5 → V2.0**（tile 级 TPU，含系统外壳与四 tile 集群，见下文）

## 阅读路径：主线与扩展

本仓库内容分三层，**主线证据闭环，扩展独立成章、不替换主线结论**：

| 层次 | 内容 | 对应章节 | 定位 |
|---|---|---|---|
| **主线（赛事必交 M1–M5）** | 环境部署 → `vdot` 三指令语义/RTL → NEMU 协同 → 香山 emu 集成与加速比 → 综合评估 | §差异化创新、§综合结果、§项目状态、§复现 | 赛事要求的主线交付，证据已入库 |
| **扩展一：架构延伸** | RiscvTpu V1 / V1.5 / V2.0：把寄存器级点积延伸到 tile 级矩阵引擎，含系统外壳与四 tile 集群 | §RiscvTpu V1 / V1.5 / V2.0 | 回答"一条指令如何放大成一个 TPU"，不新增 opcode |
| **扩展二：应用验证** | VDOT-LLM：用 `vdot.vv` 承载 Qwen2.5-0.5B-Instruct 线性层 | §VDOT-LLM | 回答"这条指令在真实模型里有没有用" |
| **工具链与上游生态** | GNU as / spike / LLVM MC / LLVM IR intrinsic / Clang RVV builtin 全套支持 | §已完成并验证、§复现「工具链」 | 回答"这条指令能不能真的被写出来、编出来、跑起来" |
| **扩展三：实物验证** | 安路 EG4S20 低端 FPGA：RTL → Verilator → Yosys → TD 5.6.4 → 比特流 → JTAG → 板载串口/LED | §安路 FPGA 实物验证 | 回答"这套指令能不能真的跑在硅片上" |
| **扩展四：后端物理实现** | VDot 模块 RTL-to-GDS：ECOS Studio 21 步、DRC/LVS/LEC/STA/功耗/EMIR、最终 GDS | §后端 RTL-to-GDS | 回答"这套 RTL 能不能真的变成版图" |

> 主线（指令 → RTL → 香山 emu → 加速比 → 面积），两个扩展 + 工具链生态；数值口径统一按 §数值口径速查卡。

## 最新进展（2026-12-26）

| 方向 | 最新结果 |
|---|---|
| 后端 RTL-to-GDS | **VDot 模块 21/21 步**（ECOS Studio + ICS55 55nm）：Die 42,683.4 µm²、Setup +2.448 ns、Hold +0.100 ns、Fmax 132 MHz、DRC 0、LVS MATCHED、LEC IDENTICAL、Total Power 0.7405 mW、GDS 15.4 MB；详见 [后端报告](docs/submission/VDot_RTL-to-GDS后端物理实现.md) |
| 形式化 | Yosys SAT 时间归纳证明 7 条性质，induction length 3 收敛（无界）；变异测试确认非空真 |
| 安路 FPGA | A/A+/B/C 全部上板通过 + SPI Flash 常驻（273 条 trace、12,436 B、断电重启一致） |
| RiscvTpu | 87/87、37 目标 lint；T3a/T3b 已把 TPU 设备挂载到香山 emu；Yosys 完整 tile 引擎 218,735 单元 |
| VDOT-LLM | 完整前向捕获 169 层；每模式选 5 个代表层逐位验证，三模式均 `max_abs_diff=0`；`demo_sim.sh` 一条命令完成生成 + NEMU 验证；QAT 小实验 float 0.881 / PTQ 0.590 / QAT 0.687 |
| 工具链 | GNU as/spike/LLVM/Clang 四份补丁全部通过；vdotlang 四后端（spike 28/28、ref 27/27、llvm 27/27、tpu 7/7） |

> 提交包：`submission_bundle/`（v2.0）含整体设计总览、后端报告与 GDS、形式化/工具链/FPGA/QAT 专题、全量测试报告与阶段七视频。


## 差异化创新（一句话）

本设计走**双结果双累加流**（一条指令产出两个独立 8-lane 部分和）与 **BitNet b1.58 三值融合**（16 MAC/指令、零乘法器、权重相对 INT8 4× 压缩），且不修改既有 VFu 与调度器。

### RiscvTpu：把创新从"指令"推到"系统"（V1 / V1.5 / V2.0 均已实现）

一句话：**openTPU 用私有宏指令做 TPU，我们用 RISC-V 做 TPU** —— 同一套 RISC-V 指令流从标量核贯到 tile 引擎，不加 opcode、不换工具链。规格基线见 [RiscvTpu/](RiscvTpu/README.md)。

| 层次 | 创新点 | 现状 | 对照 |
|---|---|---|---|
| **指令级** | 双结果双累加流 + 三值融合；INT4 单位 MAC 面积仅为 INT8 的 1/4 | 已实测 | 对标量 9.8×、对 RVV 11.8× |
| **架构级** | **三层计算塔**：标量核（控制/采样）→ RVV + `vdot` 三指令（GEMV/epilogue/量化）→ MXU tile 引擎（GEMM）；控制面是 64 B 描述符 + CSR，**除已有三条 `vdot` 外 opcode 零新增** | **V1**：8 个 SV 模块 + 41/41 tile 用例 + 28/28 设备级 difftest；**V1.5**：SQ/CQ + AXI4-Lite BAR0 + 片上 L2 + DMA + 中断向量化 + PCIe EP/MSI-X + 驱动与描述符生成器；**V2.0**：4 tile + 简化 NoC + 共享 L2 + 调度/同步 + HBM2e 数字接口 + L2 缓存 + int4 group/fp8/bf16/2:4 稀疏 | openTPU 需 16 条私有宏指令 + 自研编译器 |
| **应用级** | **"位宽即速度"的端侧推理**：prefill 计算受限、decode 带宽受限，同一流水按 `prec` 在 int8/int4/三值间切换 | **已 demo**：Qwen2.5-0.5B-Instruct 端到端生成，NEMU 上真实执行 `vdot.vv` 并逐位验证；7B 仍为规划 | 7B 模型 decode 上限 2.4 / 4.9 / 9.8 tok/s（17.07 GB/s） |

三个落地方案：

1. **可对拍性作为设计约束**：tile 级每个结果都必须能用一组 `vdot` 指令逐位复算；scale 行格式与 openTPU 兼容，量化产物可互换，因此"向量路径"与"矩阵路径"永远互为参照，不存在"两套数值各说各话"。
2. **边缘场景的取舍**：不做图编译器、不做训练，只交付 GEMM / GEMV / QUANT 三件套 + 驱动 + 描述符生成器；保持标准 RISC-V 工具链兼容，不依赖私有 ISA 的自建软件栈。
3. **可裁剪的面积-算力曲线**：`D`/`MCOLS`/`WPB` 全参数化，≈53.5k LUT 的 V1 预算可降到 mini 配置；同一份 RTL 覆盖 int8 边缘视觉、int4 端侧 LLM、三值 BitNet 三类负载。

## 综合结果

Yosys 0.52 工艺无关综合（`synth -noabc; techmap`，2026-11-10 本机实跑），同一流程对三模式与 INT8 单模式各跑一遍：

| 配置 | 通用单元 | 触发器 | 最长 R2R | GE 估算 |
|---|---|---|---|---|
| **三模式（现行）** `vdot` / `vdot4x2` / `vtdot` | **7427** | **356** | **25 级** | **≈10.1k–15.8k** |
| INT8 单模式（对照） | 4187（历史 4186） | 172 | 25 级 | ≈5.35k–8.38k |
| 增量 | **+3240（+77.4%）** | **+184** | **0（不变）** | ≈+89% |

**PDK 映射面积（2026-11-30 新增）**：用浙江创新 `icsprout55-pdk`（ICS55 v2，9 轨 SVT，TT 1.2V/25°C NLDM）对三模式 `VDot.v` 做标准单元映射综合，得到 **15,653.52 µm² / 4,936 单元 / 358 FF（≈10.87k GE，NAND2=1.44 µm²）**，其中时序单元占 16.47%；映射后门级网表跑完整向量集 **3047/3047 PASS**，与 RTL 输出逐项一致。证据：[07_yosys_synth_pdk55.log](docs/phase4/07_yosys_synth_pdk55.log)、[scripts/synth_pdk55.sh](scripts/synth_pdk55.sh)。该结果**不含**布局布线/线面积与 SRAM，是逻辑综合面积，不是签核结果。

三条结论：

1. **面积代价换吞吐**：+77% 单元换来 MAC/cycle 由 8 提升到 16（INT4/三值），并用零乘法器路径支持 BitNet b1.58；GE 口径约 +89%。
2. **时序不受影响**：三模式与单模式最长寄存器到寄存器路径均为 **25 级**，起点 `s1_prod[1][1]`→终点 `s2_sum[15]` 完全一致。新增的 INT4/三值通路更窄（4×4 乘法、12-bit 树），没有进入关键路径。
3. **INT4 单位面积效率最高**：INT8 为 512 部分积/8 MAC = 64/MAC，INT4 为 256 部分积/16 MAC = 16/MAC，单位 MAC 的乘法器面积只有 INT8 的 **1/4**。

证据：[06_yosys_synth_3mode.log](docs/phase4/06_yosys_synth_3mode.log)、[05_yosys_synth_int8_recheck.log](docs/phase4/05_yosys_synth_int8_recheck.log)；完整拆解见 [release_report.md §3](docs/phase4/release_report.md)。
口径：generic 单元数（2 输入门）与拓扑深度；PDK 侧已给出 55nm 逻辑综合面积（µm²），但**无布局布线、无时序签核（ns/GHz）**。

**RiscvTpu 侧最新收敛（2026-11-29，Verilator 仿真级）**：int8/fp8 在 `K=2048` 时利用率 **97.25%**（1,053 cycles），`K=1024` 时 **94.6%**（541 cycles），int4/三值/稀疏 4,189 cycles（48.9% of 512）；面积经 P0-1 改造 int8 单列 **145,241 → 86,360 门（−40%）**，epilogue 关键路径 **359 → 149 级**，寄存器 ≈4.0 → 5.7 kbit。门禁：`tests/run_tpu_tests.py` **87/87**、`scripts/lint.sh` **37 目标零告警**、V1.5 14 个与 V2 7 个专项脚本全部 PASS。V2 当前 4 tile / 1024 MAC，峰值约 9.6 TOPS（78.6–196 TOPS 目标的约 1/8）。HBM 侧新增 **路径 A** 周期精准 DFI PHY 仿真器（行缓冲/时序/刷新/频率倒挂），三套集成仿真 PASS。

**VDOT-LLM 应用验证（2026-11-30）**：`vdot-llm` 分支（已合入 `main`）用 Qwen2.5-0.5B-Instruct 验证 `vdot.vv` 的端侧推理能力。线性层全部为 INT8 W8A8（权重按输出通道、激活按 token 向量量化，`int8×int8→int32`），算术口径与 `vdot8` 内核一致；NumPy 后端端到端生成 17 token 连贯中文；真实权重/激活下 NEMU 裸机内核 5 个目标逐位一致（`max_abs_diff=0`）；解码步可切到 NEMU 逐 matvec 执行 `vdot.vv`（约 63 s/token，token 与 NumPy 一致）。诚实边界：完整权重 943 MiB 装不进 NEMU 8 MiB 裸机 RAM，采用“NumPy 预填充 + 解码按步路由 NEMU”，不是整模型在 NEMU 内一次性跑完。

## 数值口径速查卡（三模式对照）

所有数字来自同一套向量集（3047 条）与同一流程，口径如下；**不得把单元级数字外推为整程序实测**：

| 口径 | `vdot.vv`（INT8） | `vdot4x2.vv`（INT4） | `vtdot.vv`（三值） | RVV 基线（对照） |
|---|---|---|---|---|
| 操作语义 | 8×int8 × 8×int8 | 每字节 2×int4，共 16 MAC | vs1 8×int8 激活 × vs2 16×2-bit 码 | `vmul.vv` + `vredsum.vs`（多指令） |
| 单 MAC 位宽 | 8×8→16-bit 有符号 | 4×4→12-bit 有符号（存 12-bit） | 9-bit 有符号（码 01→+a / 10→−a / 00,11→0） | 8×8→16-bit 有符号 |
| 累加器 | 单 20-bit 有符号树 | 双 12-bit 树（r0/r1 独立） | 双 12-bit 树（r0/r1 独立） | 通用向量寄存器 |
| 结果落点 | `vd[31:0]`，高 96 bit 恒零 | `vd[31:0]=r0`、`vd[63:32]=r1`，高位零 | 同 INT4 | 元素 0 |
| MAC / 指令 | 8 | 16 | 16 | 8（需多条指令） |
| 单元级延迟 / 吞吐 | 3 cycle / 1.0 inst·cycle⁻¹ | 同左 | 同左 | 6.00 cyc/iter（RVV，16-lane） |
| 香山 emu 实测加速比 | **9.8×（对标量，8-lane 公平）/ 11.8×（对 RVV，16-lane，属上界）** | 单元级 16 MAC/cycle；整程序实测见 B6 收口日志 | 同左 | 4.96 cyc/iter（标量，8-lane） |
| 面积代价（generic） | 4187 单元 / 172 FF | 三模式合计 7427 / 356（+77.4% 单元） | 同左 | — |
| 55nm PDK 映射面积 | — | 三模式 **15,653.52 µm² / 4,936 单元 / 358 FF** | 同左 | — |

口径要点：① 累加器统一按**有符号**解释，INT8 20-bit 保证 `(-128)×8·(-128)×8 = 131072` 不截断；② INT4/三值共用同一组双 12-bit 归约树，三值通路用 9-bit lane 实现"零乘法器"；③ 加速比对标时，RVV 取 16-lane 是**上界**而非等算力对照，与标量 8-lane 公平口径必须分别报；④ PDK 面积是**逻辑综合**结果，不含布局布线/线面积/SRAM，无时序签核。

## 项目状态

| 阶段 | 内容 | 状态 |
|---|---|---|
| 阶段一 | 环境部署、`hello` 输出、vadd 波形分析 | **完成**：香山 `16ae9dd`（昆明湖 V2 基线）的 emu 已构建；真实 UART 输出 `hello xiangshan, I am qxriscv, IP address: 192.168.0.168`；4 份原始日志 + vadd 波形（含 GTKWave 窗口截图）与逐 cycle 分析已入库（[env.md](docs/phase1/env.md)、[vadd_wave.md](docs/phase1/vadd_wave.md)） |
| 阶段二 | 设计文档、RTL、正/负/边界测试 | **完成（三模式）**：3047/3047 PASS，行覆盖率 55/55 = 100%；Chisel 版生成 RTL，同向量等价回归 3047/3047；香山 emu 内 INT8 定向 7/7、非法 5/5 |
| 阶段三 | NEMU 扩展、协同仿真、基线对比与加速分析 | **完成（三模式）**：3032 用例 / 4551 结果字 / 0 fail，三模式 boundary 全 PASS；单元级 3 cycle / 1.0 inst/cycle，MAC/cycle = 8:16:16；**香山 emu 实测加速比 9.8×（对标量，8-lane 公平）/ 11.8×（对 RVV 基线，16-lane，属上界）**（INT8，NITER=2000） |
| 阶段四 | RTL 收口、综合评估、加速模型与提交 | **收口完成**：严格 lint 0 告警；generic 综合**三模式 7427 单元 / 356 FF / 最长路径 25 级**（≈10.1k–15.8k GE；INT8 单模式对照 4187 / 172 / 25），关键路径不变；三模式 Scala 编译 PASS；**55nm PDK 映射面积 15,653.52 µm²（4,936 单元 / 358 FF）**，时序签核待实施 |
| RiscvTpu V1 | tile 级 TPU：8 个 SV 模块、41 条 tile 用例、设备级 difftest | **V1 完成**：`41/41` tile + `495448` 条 fp32 逐位对拍；设备级 difftest `28/28`（`RD_LATENCY=0/2`）；NEMU 设备插件与 T4 性能模型已落地；T3a emu 挂载待执行（见 [RiscvTpu/TODO.md](RiscvTpu/TODO.md)） |
| RiscvTpu V1.5 | 系统外壳：SQ/CQ、AXI4-Lite BAR0、CSR、DMA、片上 L2、中断向量化、PCIe EP/MSI-X、驱动/描述符生成器 | **V1.5 完成（tag `v1.5.0`）**：lint 零告警；冒烟/驱动/tile/L2/ECC/DMA/PCIe/描述符等 **14 个专项脚本全 PASS**；`OP_DMA` 描述符双向搬运、4 队列 + 错误向量中断、Type-0 配置空间与 MSI-X 5 向量均已验证；PCIe 内核驱动与用户态真卡后端可编译 |
| RiscvTpu V2.0 | 集群与数值：4 tile + 简化 NoC + 共享 L2、调度/事件/barrier、多作业队列、HBM2e 数字接口、L2 缓存、`WPB=2`、int4 group/fp8/bf16/2:4 稀疏 | **V2.0 完成**：**7 个专项脚本全 PASS**；四 tile 并发与单 tile 错误隔离、NoC 共享段零失配、`OP_BAR`/跨 cluster barrier、HBM2e 长短读写回、L2 缓存预取/写回均验证；总回归 **87/87**、lint **37 目标零告警** |
| VDOT-LLM 应用验证 | 用 `vdot.vv` 承载 Qwen2.5-0.5B-Instruct 线性层：INT8 W8A8、NEMU 裸机内核、真实权重逐位验证、端到端中文生成 | **完成**：端到端生成 17 token；5 个线性层 NEMU 逐位 `max_abs_diff=0`；解码步可切 NEMU（2 token 与 NumPy 一致，约 63 s/token）；见 [vdot_llm/README.md](vdot_llm/README.md) |
| 工具链与上游生态 | GNU as / spike / LLVM MC + IR intrinsic / Clang RVV builtin | **完成（2026-12-16）**：`patches/` 四份补丁（binutils 31 行、spike 137 行、LLVM 87 行、Clang 27 行）；`llvm-mc` / `llc` / FileCheck / 端到端 / `clang` builtin 五项检查全 PASS（日志 `docs/phase3/13..17`）；见 [docs/toolchain.md](docs/toolchain.md) §6 |

### 已完成并验证（模块级 RTL 仿真 + NEMU 协同仿真 + 香山 emu 系统级）

| 项 | 结果 | 证据 |
|---|---|---|
| 用例通过率 | **3047 / 3047**（INT8 1513 + INT4 759 + 三值 760，含 8 类边界、配置异常、随机） | [测试报告](docs/phase2/test_report.md) |
| 背靠背流式 | 1024 / 1024，三模式均 1.0 inst/cycle | 同上 |
| 延迟 / 吞吐 | 3 cycle / 1.0 inst/cycle；MAC/cycle = 8:16:16 | 同上 |
| 三方模型一致性 | Python / C / C++ 内联，3047 条一致 | `docs/phase2/logs/06_c_model_crosscheck.log` |
| 行覆盖率 | **55 / 55 = 100%** | `docs/phase2/logs/07_coverage.log` |
| INT4 nibble 定位 / 三值边界 | 16/16、3/3 PASS | `docs/phase2/logs/03_unit_test.log` |
| 逐 lane / 重放 / 保留 SEW / 保留 mode | 8/8、3/3、PASS、PASS | `docs/phase2/logs/03_unit_test.log` |
| Chisel 版等价回归 | **3047 / 3047**，3 cycle，三模式 1.0 inst/cycle | `docs/phase2/logs/09_chisel_equiv.log` |
| 基线（RVV 组合）功能等价 | 1513 / 1513 | `docs/phase3/00_baseline_equiv.log` |
| NEMU 内三模式语义 | **3032 / 3032**，4551 结果字，0 fail | [01_nemu_cosim.log](docs/phase3/01_nemu_cosim.log) |
| RTL ↔ NEMU 协同仿真 | **4551 vs 4551，mismatch 0** | [02_cosim.log](docs/phase3/02_cosim.log) + [02_rtl_export.txt](docs/phase3/02_rtl_export.txt) |
| NEMU 边界自检 | 三模式 `vl=0` 不写回（vd 保持哨兵）；4 类非法配置各触发 1 次 `EX_II`，三模式全 PASS | [01_nemu_cosim.log](docs/phase3/01_nemu_cosim.log) |
| 基线在 NEMU 上跑通 | **1513 / 1513**，6→1 数据通路指令 | [03_baseline_nemu.log](docs/phase3/03_baseline_nemu.log) |
| 单元级时序实测 | 3 cycle / 1.0 inst·cycle⁻¹（1024 条背靠背；全量 3047 条总 21588 cycles） | [03_unit_test.log](docs/phase2/logs/03_unit_test.log) |
| 严格 lint | **0 告警 0 错误**（`-Wall`） | [02_verilator_lint.log](docs/phase4/02_verilator_lint.log) |
| 香山 Scala 编译（三模式） | **PASS**：`mill -i xiangshan.compile`，573 任务 0 error | `build/xs-work/XiangShan` |
| 香山 emu 定向用例（系统级 INT8） | **7 / 7**，difftest 0 mismatch（2026-12-14 重建 emu 后复验） | [xs_emu_vdot_directed.log](docs/phase2/logs/xs_emu_vdot_directed.log) |
| 香山 emu 非法配置（系统级） | **5 / 5** 触发 illegal-instruction（程序内自检，见测试报告 §8.1） | [xs_emu_vdot_illegal.log](docs/phase2/logs/xs_emu_vdot_illegal.log) |
| 香山 emu INT4/三值双结果（系统级 B6） | **DUAL fails=00000000**：INT4 D0–D5 + 三值 T0–T5，r0/r1 + 高位零 + 哨兵全检 | [xs_emu_vdot_dual_directed.log](docs/phase2/logs/xs_emu_vdot_dual_directed.log) |
| 程序级 FU difftest（D3/T1b） | `chain=1` 3 配置 × 16 用例三层对拍 PASS。**发现真实缺陷**：多条 `vdot.vv` 在飞时写回丢失/重复（2 条 → `10 10`、3 条 → `78 60 60`），已最小复现并排除加载/延迟/测试程序三类原因 | [06_fu_difftest.log](docs/phase3/06_fu_difftest.log)、[tests/difftest/fu/](tests/difftest/fu/README.md)、[ar/12](ar/12_P0_chain根因定位记录.md) |
| **GNU as/objdump + spike + LLVM/Clang 支持**（2026-12-15/16 新增） | binutils 补丁（`patches/binutils-riscv-vdot.patch`）汇编/反汇编三条指令；spike 补丁 + 测试（`tests/spike/`）3032 条 rc=0；LLVM 补丁（`patches/llvm-riscv-vdot.patch`）：`Xcievdot` feature gate（未启用报 requires）+ MC 指令 + IR intrinsic `int_riscv_vdot_vv` 等 + 选择模式；Clang 补丁（`patches/clang-riscv-vdot.patch`）：`__riscv_vdot_vv_i8m1` / `__riscv_vdot4x2_vv_i8m1` / `__riscv_vtdot_vv_i8m1` 三条 RVV builtin | [docs/toolchain.md](docs/toolchain.md) §6、[patches/](patches/)、[ar/22](ar/22_LLVM特性门控与intrinsic过程记录.md) |
| **工具链回归检查**（2026-12-16 新增） | `llvm-mc` 汇编/反汇编 + feature gate；`llc` 三条 intrinsic 选出三条指令（未启用拒绝）；FileCheck 回归 4 项（MC/CodeGen 正负例）；IR→llc→as→ld→spike 端到端结果 **0x78**；`clang -march=rv64gcv_xcievdot -S` 三条 builtin 直接出指令（未启用报 requires）+ clang→as→spike 端到端 0x78 | `docs/phase3/13..17_*.log`、[scripts/clang_vdot_builtin_check.sh](scripts/clang_vdot_builtin_check.sh)、[scripts/llvm_lit_vdot_check.sh](scripts/llvm_lit_vdot_check.sh)、[tests/llvm/](tests/llvm/) |
| **CI 门禁**（2026-12-14 新增） | GitHub Actions 三 job：单元回归、严格 lint（零告警）、汇编宏编码校验 | [.github/workflows/regress.yml](.github/workflows/regress.yml) |
| **边界与压力测试**（2026-12-14 新增，2026-12-15 扩压） | `--select boundary/random`；NEMU 上边界 3 配置 PASS；随机压力 **1,050,000 条连续 vdot / 0 fail**（3 模式 × 350k，`scripts/random_stress.sh`） | [tests/difftest/fu/](tests/difftest/fu/README.md)、[12_random_stress_1m.log](docs/phase3/12_random_stress_1m.log) |
| **算子库 GEMV/GEMM/QUANT/TERNARY**（2026-12-14 新增，2026-12-15 补 INT4/三值 GEMM） | 纯 C、裸机可用、无 libc/malloc；8 组自检 **50 项 OK** 在 NEMU 与香山 emu 上均 `RESULT: PASS`（dot8 / dot32 / GEMV / GEMM / 量化往返 / 三值 GEMV / INT4 GEMV / 三值 GEMM） | [lib/vdot_lib.h](lib/vdot_lib.h)、[lib/vdot_lib.c](lib/vdot_lib.c)、[lib/README.md](lib/README.md) |
| **C intrinsic 与汇编宏**（2026-12-14 新增） | `#include <riscv_vdot.h>` 即可用 `vdot.vv`，**无需修改 binutils/LLVM**；实测 `vle8.v v1,(a0)` 零额外搬运；`vdot=00000078`、`vtdot=00000008` 在 NEMU 上 PASS | [include/riscv_vdot.h](include/riscv_vdot.h)、[include/vdot_macros.inc](include/vdot_macros.inc)、[examples/vdot_demo.c](examples/vdot_demo.c)、[docs/toolchain.md](docs/toolchain.md) |
| **形式化验证（Yosys sat）**（2026-12-22 新增） | `formal/vdot_formal.v` + `scripts/formal_vdot.sh`：时间归纳证明（induction length 3，**无界**）——写回正确性（三模式）、valid/illegal 对齐、互斥、dirty、高位清零、vl=0 不写回，共 7 条性质；变异测试确认非空真 | `docs/phase4/10_formal_vdot.log`、[docs/formal_vdot.md](docs/formal_vdot.md)、[formal/vdot_formal.v](formal/vdot_formal.v) |
| **Python 层 vdotlang**（2026-12-21 新增） | 仿 openTPU 的 `@ol.jit` kernel 语言：`from vdotlang import language as ol`，`ol.load`/`ol.store`/`ol.vdot`/`ol.vdot4x2`/`ol.vtdot`/`ol.relu`/`ol.sum`；**运行期循环 `ol.range` + 循环携带变量 `ol.local`**、tile 级 `ol.gemv`/`ol.matvec_i4`/`ol.matvec_ternary`、三个后端（**spike / NEMU / numpy 参考**）、指令计数 `res.stats`；`ol.quantize` 降级成 RVV FP（vfdiv/vfcvt/vnclip）、**批量回读**（HTIF syscall write，一行一次）、**动态形状**（`ol.range(Scalar)` 运行期边界）、**LLVM IR 后端**（`backend="llvm"`：IR → llc → as → ld → spike）、**tile 级 SPMD**（`vdotlang.tpu`：`program_id`/`all_gather`/`all_reduce`，映射到 RiscvTpu 的整数契约，与 `ref_tpu.group_sum` 交叉验证）；测试 **28/28 PASS**（spike）/27/27（ref）/27/27（llvm）/7/7（tpu），含黄金模型交叉验证 | [vdotlang/](vdotlang/language.py)、[tests/test_vdotlang.py](tests/test_vdotlang.py)、[examples/vdotlang_demo.py](examples/vdotlang_demo.py)、[docs/vdotlang.md](docs/vdotlang.md) |
| 香山 emu 实测加速比 | INT8 **9.8×/11.8×**；INT4 **9.9×/12.0×**；三值 **9.9×/12.0×**（对标量/RVV，NITER=2000，单条指令在飞） | [perf_analysis.md](docs/phase3/perf_analysis.md) §6、[三模式报告](docs/phase3/11_perf_three_mode.md)、`docs/phase2/logs/xs_emu_perf_*.log` |
| Xilinx 综合资源（2026-12-14 新增） | xc7：2013 cells / 8 DSP48E1 / 228 FDRE / ≈777 LC，`CHECK` 0 问题（频率仅估算，无 Vivado STA） | [08_yosys_synth_xilinx.log](docs/phase4/08_yosys_synth_xilinx.log)、[ar/14](ar/14_P5_FPGA论证报告.md) |
| OpenSTA 时序（2026-12-15 新增） | ICSprout55 网表：最长路径 **1.98 ns**（24 级门，setup 0.04 ns）→ fmax ≈ **495 MHz**（pre-layout、理想时钟、无线负载、TT 单角；**非签核**） | [09_opensta_vdot.log](docs/phase4/09_opensta_vdot.log)、[ar/18](ar/18_剩余项的原因与解决途径.md) |
| generic 综合 | **三模式** 7427 单元 / 356 FF；最长 R2R **25 级**；**≈10.1k–15.8k GE**（INT8 单模式对照 4187 / 172 / 25 级，≈5.3k–8.4k GE） | [06_yosys_synth_3mode.log](docs/phase4/06_yosys_synth_3mode.log)、[05_yosys_synth_int8_recheck.log](docs/phase4/05_yosys_synth_int8_recheck.log)（本机 `.tools/yosys` 可复跑） |
| PDK 映射综合（55nm） | **15,653.52 µm²** / 4,936 单元 / 358 FF / **≈10.87k GE**（icsprout55 9T SVT，TT 1.2V/25°C）；门级回归 **3047/3047 PASS** | [07_yosys_synth_pdk55.log](docs/phase4/07_yosys_synth_pdk55.log)、[synth_pdk55.sh](scripts/synth_pdk55.sh) |
| 波形 | `docs/phase2/waveform/vdot_unit.vcd` | — |

> **表述约束**：可以宣称"`vdot` 三模式已在香山昆明湖 V2 的 `emu`（Verilator）+ difftest 环境集成验证（INT8 定向 7/7、非法 5/5、INT4/三值双结果全 PASS），并取得 INT8 实测加速比 9.8×（lane 公平）/11.8×（16-lane 上界）"，以及"55nm PDK 逻辑综合面积 15,653.52 µm²"。仍不得宣称：PDK 级**时序**签核（ns/GHz）、真实频率下的绝对性能、流片结果；**可以宣称**：VDot 三模式自检已在安路 EG4S20NG88 实物上通过（24/24，串口 `VDOT 24/24 OK` + RGB 白灯，TD 5.6.4 比特流，证据 `docs/phase4/17_board_uart_visual.log`），这是**模块级自检**，不是整机/流片结果；非法配置用例的 difftest 存在参考模型侧已知陷阱滞后，故用程序内自检（见 [测试报告 §8.1](docs/phase2/test_report.md)）。程序级 FU difftest 在 `chain=1` 下 3 配置 × 16 用例全 PASS；**`chain≥2` 的写回缺陷已定位并修复（2026-12-15）：根因是 FU 用「当前输入」的 vs1/vs2 计算而 pdest 来自 `ctrlPipe`（3 拍后），现已用框架 `pipeReg` 把源操作数与模式一起流水，`chain=4` 三模式 16 用例全 PASS（`docs/phase3/08_fu_difftest_chain4_fixed.log`）。** 仍不得把单元级「背靠背 1.0 inst/cycle」外推为系统级吞吐。**

## RiscvTpu V1：从"一条指令"走向"一个 TPU"（已实现）

`vdot` 只解决寄存器级的 8/16 路点积；**RiscvTpu** 是它的自然延伸：在同一个 RISC-V/香山体系内补上 tile 级的矩阵算力。入口见 [RiscvTpu/README.md](RiscvTpu/README.md)，待办与待决策见 [RiscvTpu/TODO.md](RiscvTpu/TODO.md)。

**一句话定位**：openTPU 证明了"用私有宏指令做 TPU"能跑通；RiscvTpu 要证明"用 RISC-V 就能做 TPU"。

| 维度 | 设计 |
|---|---|
| 结构 | **三层计算塔**：标量核（控制/采样）→ RVV + `vdot` 三指令（GEMV/epilogue/量化）→ MXU tile 引擎（GEMM） |
| 控制面 | **不新增 opcode**：RV64 + RVV 程序 + 64 B 描述符 + CSR，硬件只多一个 doorbell |
| 算力 | MXU 8 列 × 64 深 = **512 int8 MAC/cycle**；133.33 MHz → 68.3 GMAC/s；AXI 1024-bit = 17.07 GB/s |
| 数值 | 内层**精确整数**累加到 48 bit（int8/int4/三值上界分别 2^42 / 2^39 / 2^31，余量 ≥32×），每输出只做一次 fp32 epilogue |
| 精度 | int8 / int4 / 三值（BitNet b1.58）三精度同一条流水，由描述符 `prec` 切换 |
| 面积预算 | ≈53.5k LUT / 160 DSP / 60 BRAM36（xc7k480t 的 18% / 5%），待 M2 综合确认 |

**V1 已实现并验证**（2026-11-15）：

| 项 | 结果 |
|---|---|
| RTL | `tpu_pkg/top/mxu/tmem/act/quant/copy/csr` 共 8 个 SV 模块，描述符驱动（GEMM/COPY/QUANT/BAR/NOP/END） |
| 功能回归 | **41/41** tile 用例；fp32 原语 **495448 checks / 0 failures**；Verilator `-Wall` 零告警 |
| 设备级 difftest（T2） | DUT=`tpu_top` vs REF=独立的 C 设备模型；**28/28** 描述符流，逐位比对 CSR 白名单 / TMEM 16K 字 / DRAM 1 MiB / 退休地址序列 |
| 性能模型（T4） | `RD_LATENCY` 可配读延迟 + FETCH/MXU/COPY 等待状态 + 真实 `STALL_MEM`；`RD_LATENCY=2` 下仍 **28/28**，默认 0 时逐周期与基线一致 |
| 整机接入（T3a） | emu 宿主侧 MMIO 适配层自检 **28/28**；Chisel 设备挂载步骤见 [patches/xiangshan-tpu-device.md](patches/xiangshan-tpu-device.md)，待重建 emu |
| NEMU 插件 | `patches/nemu-tpu-device.patch`（`CONFIG_TPU_DEV`，7 处改动）；完整链接构建待启用 |

**两项已定决策**（M0 冻结前口径）：

1. **量化 scale 行兼容 openTPU 格式**——权重行用其 `WF=0`/`WF=1` 布局，ACT RAM 每 `(行,block)` 8 字节 `Sa + 4×da`，分组粒度 `D/4 = 16`。价值：可直接加载 openTPU `quant.py` 的量化产物做位精确对拍。
2. **MXU 输出落 TMEM**——`GEMM` 的 `C_addr` 是 TMEM 字地址，回 DRAM 由后续 `COPY` 完成；epilogue 与 TMEM 同域，省一次 AXI 往返。

| 文档 | 内容 |
|---|---|
| [可行性分析](RiscvTpu/docs/01_可行性分析.md) | 目标/非目标、位宽上界推导、面积与带宽预算、7 条风险、Go/No-Go |
| [架构设计规格](RiscvTpu/docs/02_架构设计规格.md) | 三层塔、9 个模块、存储层次与带宽守恒、MXU 微架构、香山集成三方案、6 条 ADR |
| [功能设计规格](RiscvTpu/docs/03_功能设计规格.md) | CSR 表、64 B 描述符、6 个 op、GEMM 精确伪码、openTPU 兼容 scale 格式、12 类错误码 |
| [项目开发计划](RiscvTpu/docs/04_项目开发计划.md) | M0–M5 阶段、交付物与退出准则、6 道评审门 |
| [测试方案与测试用例](RiscvTpu/docs/05_测试方案与测试用例.md) | L0–L4 五级体系、三方对拍、覆盖率模型、71 条用例、回归门禁 |
| [实现说明与验证报告](RiscvTpu/docs/06_实现说明与验证报告.md) | V1 RTL 结构、模块接口、回归结果、与规格的偏差 |
| [偏差修复计划](RiscvTpu/docs/07_偏差修复计划.md) | D1–D12 偏差项、修复优先级与退出准则 |
| [验证工具链与 difftest 方案](RiscvTpu/docs/08_验证工具链与difftest方案.md) | T0–T4 四层 difftest、T2 设备级方案、T3/T4 路线图与落地记录 |
| [开源 PHY 与 HBM 集成方案](RiscvTpu/docs/09_开源PHY与HBM集成方案.md) | openCologne-PCIE / ramulator2 选型、TLP 桥与 DFI 控制器架构、接口契约与口径边界 |

> **状态**：RiscvTpu V1 已实现并自测通过；**未改动 `vdot` FU 与香山补丁**，两者保持独立。面积/频率/吞吐除标注"实测"者外仍为预算或目标值。T3b（接 RTL 整机）依赖 07 文 D8/D9 的 AXI 壳，尚未启动。

## RiscvTpu V1.5：从 tile 到"可被主机驱动"的系统外壳（已实现）

V1 的 `tpu_top` 只暴露寄存器/存储后门；V1.5 在它外面补齐了主机可用的系统面（设计见 [ar/07_V1.5_详细设计.md](ar/07_V1.5_详细设计.md)）。发布 tag：**`v1.5.0`**（A1–A29）。

| 模块 | 作用 |
|---|---|
| `tpu_v15_csr` | BAR0 寄存器窗口：队列基址/深度、门铃、CSR、DMA、错误/中断状态、`ECC_STATUS`/`L2_CTRL` 遥测 |
| `tpu_cmd_proc` | 轮转取 SQ 条目 → 读 64/128 B 描述符 → 形状/对齐校验 → 派发 → 写 CQ |
| `tpu_tile_adapter` | 把 V1 `tpu_top` 的固定后门映射到描述符地址，接片上 L2 |
| `tpu_l2_smem` / `tpu_l2_window` | 按队列分区的片上 L2（4 MiB、4 bank 行交错、SECDED ECC）+ 字节地址窗口 |
| `tpu_dma_engine` | AXI4 主口 512-bit 突发，主机 ↔ L2，支持 `OP_DMA` 描述符 |
| `tpu_axil_cfg` | BAR0 AXI4-Lite → CSR 桥 |
| `tpu_pcie_ep` / `tpu_pcie_top` | 最小 Type-0 配置空间 + MSI-X 5 向量桩，并整合 BAR0/中断 |

关键能力：

- **描述符驱动 + 队列**：4 个 SQ/CQ、轮转公平调度、64/128 B 描述符；`OP_GEMM/COPY/QUANT/BAR/NOP/END/DMA`。
- **DMA**：CSR 单次 DMA 与 `OP_DMA` 描述符共用引擎，CSR 优先；错误码落 `CS_ERROR`（`E_DMA/E_ADDR_ALIGN/E_TIMEOUT/E_AXI_SLVERR` 等）。
- **中断向量化**：4 队列向量 + 1 错误向量；`IRQ_STATUS(0x208)`/`IRQ_VEC(0x20C)`，`IRQ_CFG[2]` 使能错误向量。
- **PCIe 形态**：VID/DID、CLASS、BAR0 4 KB 尺寸探测、MSI-X 表/PBA、逐向量屏蔽。
- **片上 L2**：4 MiB（每队列 1 MiB）、4 bank 行交错、SECDED 单比特纠错/双比特检出。
- **AXI4 主口**：512-bit 突发（单次最多 256 拍）、读 outstanding×4、写突发 AW→W→B，`dma_engine` 复用 `tpu_mem_if`。
- **主机软件**：`drv/tpu_lib.{h,c}` 提供 open/队列/提交/等待/中断/错误；`drv/tpu_uapi.h` 提供 GEMM/COPY/QUANT/NOP/DMA 生成器与形状推导，`tpu_submit_desc(_q)` 一次完成"写描述符 + 提交"。
- **内核驱动**：`drv/kernel/tpu_pci.c` 提供 PCIe probe/remove、BAR0 映射与 `CSR_ID` 校验、MSI-X（回退 INTx）、32-bit 一致性 DMA 区与 `/dev/tpuN`（ioctl/mmap）；`drv/tpu_backend_pcie.c` 把 BAR0+DMA 区封装成 `tpu_lib` 后端，真卡与仿真共用同一套队列/描述符代码。

验证（`RiscvTpu/scripts/`，全部本机可复跑）：

```bash
bash RiscvTpu/scripts/lint.sh            # 37 个目标 Verilator -Wall 零告警
bash RiscvTpu/scripts/v15_smoke.sh       # 冒烟：SQ→描述符→tile→CQ（正常 + 错误）
bash RiscvTpu/scripts/drv_test.sh        # 驱动端到端：open/队列/提交/中断/错误/回绕
bash RiscvTpu/scripts/kdrv_test.sh       # 内核驱动+用户态真卡后端：编译 tpu_pci.ko，无卡则诚实 SKIP
bash RiscvTpu/scripts/v15_tile_test.sh   # tile：COPY/NOP/GEMM/多队列/IRQ 屏蔽/轮转
bash RiscvTpu/scripts/v15_axil_test.sh   # BAR0 AXI4-Lite→CSR 桥
bash RiscvTpu/scripts/v15_axil_tile_test.sh
bash RiscvTpu/scripts/v15_ecc_test.sh    # SECDED 单比特纠错 / 双比特检出
bash RiscvTpu/scripts/v15_l2_test.sh     # L2 分区、ECC、越界
bash RiscvTpu/scripts/v15_dma_test.sh    # AXI4 多拍突发、越界/非法长度
bash RiscvTpu/scripts/v15_mem_if_test.sh # AXI4 主口：读 outstanding/按序返回/写突发/错误响应
bash RiscvTpu/scripts/v15_l2_tile_test.sh # DMA→L2→GEMM/COPY→DMA 端到端 + OP_DMA
bash RiscvTpu/scripts/v15_pcie_test.sh   # 配置空间/BAR0 尺寸/MSI-X/错误向量
bash RiscvTpu/scripts/v15_desc_test.sh   # 描述符生成器 + runtime 提交
bash RiscvTpu/scripts/v15_system_test.sh # L5 系统级：配置→BAR0→4 队列→DMA/COPY→MSI-X 向量/错误
```

## RiscvTpu V2.0：四 tile 集群、NoC 与数值扩展（已实现）

V1.5 解决了"单 tile 如何被主机驱动"，V2.0 解决"多 tile 如何协同、存储如何跟上、精度如何覆盖端侧 LLM"。设计见 [ar/08_V2_详细设计.md](ar/08_V2_详细设计.md)。

| 方向 | 实现 |
|---|---|
| 集群 | 4 个 tile + 简化星型 NoC（4 槽位 VC、64 B flit、共享段），单 tile `WPB=2` 达 **1024 MAC/cycle** |
| 调度与同步 | 64×64 work item 轮转调度、64-bit 事件、`OP_BAR`、跨 cluster barrier；多作业队列深度 4 |
| 存储 | HBM2e 数字接口（4 通道 / 64 B flit / 256 B 交织 / 读优先）+ L2 缓存（4 分区直接映射、写回、顺序/跨步预取） |
| 数值 | 新增 int4 group（32/64/128）、fp8 E4M3/E5M2、bf16、2:4 稀疏；与软件参考逐位对拍 |
| 错误隔离 | 单 tile 故障只影响自身，邻居状态保持干净；NoC 对非法命令与未对齐访问正确上报 |

**验证与收敛**（本机 Verilator 5.034，可复跑）：

```bash
cd RiscvTpu
python3 tests/run_tpu_tests.py          # 总回归：87/87
bash scripts/lint.sh                    # 37 个目标，零告警
for s in scripts/v15_*.sh; do bash "$s"; done   # V1.5：14/14 PASS
for s in scripts/v2_*.sh;  do bash "$s"; done   # V2.0：7/7  PASS
```

| 指标 | 实测 |
|---|---|
| int8 / fp8 `K=2048` | 利用率 **97.25%**（1,053 cycles） |
| int8 `K=1024` | 利用率 **94.6%**（541 cycles） |
| int4 / 三值 / 稀疏 | 4,189 cycles（48.9% of 512） |
| 面积（int8 单列） | 145,241 → **86,360 门（−40%）** |
| epilogue 关键路径 | 359 → **149 级** |
| V2 峰值 | 4 tile × 1024 MAC ≈ **9.6 TOPS** |

> 口径边界：V2 为仿真级实现，**RiscvTpu 侧无 PDK 面积/时序（vdot 单元面积已另行综合）、无真实 PCIe PHY 与 HBM 控制器**；78.6–196 TOPS 为设计目标，当前约为其 1/8，签核与 PHY 集成为后续工程项。

### 开源 PHY 与 HBM 控制器集成（已实现）

在不夸大边界的前提下，用当前最合适的开源项目补齐可仿真的协议栈与控制器前端（详见 [09 文](RiscvTpu/docs/09_开源PHY与HBM集成方案.md)）：

| 方向 | 选型 | 落点 |
|---|---|---|
| PCIe 协议栈 | **openCologne-PCIE**（Gen1 x1 软 EP，BSD-3-Clause，commit `970daae6`） | `rtl/integ/tpu_pcie_tlp_bridge.sv` 把其 TLP AXI-Stream 接到既有 `cfg_*`/BAR0；`tpu_pcie_open_wrap.sv` 提供无缝可综合顶层 |
| HBM 控制器 | 自研 **DFI 5.0 子集**控制器前端（端口兼容 `tpu_hbm2e`）+ 行为 PHY 模型 | `rtl/integ/tpu_hbm_dfi_{ctrl,model,top}.sv`；性能后端可选 **ramulator2**（MIT，commit `7bead6cb`） |
| HBM 周期精准 PHY（路径 A） | 自研 FAMSE 风格周期仿真器（行缓冲/时序代价/刷新/频率倒挂）+ 性能采样 | `rtl/integ/tpu_hbm_dfi_phy_cycle.sv`、`tpu_hbm_dfi_cycle_top.sv`、`sim/integ/hbm_perf_backend.h`；`tb_hbm_dfi_cycle` PASS |
| FPGA 原型路径 | **litepcie**（Gen3 x16 硬核 + SG-DMA + Linux 驱动，BSD-2，commit `2d7377ad`） | 上板时替换端点前端，复用同一 TLP 桥；不纳入仿真流 |
| 真机 HBM2 表征 | **DRAM-Bender**（MIT，commit `ee802e6c`） | Alveo U50 外部表征平台，校准命令/时序/带宽；不纳入 RTL 集成 |
| DFI 方法学参照 | **YuQuan**（Mulan PSL v2，DDR4/DFI 3.1）+ **UberDDR4**（GPL-3.0，仅独立对照） | 路径 B：真实 DDR4 标定；路径 C：真实 HBM2 表征；均只出方案不写代码 |
| 复现 | 固定 commit 拉取脚本 | `RiscvTpu/third_party/fetch.sh` |

```bash
cd RiscvTpu
scripts/integ_phy_test.sh   # tb_pcie_tlp + tb_hbm_dfi + tb_hbm_dfi_cycle 三套 PASS（0 failures）
```

> 诚实边界：开源界**没有**可流片的 PCIe Gen4 x16 PHY，也**没有** HBM2e PHY。openCologne 是 Gen1 x1 PIO；本项目 HBM 提供的是可仿真控制器前端 + 行为模型，未做时序签核；真实 HBM PHY 仍为厂商/晶圆厂硬 IP。集成层的作用是把接口契约固定下来，使后续替换为真实 IP 时上层零改动。

**配套提交材料**：技术说明 `docs/submission/RiscvTpu_V1.5_V2_特性说明.md`；证据摘要 `docs/submission/RiscvTpu_验证证据摘要.md`；演示视频 `doc/operation_record/stage5_riscvtpu/video/阶段五_RiscvTpu_V1.5_V2_解说字幕版.mp4`（5:44.9，19 场景，中文解说 + 硬字幕）。

## VDOT-LLM：用 vdot 指令跑小千问（已实现）

`vdot-llm` 分支（已合入 `main`）把验证从单元/系统级推进到**应用级**：用 Qwen2.5-0.5B-Instruct 做端到端中文生成，矩阵乘全部落在 `vdot8` 语义上。详细说明见 [vdot_llm/README.md](vdot_llm/README.md) 与 [VDOT_LLM端侧推理.md](docs/submission/VDOT_LLM端侧推理.md)。

```
文本 → tokenizer → Qwen2 控制流（NumPy：RMSNorm/RoPE/GQA/KV cache/SwiGLU）
                      │
             QLinear：INT8 W8A8（权重按行 / 激活按向量）
                      │
        backend = numpy（int32 累加）│ nemu（裸机执行 vdot.vv）
                      │
             反量化 + argmax → 下一个 token（greedy）
```

**口径**：权重按输出通道对称量化到 `[-127,127]`（每行一 scale），激活按 token 向量对称量化（每向量一 scale），`int8×int8→int32` 累加，输出 `y = acc × (s_x × s_w)`；`q/k/v_proj` 带 bias，`lm_head` 复用 `embed_tokens` 权重并分块计算。

| 验证项 | 结果 | 证据 |
|---|---|---|
| 端到端生成（NumPy / INT8） | `1+1=`→`2`、`The capital of France is`→` Paris`、`中国的首都是`→`北京`；17 token 输出“我是一个人工智能助手，可以帮助您解答问题、提供信息、处理任务等。” | `vdot_llm/out/evidence/01_generate_numpy.log`（运行后生成） |
| NEMU 真实权重逐位验证 | 5 个目标（896×896、896×4864、lm_head 4096×896）`max_abs_diff=0`，`RESULT: PASS` | `vdot_llm/out/evidence/02_verify_nemu.log`、[tests/verify_nemu.py](vdot_llm/tests/verify_nemu.py) |
| 解码步在 NEMU 上执行 | 2 token（`我`、`是一个`）与 NumPy 一致，约 63 s/token | `vdot_llm/out/evidence/03_generate_nemu.log` |
| 内核指令 | `vdot.vv v3,v1,v2` → `0xFE2081D7` | [runtime/vdot.S](vdot_llm/runtime/vdot.S) |

**诚实边界**：完整 0.5B 权重约 943 MiB，无法装入 NEMU 8 MiB 裸机 RAM，因此不是“整模型在 NEMU 内一次性跑完”；采用 NumPy 预填充 + 解码按步路由 NEMU。63 s/token 为解释器逐 matvec 的进程启动开销，不代表硬件性能。INT8 量化会降低长文本的流畅度与事实性。

演示视频：`submission_bundle/03_项目演示视频/阶段六_VDOT_LLM端侧推理_解说字幕版.mp4`（4:25.3，10 个场景，真实日志/源码/表格）；生成脚本 [scripts/make_vdot_llm_video.py](scripts/make_vdot_llm_video.py)。

## 安路（Anlogic）低端 FPGA 实物验证（Phase A 已上板通过）

链路：**RTL → Verilator 仿真 → Yosys 综合 → 安路 TD 5.6.4（综合/布局布线/时序/比特流）→
AL-Link JTAG 下载 → 板载 CH340 串口 + RGB LED**。

| 阶段 | 内容 | 状态 |
|---|---|---|
| **A** | VDot 三模式自检（24 条向量，逐条 UART 打印 + LED 进度闪烁） | ✅ **上板通过**：`VDOT 24/24 OK`，RGB 白灯；TD 1864 LUT（9.5%）/ 930 REG / 13 DSP / min period 11.575 ns（≈86 MHz），TNS=0 |
| **B** | 精简 RiscvTpu tile 引擎 / 迷你 RISC-V 核（取指-译码-执行 vdot） | ✓ **上板通过**：可视化版 273 条 trace 直播、12,436 B、FAIL=0；TD 17,611 LUT（89.85%）/ 3,791 FF / 12 DSP / 28.805 ns；已烧 SPI Flash 常驻 |
| **C** | 小模型 MLP 推理（2 层 int8，vdot 驱动，权重/期望在 ROM） | ✓ **上板通过**：`MLP <8×hex>` 与 numpy 逐位一致；TD 1,912 LUT / 12 DSP / 13.791 ns |
| **A+** | 交互式串口控制台（`V m vs1 vs2` → `R vd OK/IL`） | ✓ **上板通过**：`--demo` 24/24 + H/V 手动命令；TD 1,910 LUT / 1,499 REG / 15.771 ns |
| **Flash** | SPI Flash 常驻（Puya P25Q16H，2 MB） | ✓ **已烧录 + 回读校验**；断电重上电自动运行，UART 与 JTAG 版逐字节一致 |

板卡：**PotatoPie V4.3（EG4S20NG88，QFN88）**——10 MHz 晶振（P11）、CH340 串口（P3）、
RGB LED（P67/P68/P8，共阳低电平点亮）、KEY1 低有效复位（P83）、合封 **EM638325 2M×32 SDRAM（8 MB）**。

复跑：`python3 fpga/anlogic/gen_td_project.py --variant vdot` → TD `build_td.tcl` →
`download_td.tcl` → `python fpga/anlogic/capture_uart.py`；仿真见
[fpga/anlogic/README.md](fpga/anlogic/README.md)。

文档：[docs/fpga_anlogic.md](docs/fpga_anlogic.md)（可行性 + 板卡 + TD 实测 + 上板证据）、
证据 `docs/phase4/11..48_*.log`。

## 后端 RTL-to-GDS（2026-12-26）

`VDot` 模块在 ECOS Studio + ECC nightly 上完成 **21/21 步** RTL-to-GDS：

| 指标 | 结果 |
|---|---|
| 工艺 / 目标 | ICS55（55 nm，icsprout55 9T SVT）/ 100 MHz |
| Die / Core | 42,683.4 / 41,046.6 µm² |
| 标准单元面积 | 17,666.88 µm² |
| Setup / Hold WNS | +2.448 ns / +0.100 ns（TNS 0） |
| 实现 Fmax | 132 MHz |
| DRC / LVS / LEC | CLEAN / MATCHED / IDENTICAL |
| Total Power | 0.7405 mW |
| 最终 GDS | `VDot_harden.gds`（15,423,092 B） |
| 签核清单 | 65 pass / 0 blocked / 4 advisory warning / 1 unavailable |

完整报告见 [VDot RTL-to-GDS 后端物理实现](docs/submission/VDot_RTL-to-GDS后端物理实现.md)；GDS、LEF/LIB、各步报告与截图随提交包 `02_相关证明材料/09_后端物理实现证据/` 提供。边界：这是 VDot 模块级后端实现，不是整颗香山 SoC 或 RiscvTpu 全系统；未做流片。

## 当前环境（2026-12-16 更新）

工作区已迁移到 `/home/dbqxxs/xsriscv/cieriscv`，主机为 Debian 13 / 48 核 / 31 GiB。工具可用性决定哪些证据能复跑：

| 组件 | 状态 | 可复跑的内容 |
|---|---|---|
| Python 3.13 / gcc 14.2 / Make 4.4 | 可用 | 参考模型、向量、C 交叉比对 |
| Verilator 5.034（`.tools/verilator`） | 可用 | 3047 条三模式单元回归、严格 lint |
| NEMU（`.tools/nemu`，`a683e0b` + 补丁） | 可用 | 3032 条三模式自测、4551 字 RTL↔NEMU diff、基线计数 |
| yosys | **可用**（0.52-2 deb 解包到 `.tools/yosys`） | 三模式 generic 综合、逻辑深度 |
| RISC-V GCC（`.tools/riscv`） | **可用** | `riscv-none-elf-gcc` 15.2.0；阶段一裸机镜像 |
| 香山源码 + emu（`build/xs-work/XiangShan`） | **可用** | 香山 `16ae9dd`；`build/emu` 于 2026-12-14 以修复后的 20-bit INT8 累加器重建（`EXIT=0`，108,267,176 B）；hello / vadd、INT8 定向 7/7、非法 5/5、INT4/三值双结果 DUAL 0 fail 均已复跑 |
| JDK / mill（`.tools/`） | **可用** | Temurin 21.0.13 / mill 0.12.3；香山 RTL 生成 |
| Chisel 工具链 | **可用** | Chisel 6.6.0 + firtool 1.62.1（本地 coursier 缓存），`rtl/chisel` 已编译并生成 SystemVerilog |
| LLVM/Clang（`.tools/src/llvm-project/build/bin`） | **可用**（自建源码，LLVM 24.0.0git） | `llvm-mc`/`llc`/`clang` 的 vdot 汇编、intrinsic 选择、RVV builtin 与 FileCheck 检查 |
| spike（`.tools/src/riscv-isa-sim/build/spike`，已打补丁） | **可用** | 3032 条向量 rc=0、llc/clang 端到端执行 |
| GNU binutils（`.tools/src/binutils-gdb-gh/build`，已打补丁） | **可用** | `as`/`objdump` 汇编/反汇编三条 vdot 指令 |
| OpenSTA（`.tools/src/OpenSTA`） | **可用** | ICSprout55 网表静态时序（pre-layout、理想时钟，**非签核**） |

完整清点与版本锁定见 [docs/phase1/env.md](docs/phase1/env.md)。

## 仓库结构

```
.
├── README.md
├── doc/                 # 赛题官方材料（提交要求、赛题资料、提交流程指南）
├── ipd/                 # IPD 流程文档集（方案、规格、测试方案、计划、对照表）
├── docs/                # 阶段交付文档与证据
│   ├── PROGRESS.md      # 任务进度跟踪表（Living Document，持续更新）
│   ├── phase1/          # 环境与执行记录、运行日志（logs/）、vadd 波形截图（wave/）与分析文档
│   ├── phase2/          # 设计文档、测试报告、日志、波形
│   ├── phase3/          # 协同仿真报告、基线日志、性能日志、工具链验证日志 09–17（spike / GNU as / LLVM MC / llc / e2e / FileCheck / Clang builtin）
│   └── phase4/          # RTL 收口、lint、generic 综合、加速模型报告与日志
├── rtl/
│   ├── verilog/VDot.v   # 三模式 RTL（INT8 / INT4 双结果 / 三值双结果，已验证）
│   └── chisel/          # VDot.scala（已编译）+ VDotCore.sv（生成的 SV）+ VDotWrap.v（端口适配壳）
├── include/             # riscv_vdot.h（C intrinsic，内联汇编）+ vdot_macros.inc（汇编宏）
├── lib/                 # 算子库：vdot_lib.h/.c（13 个 API）+ test_vdot_lib.c（50 项自检）+ README
├── bench/               # bench_vdot.c（三模式 GEMV 基准）+ build.sh
├── formal/              # vdot_formal.v：形式化平台（组合参考模型 + 3 拍对齐 + 性质 p1..p7）
├── fpga/anlogic/        # 安路低端 FPGA 实物验证：顶层 + ROM + UART + TD 工程/下载/抓串口脚本（Phase A 上板通过）

├── examples/            # vdot_demo.c / start.S / link.ld / build.sh（NEMU 裸机演示）；vdotlang_demo.py（Python 层演示）
├── vdotlang/            # Python 层 kernel 语言（仿 openTPU language.py）：ir / language / compiler / runtime / llvm / tpu / kernels
├── .github/workflows/   # CI 门禁：单元回归 / 严格 lint / 汇编宏编码校验
├── ar/                  # 【仅本地】内部过程记录与设计资料（`.gitignore` 排除，不入库）
├── RiscvTpu/            # 已实现：tile 级 TPU（V1 三精度 MXU + V1.5 系统外壳 + V2.0 四 tile 集群）
│   ├── README.md        # 项目入口：快速验证、已定决策、文档索引
│   ├── TODO.md          # 待办与待决策（每日交接）
│   ├── docs/            # 01 可行性 … 08 验证工具链与 difftest（8 篇）
│   ├── rtl/             # V1 8 个 SV 模块：tpu_top / mxu / tmem / act / quant / copy / csr / pkg
│   │   ├── v15/         # V1.5：csr / cmd_proc / tile_adapter / l2 / dma / axil_cfg / pcie_ep / top
│   │   └── v2/          # V2.0：tile 阵列 / NoC / 调度同步 / HBM 接口 / L2 缓存 / 参数包
│   ├── sim/             # 存储模型、仿真顶层、fp32/tile testbench
│   │   ├── difftest/    #   设备级 difftest：C 参考模型 + DUT 封装 + 主循环
│   │   ├── emu/         #   T3a：emu 宿主侧 MMIO 适配层与自检
│   │   ├── v15/         #   V1.5 仿真外壳与 testbench（smoke/drv/tile/l2/ecc/dma/pcie/desc）
│   │   └── v2/          #   V2.0 testbench（multitile/noc/sched/sync/hbm/l2_cache/tile_param）
│   ├── drv/             # 驱动与 UAPI：tpu_lib + tpu_uapi + 仿真后端；kernel/ PCIe 内核驱动 + 真卡后端
│   ├── tests/           # ref_tpu.py 黄金模型；run_tpu_tests.py 总回归；difftest/gen_desc_stream.py
│   └── scripts/         # lint / regress / difftest / emu_selftest / v15_* / v2_*
├── vdot_llm/            # 应用验证：用 vdot.vv 承载 Qwen2.5-0.5B-Instruct 线性层
│   ├── README.md        # 量化口径、NEMU 内核、端到端结果与诚实边界
│   ├── host/            # Qwen2 前向（NumPy）+ INT8 QLinear + generate.py CLI
│   ├── runtime/         # NEMU 裸机 vdot 内核（start.S / vdot.S / vdot_matvec.c / link.ld）
│   ├── tools/           # nemu_vdot.py：构造 NEMU 镜像并驱动解释器
│   └── tests/           # verify_nemu.py：真实权重/激活逐位验证
├── patches/
│   ├── nemu-vdot.patch  # NEMU 三模式扩展补丁（3 文件，170 行）
│   ├── xiangshan-vdot.patch  # 香山三模式集成补丁（5 文件，+157/−7）
│   ├── xiangshan-vdot-patch.md  # 补丁说明（改动清单、应用/回滚、验证与边界）
│   ├── xiangshan-vdot-integration.md  # 香山集成规程与核对表（已执行）
│   ├── nemu-tpu-device.patch  # RiscvTpu：NEMU 设备模型插件（CONFIG_TPU_DEV，7 处改动）
│   ├── xiangshan-tpu-device.md  # RiscvTpu：T3a emu 设备挂载步骤（待执行）
│   ├── binutils-riscv-vdot.patch  # GNU as/objdump：三条指令汇编/反汇编
│   ├── spike-riscv-vdot.patch     # spike：三条指令执行语义
│   ├── llvm-riscv-vdot.patch      # LLVM：Xcievdot 特性 + MC 指令 + IR intrinsic + 选择模式
│   └── clang-riscv-vdot.patch     # Clang：三条 RVV builtin（riscv_vector.td）
├── tests/
│   ├── ref_vdot.py      # Python golden model（三模式）
│   ├── ref_baseline.py  # 基线指令序列的语义等价模型
│   ├── model/vdot_ref.c # C 参考模型（NEMU-ready）
│   ├── as/mini_asm.py   # 纯 Python 的 RISC-V/RVV 汇编器（含三条自定义指令编码）
│   ├── run_nemu_cosim.py    # NEMU 三模式自测 + 边界自检 + 协同仿真 + RTL 结果导出
│   ├── run_nemu_baseline.py # RVV 组合基线在 NEMU 上跑通并计数
│   ├── gen_vectors.py   # 向量生成（定向 + 随机 + 边界密集，11 列含 mode）
│   ├── tb/tb_vdot.cpp   # Verilator C++ 测试台（三模式）
│   ├── vectors/         # 3047 条测试向量
│   ├── llvm/            # LLVM 侧测试：vdot-mc.s / vdot-intrinsic.ll / vdot-builtin.c / harness.S
│   ├── test_vdotlang.py # Python 层 kernel 语言回归（28 项，spike + numpy 参考 + llvm 三后端）
│   ├── test_vdotlang_tpu.py # tile 级 SPMD（program_id/all_gather/all_reduce，7 项）
│   ├── spike/           # spike 侧测试：spike_vdot_test.S / gen_spike_vectors.py / link_spike.ld
│   ├── phase1/          # 阶段一裸机用例：hello.S / vadd.S / link.ld / build.sh
│   ├── difftest/fu/     # 程序级 FU difftest：run_fu_difftest.py / fu_prog.py / diag_*
│   └── phase2/xs_emu/   # 香山 emu 定向/非法/双结果/性能用例（.S + build.sh + run_emu.sh）
└── scripts/             # 一键构建与回归（run_all / run_unit_tests / random_stress / synth_pdk55 / sta_opensta；
                         #   工具链：gnu_as_vdot_check / spike_* / llvm_mc_* / llvm_llc_* / llvm_lit_* / llvm_e2e_* / clang_vdot_builtin_check）
```

> 工作区内另有 `openTPU-main/`（开源 AI 加速器参考代码），仅在本地用于对照阅读，已被 `.gitignore` 排除，不随仓库分发、也不属于本项目交付物。
>
> 同理，`ar/`（内部过程记录）、`submission_bundle/`（提交打包材料）、`out/`（mill 缓存）均为本地目录，已被 `.gitignore` 排除；README 中形如 [ar/22](ar/22_LLVM特性门控与intrinsic过程记录.md) 的链接**只在本地工作区可打开**，GitHub 上不存在该路径。

## 方案与交付文档

| 文档 | 内容 |
|---|---|
| [项目章程与总体方案](ipd/00_项目章程与总体方案.md) | 赛题解读、目标与范围、IPD 阶段与门径、角色分工、风险登记册 |
| [vdot 指令与微架构设计规格书](ipd/01_vdot指令与微架构设计规格书.md) | 精确语义、位宽推导、数据通路、流水时序、香山集成点、ADR |
| [测试与验证方案](ipd/02_测试与验证方案.md) | 分层验证策略、用例矩阵、协同仿真、性能测量方法学 |
| [开发计划、WBS 与里程碑](ipd/03_开发计划_WBS与里程碑.md) | 4 周排期、WBS、门禁、降级预案 |
| [评审对照与提交检查表](ipd/04_评审对照与提交检查表.md) | 官方要求 → 交付物映射、提交清单、录屏与 PPT 脚本 |
| [阶段二设计文档](docs/phase2/design.md) | 提交版：三条指令语义、BitNet b1.58 融合设计与共享数据通路、RTL 结构、验证与追溯 |
| [阶段一环境与执行记录](docs/phase1/env.md) | 当前环境基线、版本锁定、构建耗时、1.1/1.2/1.3 执行结果；旧环境历史（仅追溯） |
| [阶段一 vadd 波形分析](docs/phase1/vadd_wave.md) | 按波形逐 cycle 讲解取指→译码→发射→向量执行→写回，含逐字节核对与复现命令（截图 `docs/phase1/wave/vadd_pipeline_wave.png`） |
| [阶段一原始日志](docs/phase1/logs/01_env_setup.log) | `01` 环境与 emu 构建、`02` hello 运行、`03` vadd 波形采集、`04` 波形解析 |
| [阶段二测试报告](docs/phase2/test_report.md) | 3047 条三模式用例结果、时序实测、断言、缺陷记录、未验证项 |
| [香山集成说明](patches/xiangshan-vdot-integration.md) | 集成规程与核对表（**已执行**：昆明湖 V2 emu 内 INT8 定向 7/7、非法 5/5；三模式 Scala 编译 PASS） |
| [NEMU 扩展补丁](patches/nemu-vdot.patch) | 阶段三提交版：三条指令译码 + 执行语义（3 文件，170 行） |
| [香山集成补丁](patches/xiangshan-vdot.patch) | 香山侧 I1–I7 改动（`FuType`/译码/`VdotCfg`/`VDotUnit`/VFEX0，5 文件 +157/−7），基于 `16ae9dd` 可直接 `git apply` |
| [香山补丁说明](patches/xiangshan-vdot-patch.md) | 逐文件改动、应用/校验/回滚方式（`scripts/apply_xiangshan_patch.sh`）、应用后验证与边界 |
| [阶段三协同仿真报告](docs/phase3/cosim_report.md) | NEMU 扩展改动、三模式协同仿真、基线对比、单元级实测与缺陷记录 |
| [阶段三最终总结报告](docs/phase3/final_report.md) | 阶段三目标、交付物、功能/性能结果、G5 重复测量、门径与风险的一页式总结 |
| [阶段四收口与综合报告](docs/phase4/release_report.md) | RTL 死逻辑清理、严格 lint、generic 综合与 GE 估算、加速模型与剩余阻塞 |
| [阶段三性能分析](docs/phase3/perf_analysis.md) | 基线定义与等价性、延迟/吞吐估算、平台实测协议（**估算部分非实测**） |
| [操作步骤截图与录屏](doc/operation_record/README.md) | 阶段一~四逐步命令/结果截图、MP4 录屏与 transcript；**阶段五 RiscvTpu V1.5/V2.0 解说字幕视频**（19 场景）；**阶段六 VDOT-LLM 端侧推理解说字幕视频**（10 场景，真实日志/源码/表格）；均含中文解说字幕版 |
| [VDOT-LLM 技术报告](docs/submission/VDOT_LLM端侧推理.md) | 系统结构、INT8 量化口径、NEMU 裸机内核、端到端生成、逐位验证、性能开销与诚实边界、复现步骤 |
| [工具链使用指南](docs/toolchain.md) | 三条指令速查、C intrinsic 与汇编宏（零依赖路径）、编码器、LLVM/Clang/spike/binutils 补丁与验证状态（§6） |
| [安路 FPGA 实物验证](docs/fpga_anlogic.md) | **al_fpga 分支（已合入 main）**：可行性分析 + PotatoPie V4.3 板卡 + TD 5.6.4 实测 + **A/A+/B/C 上板通过 + SPI Flash 常驻**；工程见 [fpga/anlogic/README.md](fpga/anlogic/README.md) |
| [形式化验证](docs/formal_vdot.md) | Yosys sat 时间归纳证明：7 条性质（写回正确性/对齐/互斥/清零/vl=0）、诱导长度 3 无界、变异测试、未覆盖边界 |
| [Python 层 vdotlang](docs/vdotlang.md) | `@ol.jit` kernel 语言：API 参考、指令映射、与 openTPU 的对照、执行流程、内置 kernel、限制与 TODO |
| [答辩问答准备](docs/submission/答辩问答准备.md) | 19 组评委问答与统一口径（全部可回溯到仓库内证据，含「不得宣称」边界） |
| [任务进度跟踪表](docs/PROGRESS.md) | 里程碑、官方交付对照、详细任务、阻塞项与变更记录（持续更新） |
| [整体设计与交付总览](docs/submission/整体设计与交付总览.md) | 前端+后端+系统+应用的全景与指标汇总 |
| [后端 RTL-to-GDS 报告](docs/submission/VDot_RTL-to-GDS后端物理实现.md) | ECOS Studio 21 步、面积/时序/功耗/DRC/LVS/LEC/EMIR/GDS 与边界 |
| [全量测试与验证报告](docs/submission/全量测试与验证报告.md) | 34 套件汇总：单元/协同/系统/工具链/FPGA/后端 |

## 关键设计结论（摘要）

1. `vdot.vv` 对两个源寄存器的低 64 bit 内 8 个 int8 做有符号点积，结果写入 `vd[31:0]`，`vd[127:32]` 清零。
2. 8 项和的范围为 `[-130048, +131072]`，**必须 ≥19 bit 有符号累加**；内部取 20 bit，输出 32 bit。
3. `vdot4x2.vv` 把每字节拆成 2 个 nibble，一条指令做 16 个 INT4 MAC，分成两个 8 项组，写入 `vd[31:0]`/`vd[63:32]`，高位 `vd[127:64]=0`。
4. `vtdot.vv` 把 BitNet b1.58 三值权重编码为 2-bit（`00/11→0`、`01→+a`、`10→-a`），一条指令做 16 个"选择/取反"MAC，**不使用乘法器**；三值 lane 需 9 bit（`a=-128` 取反得 `+128`），组和用 12-bit。
5. 微架构为新增单 uop、无状态、全流水的 `VDot` 功能单元，INT4/三值共用 EX2 的两棵 12-bit 归约树，INT8 保留独立 20-bit 树；接入香山既有向量发射/写回框架，不新增流水线、不改调度器。
6. BitNet 融合已评审：`vtdot.vv` 只做"量化后 INT8 激活 × 2-bit 三值码"的整数乘累加；absmean/absmax 量化在指令前完成、`β·γ` 缩放在指令后折叠，矩阵乘内部零浮点乘；2-bit 定长编码相对 1.58-bit 下界多 6.7 bit/16 权重，但换来零解码逻辑。详见 `design.md` §3.7–§3.9。

## 复现

```bash
# 一键回归：Python 模型自检 -> 生成向量 -> C 模型交叉比对 -> 构建 -> RTL 仿真 -> 行覆盖率
bash scripts/run_unit_tests.sh

# Chisel 生成 RTL 与 Verilog 版的同向量等价回归
bash scripts/run_chisel_equiv.sh
```

全链路（含 lint、NEMU 协同仿真与基线）：

```bash
bash scripts/run_all.sh    # 任一步失败即返回非 0；末行打印 ALL : PASS / FAIL
```

依赖：`python3`、`gcc`、Verilator（脚本依次探测 `verilator-inst/`、`.tools/verilator/`、系统 PATH），NEMU 已构建于 `.tools/nemu/build/`。

**程序级 FU difftest（2026-12-14 新增）** 与系统级 emu 复跑：

```bash
# 程序级 FU difftest：默认 3 配置 × 16 用例，ref/NEMU/emu 三层对拍
python3 tests/difftest/fu/run_fu_difftest.py

# 系统级 emu（INT8 定向 / 非法 / INT4+三值双结果 / 四内核 perf）
bash tests/phase2/xs_emu/build.sh
bash tests/phase2/xs_emu/run_emu.sh

# 香山 RTL + emu 从源码重建（约 2 h；需完整工具链 PATH）
cd build/xs-work/XiangShan
export JAVA_HOME=/home/dbqxxs/xsriscv/cieriscv/.tools/jdk
export NOOP_HOME=$PWD
export PATH="$JAVA_HOME/bin:/home/dbqxxs/xsriscv/cieriscv/.tools/bin:/home/dbqxxs/xsriscv/cieriscv/.tools/verilator/bin:$PATH"
make -j12 emu JVM_XMX=12G
```

> 本次修复的根因、重建过程、UART 参数化与两个集成边界，摘要见 [docs/PROGRESS.md](docs/PROGRESS.md) 变更记录 2026-12-14 条。

> 工作区迁移后，`build/obj_dir` 里残留的 Makefile 会写死旧目录的绝对路径，导致构建报"没有规则可制作目标"。[scripts/build_sim.sh](scripts/build_sim.sh) 会自动识别并清理这类陈旧产物，无需手工删除 `build/`。

预期输出：

```
cases_total      : 3047
cases_pass       : 3047
cases_fail       : 0
latency_write    : 3 cycle
latency_illegal  : 3 cycle
reset_idle       : PASS
lane_checks      : 8/8 PASS
replay_checks    : 3/3 PASS
reserved_sew     : PASS
reserved_mode    : PASS
int4_nibble      : 16/16 PASS
ternary_boundary : 3/3 PASS
throughput       : 1 inst/cycle
throughput_int4x2: 1 inst/cycle
throughput_vtdot : 1 inst/cycle
mac_per_cycle    : int8=8 int4x2=16 vtdot=16
total_cycles     : 21588
RESULT           : PASS
```

行覆盖率摘要为 `Total coverage (55/55) 100.00%`。

### 阶段三：NEMU 协同仿真

```bash
# 1) 应用扩展补丁并构建 NEMU（首次或补丁变更后）
git -C .tools/nemu apply ../../patches/nemu-vdot.patch   # 已在源码树中时跳过
make -C .tools/nemu -j"$(nproc)" NEMU_HOME="$(cd .tools/nemu && pwd)" LIBRARY_PATH=/tmp/sdllib

# 2) NEMU 三模式自测 + 导出 3032 条结果字（喂给 tb_vdot）
python3 tests/run_nemu_cosim.py --rtl-export docs/phase3/02_rtl_export.txt

# 3) RTL 侧跑同一顺序的用例并导出结果
bash scripts/build_sim.sh
./build/obj_dir/tb_vdot build/nemu/cosim_vectors.txt - docs/phase3/02_rtl_export.txt

# 4) RVV 组合基线在 NEMU 上跑通并计数
python3 tests/run_nemu_baseline.py
```

预期输出：`cases_fail 0`、`cases_expected 3032 (int8=1513 int4x2=759 vtdot=760)`、`word_expected/word_observed 4551`、`rtl_vs_nemu mismatch=0`、`alu_op_ratio : 6.0x`，三模式 `boundary_checks` 全 PASS，均以 `RESULT : PASS` 结尾。

> `tests/as/mini_asm.py` 是本项目自带的最小 RISC-V/RVV 汇编器，用于生成平面镜像（不依赖交叉汇编器）。

### 阶段四：RTL 质量门禁与综合评估

```bash
# 严格 lint（0 告警 0 错误为通过）
.tools/verilator/bin/verilator --lint-only -Wall -Wno-DECLFILENAME rtl/verilog/VDot.v --top-module VDot

# generic 综合评估（无 PDK 库，输出为工艺无关规模与逻辑深度）
export PATH="$PWD/.tools/yosys/usr/bin:$PATH" YOSYS_DATDIR="$PWD/.tools/yosys/usr/share/yosys"
yosys -p "read_verilog -sv rtl/verilog/VDot.v; synth -top VDot -noabc; techmap; opt; splitnets -ports; opt; ltp -noff; stat"
```

预期：lint 无输出告警；三模式综合 `Number of cells: 7427`、`$_SDFF_PP0_ 356`、`Longest topological path ... (length=25)`。INT8 单模式对照为 4187 单元 / 172 FF / 25 级。

### 工具链：GNU as / spike / LLVM / Clang（2026-12-15/16 新增）

> 需要本地已构建的 `.tools/src`（LLVM/Clang、binutils、spike），不随仓库分发；脚本在工具缺失时会跳过而非报错。

```bash
# GNU as/objdump 汇编与反汇编三条指令
bash scripts/gnu_as_vdot_check.sh

# spike：定向 3 条 + 全量 3032 条向量
bash scripts/spike_vdot_check.sh
bash scripts/spike_vectors_check.sh

# LLVM MC：Xcievdot feature gate + 汇编/反汇编
bash scripts/llvm_mc_vdot_check.sh

# LLVM IR intrinsic -> 汇编（llc）；未启用 Xcievdot 时拒绝
bash scripts/llvm_llc_intrinsic_check.sh

# FileCheck 风格回归（MC 正负例 + CodeGen 正负例）
bash scripts/llvm_lit_vdot_check.sh

# 端到端：IR -> llc -> GNU as -> ld -> spike（结果 0x78）
bash scripts/llvm_e2e_check.sh

# Clang RVV builtin：正例 / 门控负例 / clang->as->spike 端到端
bash scripts/clang_vdot_builtin_check.sh
```

预期：各脚本末行 `PASS`；日志见 `docs/phase3/09..17_*.log`。C 侧零依赖用法（不需要任何补丁）见 [docs/toolchain.md](docs/toolchain.md)。

### Python 层 vdotlang（2026-12-21 新增）

```bash
# Python 层 kernel 语言回归（spike 后端 + numpy 参考后端，各 12 项）
bash scripts/vdotlang_check.sh

# 演示：vdot / gemv_i8 / gemv_i4 / gemv_ternary / mlp / host 侧量化
python3 examples/vdotlang_demo.py
```

预期：末行 `VDOTLANG: PASS`、`vdotlang: 28/28 PASS`（ref 27/27、llvm 27/27）；`vdotlang.tpu: 7/7 PASS`；日志 `docs/phase3/18_vdotlang.log`。
用法见 [docs/vdotlang.md](docs/vdotlang.md)：

```python
from vdotlang import language as ol, Buffer

@ol.jit
def gemv_i8(x, w, out):
    K, N = int(x.shape[0]), int(out.shape[0])
    for j in ol.static_range(N):
        acc = 0
        for k in ol.static_range(K // 8):
            acc = acc + ol.vdot(ol.load(x, k * 8), ol.load(w, j * K + k * 8))
        ol.store(out, acc, j)
```

### RiscvTpu V1.5 / V2.0

```bash
cd RiscvTpu
python3 tests/run_tpu_tests.py                  # 总回归：87/87
bash scripts/lint.sh                            # 37 个目标，零告警
for s in scripts/v15_*.sh; do bash "$s"; done   # V1.5：14/14 PASS
for s in scripts/v2_*.sh;  do bash "$s"; done   # V2.0：7/7  PASS
```

预期：总回归末行 `87/87`；lint 各目标 `-> clean` 且 `exit=0`；V1.5 逐脚本 `[xxx] PASS`；V2 逐脚本 `[xxx] PASS (0 failures)`。完整日志与证据见 `docs/submission/RiscvTpu_验证证据摘要.md`。首次全量编译四个 tile 顶层耗时较长（单线程 Verilator）。

### VDOT-LLM（Qwen2.5-0.5B-Instruct）

```bash
# 0) 依赖：numpy、tokenizers、safetensors；NEMU 与 RISC-V 工具链用仓库内 .tools
# 1) 下载权重（约 943 MiB，不入库；Apache-2.0）
curl -L -o vdot_llm/models/qwen2.5-0.5b-instruct/model.safetensors \
  https://modelscope.cn/models/Qwen/Qwen2.5-0.5B-Instruct/resolve/master/model.safetensors

# 2) 构建 NEMU 裸机 vdot 内核
bash vdot_llm/runtime/build.sh

# 3) NumPy 后端（INT8 / vdot 算术）端到端生成
build/pdfenv/bin/python vdot_llm/host/generate.py --prompt "你好，请用一句话介绍你自己。" --max-new-tokens 24

# 4) NEMU 真实权重逐位验证（5 目标 max_abs_diff=0）
build/pdfenv/bin/python vdot_llm/tests/verify_nemu.py

# 5) 解码步切到 NEMU 执行（较慢，建议 1~2 步）
build/pdfenv/bin/python vdot_llm/host/generate.py --backend nemu --max-new-tokens 2
```

预期：第 3 步输出“我是一个人工智能助手，可以帮助您解答问题、提供信息、处理任务等。”；第 4 步 5 个 `[PASS]` 与 `RESULT: PASS`；第 5 步输出 `我`、`是一个`，与 NumPy 后端一致。详见 [vdot_llm/README.md](vdot_llm/README.md)。

## 版本锁定

**tag**：`v2.1.0`（2026-12-22，Python 层 vdotlang：四后端 + 运行期循环 + 动态形状 + quantize 降级 + 批量回读 + tile 级 SPMD）；`v2.0.0`（2026-12-16，vdot 三模式 + 香山集成 + 工具链生态 + RiscvTpu V1/V1.5/V2.0 + VDOT-LLM）；历史 `v1.5.0`（RiscvTpu V1.5）。

| 组件 | 版本 / commit |
|---|---|
| 工作区 | `/home/dbqxxs/xsriscv/cieriscv`（2026-11-01 迁移到当前主机） |
| xs-env | 未装官方镜像；`.tools/` 手工等价部署（Temurin JDK 21.0.13、mill 0.12.3、xPack GCC 15.2.0、Verilator 5.034） |
| XiangShan | `16ae9ddcda54fc9a2fddffad73174cf793ac7814`（2025-04-03，昆明湖 V2 基线快照：V2/V3 共同祖先提交，`DefaultConfig` 构建，未启用 V3 配置）+ `patches/xiangshan-vdot.patch`（2026-12-14 重生成，5 文件 +168/−7，含 INT8 20-bit 累加修复）；子模块见 [env.md](docs/phase1/env.md) §5.1 |
| RISC-V GCC | xPack `riscv-none-elf-gcc` 15.2.0 / objcopy 2.45（`.tools/riscv`） |
| difftest 参考模型 | `ready-to-run/riscv64-nemu-interpreter-so`（626,696 B） |
| NEMU | `a683e0b`（XiangShan 版源码）+ `patches/nemu-vdot.patch` |
| LLVM / Clang | `f43f2c9b7`（2026-12-15，LLVM 24.0.0git，`.tools/src/llvm-project`）+ `patches/llvm-riscv-vdot.patch`（3 文件 +76 行）+ `patches/clang-riscv-vdot.patch`（1 文件 +19 行）；本机 `-DLLVM_ENABLE_PROJECTS=clang -DCLANG_ENABLE_CIR=OFF` 构建 |
| spike | `6a5a107`（`.tools/src/riscv-isa-sim`）+ `patches/spike-riscv-vdot.patch`（137 行） |
| GNU binutils | `fb039dc4`（`.tools/src/binutils-gdb-gh`，2.47.50）+ `patches/binutils-riscv-vdot.patch`（31 行） |
| dtc | `81891f1`（`.tools/src/dtc`，spike 设备树） |
| OpenSTA | `99c460b`（`.tools/src/OpenSTA`，pre-layout 时序，非签核） |
| Yosys | 0.52-2（Debian trixie deb 解包到 `.tools/yosys`，不装系统；`yosys` + `yosys-abc`） |
| Verilator | 5.034（`.tools/verilator` 源码树，`--assert --trace`） |
| g++ | Debian 14.2.0 |
| Python | 3.13.5 |
| Docker | 29.4.0（当前环境可用，可用于 `xs-env` 镜像方案与文件属主修复） |

## 许可与引用

本项目基于开源香山（XiangShan）与 NEMU 进行扩展，相关代码遵循上游许可；新增代码仅用于参赛作品。
