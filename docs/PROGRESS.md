# 项目进度跟踪表（Living Document）

> **维护规则**
> 1. 每次推进后**当天更新**本表，不允许"做完再补"。
> 2. 状态词表固定为：`未开始` / `进行中` / `阻塞` / `完成` / `已取消`，不得使用其它措辞。
> 3. 每个"完成"项必须挂**可验证证据**（日志、波形、报告、commit），无证据不得标完成。
> 4. 阻塞项必须写清"缺什么、谁能解锁、解锁后的下一步"。
> 5. 表尾"变更记录"按日期倒序追加，一行一条。

| 项 | 内容 |
|---|---|
| 项目 | cie2026-qxriscv-xiangshan-vdot |
| 目标平台 | 香山昆明湖 V2（VLEN=128） |
| 团队 | qxriscv（2–3 人） |
| 工作区 | `/home/dbqxxs/xsriscv/cieriscv`（2026-11-01 迁移至当前主机） |
| 计划基线 | [ipd/03 开发计划](file:///home/dbqxxs/xsriscv/cieriscv/ipd/03_开发计划_WBS与里程碑.md)（D1–D20 / M1–M5） |
| 最后更新 | 2026-12-14 |

---

## 1. 里程碑总览

| 里程碑 | 内容 | IPD 门径 | 计划 | 状态 | 完成度 |
|---|---|---|---|---|---|
| M1 | 环境就绪 + 向量加法波形 | TR3 | D6 | **完成** | 100%（香山 `16ae9dd` 的 emu 已构建；hello 真实 UART 输出、4 份原始日志、vadd 波形与逐 cycle 分析均已入库） |
| M2 | vdot 指令族 RTL + 单元验证 | TR3 | D10 | **完成** | 100%（三模式 3047/3047 PASS；行覆盖率 55/55 = 100%；Chisel 版编译并生成 RTL，同向量等价回归 3047/3047） |
| M3 | 香山内集成 + 汇编级正/负/边界测试 | TR4 | D12 | **完成** | 100%（`vdot` 接入 VFEX0；定向 7/7 difftest 0 mismatch，非法 5/5；见 `docs/phase2/logs/xs_emu_*.log`） |
| M4 | NEMU 扩展 + 协同仿真 | TR4 | D15 | **完成** | 100%（三模式 3032 用例 / 4551 结果字 / 0 mismatch；三模式 boundary 全 PASS） |
| M5 | 基线与加速比 + 提交 | TR6/ADCP | D20 | **完成**（技术侧） | 100%（基线与协同仿真全绿；**香山 emu 实测加速比 9.8×/11.8×**；三模式 generic 综合 7427/356/25；**55nm PDK 映射 15,653.52 µm²**；INT4/三值系统级 emu 双结果用例 B6 已闭环。**PR 提交按用户要求暂不执行**） |

## 2. 官方交付要求对照

| 要求 | 交付物 | 状态 | 证据 |
|---|---|---|---|
| 1.1 hello + IP | 运行输出截图/日志 | **完成** | [02_hello_run.log](file:///home/dbqxxs/xsriscv/cieriscv/docs/phase1/logs/02_hello_run.log)：`hello xiangshan, I am qxriscv, IP address: 192.168.0.168`，`HIT GOOD TRAP at pc = 0x80000020`（instrCnt 295 / cycleCnt 10,819，EXIT=0） |
| 1.2 操作日志 | 环境部署日志 | **完成** | [01_env_setup.log](file:///home/dbqxxs/xsriscv/cieriscv/docs/phase1/logs/01_env_setup.log)：主机基线→工具链→源码锁定→镜像编译→emu 构建（三阶段耗时）；运行/解析日志 [02](file:///home/dbqxxs/xsriscv/cieriscv/docs/phase1/logs/02_hello_run.log)、[03](file:///home/dbqxxs/xsriscv/cieriscv/docs/phase1/logs/03_vadd_run.log)、[04](file:///home/dbqxxs/xsriscv/cieriscv/docs/phase1/logs/04_wave_parse.log) |
| 1.3 vadd 执行过程文档 | 波形 + 分析 | **完成** | [vadd_wave.md](file:///home/dbqxxs/xsriscv/cieriscv/docs/phase1/vadd_wave.md)、[vadd_pipeline_wave.png](file:///home/dbqxxs/xsriscv/cieriscv/docs/phase1/wave/vadd_pipeline_wave.png)、[03_vadd_run.log](file:///home/dbqxxs/xsriscv/cieriscv/docs/phase1/logs/03_vadd_run.log)、[04_wave_parse.log](file:///home/dbqxxs/xsriscv/cieriscv/docs/phase1/logs/04_wave_parse.log) |
| 2.1 设计文档 | 设计文档 | **完成** | [docs/phase2/design.md](file:///home/dbqxxs/xsriscv/cieriscv/docs/phase2/design.md) v1.3（三条指令 + BitNet 融合 + 共享数据通路） |
| 2.2 RTL 实现 | Verilog/Chisel | **完成**（模块级三模式验证） | [VDot.v](file:///home/dbqxxs/xsriscv/cieriscv/rtl/verilog/VDot.v)、[VDot.scala](file:///home/dbqxxs/xsriscv/cieriscv/rtl/chisel/VDot.scala) |
| 2.3.1 正数测试 | 用例 + 结果 | **完成**（单元级） | [测试报告 §4.1](file:///home/dbqxxs/xsriscv/cieriscv/docs/phase2/test_report.md) |
| 2.3.2 负数测试 | 用例 + 结果 | **完成**（单元级） | 同上 |
| 2.3.3 边界测试 | 用例 + 结果 | **完成**（单元级） | 同上 §4.2 |
| 3.1.1 NEMU 扩展 | 源码改动 | **完成** | [nemu-vdot.patch](file:///home/dbqxxs/xsriscv/cieriscv/patches/nemu-vdot.patch) |
| 3.1.2 协同仿真 | NEMU vs RTL 比对 | **完成** | [01_nemu_cosim.log](file:///home/dbqxxs/xsriscv/cieriscv/docs/phase3/01_nemu_cosim.log)：3032 用例 / 4551 结果字，0 mismatch；三模式 boundary 全 PASS |
| 3.2 基线实现 | 组合指令程序 | **完成**（NEMU 上跑通） | [run_nemu_baseline.py](file:///home/dbqxxs/xsriscv/cieriscv/tests/run_nemu_baseline.py)：1513/1513 |
| 3.3 加速分析 | 分析报告 | **完成（香山 emu 实测）**：per-iter vdot 0.51 cyc vs 标量 4.96 cyc / RVV 6.00 cyc → **9.8×（对标量，8-lane 公平）/ 11.8×（对 RVV，16-lane，属上界）**（NITER=2000） | [perf_analysis.md](file:///home/dbqxxs/xsriscv/cieriscv/docs/phase3/perf_analysis.md) §6、`docs/phase2/logs/xs_emu_perf_*.log` |

## 3. 详细任务表（当前迭代）

| ID | 任务 | 交付物 | 状态 | 依赖 | 证据 |
|---|---|---|---|---|---|
| T2.1 | vdot 语义与位宽裁决 | 规格书 §2 | 完成 | — | `ipd/01` |
| T2.2 | 模块级 RTL（三模式） | `rtl/verilog/VDot.v` | 完成 | T2.1 | 3047/3047 PASS |
| T2.3 | 参考模型（Python/C，三模式） | `tests/ref_vdot.py`、`model/vdot_ref.c` | 完成 | T2.1 | `logs/06_*` |
| T2.4 | 单元测试台与向量 | `tb_vdot.cpp`、3047 条向量 | 完成 | T2.2/T2.3 | `logs/03_*`、VCD；含逐 lane 8/8、nibble 16/16、三值边界 3/3、`vstart` 重放 3/3、保留 SEW/mode、复位空闲 |
| T2.5 | 阶段二报告与设计文档 | `docs/phase2/*` | 完成 | T2.4 | `design.md` v1.3、`test_report.md` v1.3 |
| T2.6 | 行覆盖率与 Chisel 版等价回归 | 覆盖率日志 + `rtl/chisel/VDotCore.sv` | 完成 | T2.4 | `logs/07_coverage.log`（55/55 = 100%）；`logs/09_chisel_equiv.log`（3047/3047，3 cycle，三模式 1.0 inst/cycle）；脚本 `scripts/run_chisel_equiv.sh` |
| T2.7 | INT4 打包双结果 + BitNet 三值融合 | `vdot4x2.vv` / `vtdot.vv` 语义、RTL、模型、向量、文档 | 完成 | T2.2 | 763 + 764 条用例；12-bit 双树、9-bit 三值 lane；`design.md` §2–§3；`rtl/chisel/VDotCore.sv` 475 行 |
| T3.1 | NEMU 中新增三模式译码与执行 | NEMU 源码改动 | 完成 | NEMU 源码 | `patches/nemu-vdot.patch`（3 文件，170 行，与工作树 `git diff` 一致） |
| T3.2 | 最小 RISC-V 测试程序（手写机器码） | `tests/as/*.py` + 二进制 | 完成 | — | `tests/as/mini_asm.py`（含 `vdot/vdot4x2/vtdot` 编码，vs1/vs2 顺序已修正，D-09） |
| T3.3 | NEMU 三模式自测 | 运行日志 | 完成 | T3.1/T3.2 | `docs/phase3/01_nemu_cosim.log`：3032 用例 / 4551 字 / 0 fail；三模式边界自检 PASS |
| T3.4 | RTL ↔ NEMU 协同仿真（同向量集比对） | 比对日志 + 报告 | 完成 | T3.3 | 4551 vs 4551，0 mismatch（`build/nemu/cosim_vectors.txt`） |
| T3.5 | 基线汇编实现（RVV 组合） | 汇编程序 | 完成 | T3.2 | `tests/run_nemu_baseline.py`：1513/1513，6→1 数据通路指令 |
| T3.6 | 延迟/吞吐实测（rdcycle） | 测量日志 | 完成（单元级实测） | 需香山或 NEMU 计时 | `04_rtl_unit_perf.log`：3 cycle / 1.0 inst/cycle；NEMU 动态指令 78701 vs 89294 |
| T3.7 | 阶段三报告（实测替换估算） | `docs/phase3/*` | 完成 | T3.4/T3.6 | [cosim_report.md](file:///home/dbqxxs/xsriscv/cieriscv/docs/phase3/cosim_report.md) |
| T3.8 | 香山内集成（VFU） | 香山源码改动 | 完成 | 香山 `16ae9dd` + emu | I1–I7 完成（`FuType.vdot`/`VecDecoder`/`VdotCfg`/`VDotUnit`/VFEX0）；RTL 重生成 + emu 重建；定向 7/7、非法 5/5 |
| T3.10 | 香山 emu 汇编级用例（正/负/边界） | `tests/phase2/xs_emu/*.S` | 完成 | T3.8 | `vdot_directed.S`（7 用例：正/负/极值/符号交替/vl=8/vl=0）difftest 0 mismatch；`vdot_illegal.S`（5 类非法配置）5/5 |
| T3.11 | 香山 emu 实测加速比 | 实测日志 + 报告 | 完成 | T3.8 | `docs/phase3/perf_analysis.md` §6：9.8×（对标量，8-lane 公平）/ 11.8×（对 RVV 基线，16-lane，属上界），NITER=2000 |
| T3.12 | 香山三模式 Scala 编译与补丁重生成 | `patches/xiangshan-vdot.patch` | 完成 | T3.8 / T2.7 | `mill -i xiangshan.compile`：573 任务 0 error（28 s）；补丁 5 文件 +168/−7（含 2026-12-14 INT8 20-bit 累加截断修复）；emu 重跑见 B6 |
| T3.13 | 程序级 FU difftest（D3/T1b） | `tests/difftest/fu/` | **完成（chain=1）** | T3.8 / T2.7 | 连续 vdot 流 ref/NEMU/emu 三层独立：`chain=1` 3 配置 × 16 用例逐拍 difftest **48/48 PASS**（`docs/phase3/06_fu_difftest.log`）；UART 基址按平台参数化 |
| T3.58 | **VDot 模块 RTL-to-GDS 后端物理实现（2026-12-26）** | ECOS Studio `ws_vdot_full`、`docs/submission/VDot_RTL-to-GDS后端物理实现.md` | **完成** | T4.2 | 21/21 steps Success（44m48s）；Die 42,683.4 µm²、Setup WNS +2.448 ns、Hold WNS +0.100 ns、Fmax 132 MHz、DRC 0、LVS MATCHED、LEC IDENTICAL、Total Power 0.7405 mW、GDS 15,423,092 B；签核 65 pass / 0 blocked / 4 advisory warning / 1 unavailable；证据随 `submission_bundle/02_相关证明材料/09_后端物理实现证据/` |
| T3.57 | 完整 TPU 综合：`synth_anlogic` 实测（2026-12-26） | `docs/phase4/57_synth_anlogic_mxu.log` | **部分** | T3.56 | `tpu_mxu` 15 min 完成（AL_MAP_LUT4 35988 / ADDER 12299 / SEQ 1003）；`tpu_top` 卡 `memory_libmap` SAT（NRD=8 读端口） |
| T3.56 | VDOT-LLM 模拟环境体验路径（2026-12-26） | `vdot_llm/tests/demo_sim.sh`、`docs/vdot_llm_sim_guide.md` | **通过** | T3.55 | 一条命令：生成 8 tokens（'我是一个人工智能助手，可以帮助您解答'）+ NEMU 三模式逐位验证 PASS |
| T3.55 | Yosys 综合完整 RiscvTpu tile 引擎（2026-12-26） | `docs/phase4/56_yosys_riscvtpu_synth.log` | **通过** | T3.54 | `tpu_mxu_fp` 51646 单元（32 min）；`tpu_top` 完整 pkg 218735 单元（38.5 min）；int 桩包 9395 单元 |
| T3.54 | tpu_mxu 拆成 4 个子模块，Yosys 可综合（2026-12-25） | `rtl/tpu_mxu_gs.sv`、`tpu_mxu_i8.sv`、`tpu_mxu_i4.sv`、`tpu_mxu_fp.sv` | **通过** | T3.53 | `tpu_mxu` 1299 单元、`tpu_top` 9395 单元（int 桩包）；difftest 28/28、regress 87/87；`tpu_mxu_fp` 仍慢 |
| T3.53 | QAT 三值化小实验（2026-12-25） | `examples/qat_ternary_mlp.py`、`docs/qat_ternary.md` | **完成** | T3.52 | 合成任务：float 0.881 / PTQ 0.590 / QAT 0.687（+0.097）；`gemv_ternary`（vtdot）与 numpy 逐位一致 |
| T3.52 | T3b 完整版：emu 的 TPU 设备 = Verilated tpu_top RTL（2026-12-25） | `RiscvTpu/sim/emu/tpu_rtl_device.cpp`、`docs/phase4/55_t3b_rtl_backend_emu.log` | **通过** | T3.51 | emu 用 Verilated `tpu_top` 当设备后端：寄存器级 `TPU 52545650 00000027 00001234`；描述符级 `PASS 0000000A 00000001`（difftest 开） |
| T3.51 | T3b-lite：V1.5 AXI-Lite 外壳 + 真实 tile vs C 参考模型（2026-12-25） | `RiscvTpu/sim/v15/tb_axil_difftest.cpp`、`RiscvTpu/scripts/v15_axil_difftest.sh`、`docs/phase4/53_t3b_axil_difftest.log` | **通过** | T3.50 | 经 BAR0 配置 q0 → DMA host→L2 → COPY L2→L2 → 比对 L2_B 与源；RTL 与 `tpu_ref_model` 逐字节一致（`RTL vs REF: PASS`）。注：这是 T3b 的轻量版（未接香山 emu） |
| T3.50 | T3a 描述符级验证通过（2026-12-25） | `tests/phase3/tpu_emu_copy_img.S`、`patches/xiangshan-tpu-device-applied.patch`、`docs/phase4/52_t3a_emu_copy_descriptor.log`、`RiscvTpu/sim/emu/tpu_emu_ram_xs.c` | **完成** | T3.49 | emu 里 TPU 设备跑通 COPY(D2D) 描述符链：`PASS 0000000A 00000001`（STATUS=halted、ICOUNT=1、结果一致、difftest GOOD TRAP）。修 4 处：AXI4TPU sub-beat 偏移；DMA 读走 goldenmem；`difftest_ram_write` 索引减 PMEM_BASE；DMA 写后 `ref_memcpy(DUT_TO_REF)` 同步参考。程序侧门铃后加 `fence` |
| T3.49 | 安路 FPGA 收尾 + T3a emu 挂载 TPU + T4 监视器 + RiscvTpu FPGA 变体（2026-12-24） | `patches/xiangshan-tpu-device-applied.patch`、`tests/phase3/tpu_emu_probe.S`、`RiscvTpu/sim/tpu_mem_model.sv`（监视器）、`RiscvTpu/scripts/mem_perf.sh`、`RiscvTpu/docs/09_存储模型与带宽分析.md`、`fpga/anlogic/riscvtpu/`、`docs/phase4/51_t3a_emu_tpu_probe.log` | **部分完成** | T3.48 | ① **T3a 闭环**：Chisel `AXI4TPU.scala` + `SimMMIO` tpuRange(0x40003000) + `device.cpp`/`Makefile` 挂 `tpu_emu`，重建 emu（约 2.5 h），裸机探针实测 `TPU 52545650 00000027 00001234` + GOOD TRAP；② **T4 闭环**：DRAM 监视器（NBANK/BANK_BYTES/CHANNELS/T_RC）+ `mem_perf.sh` + 带宽分析；③ D15 仍开：Yosys 2 h 仍在 `read_verilog`（MXU 的 fp32 函数展开）；④ RiscvTpu FPGA 变体：MCOLS=2/ACT_BLOCKS=8/TMEM=4096 + sv2v，Verilator `bf16_1x1_k32` 3/3 PASS，Yosys 仍太慢 |
| T3.48 | 未闭环项清单 + 推进：NEMU TPU 设备构建 + D15 试综合（2026-12-23） | `ar/37`（内部清单）、`RiscvTpu/scripts/synth.sh`、`RiscvTpu/TODO.md`、`docs/phase4/49_nemu_tpu_dev_build.log`、`50_riscvtpu_synth.log` | **部分完成** | T3.46 | 清单见 `ar/37`（9 项，按优先级）；本轮：① NEMU `CONFIG_TPU_DEV=y` 完整构建成功（`tpu.c`+`tpu_ref_model.c` 链接进 `riscv64-nemu-interpreter`）；② D15 装 sv2v v0.0.12 → RiscvTpu RTL 转换成功、`tpu_csr` Yosys 综合 4022 单元；含 `tpu_mxu` 时 Yosys >5 min 跑不完 |
| T3.47 | 安路 FPGA SPI Flash 常驻烧录（2026-12-23） | `fpga/anlogic/flash_td.tcl`、`gen_td_project.py`、`capture_uart.py`（断电自动重连）、`docs/phase4/43..48_*.log` | **完成（端到端实物验证）** | T3.46 | 板载 Flash 识别 Puya P25Q16H（JEDEC 85 60 15，2MB）；TD GUI PROGRAM FLASH 对应 Tcl 从 td_commands_prompt.exe 字符串模板逆向确认：`download -bit <bit> -mode PROGRAM_SPI -sec 64 -cable 0`（内部 bit_to_vec→program_spi -spd 6）；烧 Phase B 可视化核 69.5s 无错误；`download -mode verify_spi` 回读逐位校验通过；断电重上电自动从 Flash 加载逐条 trace 直播（蓝闪→白，用户目视），UART 抓 12436B 与 JTAG 版**逐字节一致**，KEY1 重跑通过（证据 43~48） |
| T3.46 | 安路 FPGA Phase B：迷你 RISC-V 核执行 vdot（2026-12-23） | `fpga/anlogic/vdot_core.v`、`vdot_soc_top.v`、`vdot_core_prog.S`、`build_core_prog.py`、`vdot_prog_rom.v`、`tb_vdot_core.v`、`core_td.al` | **上板通过（可视化版 + Flash 常驻）** | T3.43 | RV32I 子集 + RVV 子集（vdot 三指令 + vle8/vse8），真编码取指-译码-执行；实物串口 `00000198 FFFFFFEC 00000003 / OK` 与黄金模型逐位一致（`docs/phase4/30_board_core_uart.log`）。上板调试修复 TD RAM 推断差异：1KB RAM 被展开成 8192 FF 致 47480 LUT 超限（PHY-9011），DATA_WORDS 256→16 后 TD 实测 16146 LUT(82.4%)/3278 FF/12 DSP，最小周期 21.3ns TNS=0（证据 27~29）。**可视化升级**：核退休 trace 端口 + 顶层 FSM 逐条打印 `#NNN PC I 助记符 [附加段]`（PACE 30ms/条，273 条 ≈9.5s，蓝闪→白），程序输出经 64B FIFO 在 trace 后原样发出；TD 17611 LUT(89.85%)/28.805ns TNS=0，板上抓 12436B 全程 FAIL=0（证据 26/31~34）；已烧 SPI Flash 常驻上电自动直播（T3.47） |
| T3.45 | 安路 FPGA A+：交互式串口调试控制台（2026-12-23） | `fpga/anlogic/uart_rx.v`、`vdot_console_top.v`、`tb_vdot_console.v`、`console_send.py`、`vdot_console.adc`、`console_td.al` | **上板通过（2026-12-23）** | T3.43 | 终端里喂向量调 vdot：`V m vs1:32hex vs2:32hex` → `R vd OK/IL`；3 模式 + H 实测 0x78 / 0x18800000188 / 0x800000008；TD 5.6.4 实测 1910 LUT(9.74%)/1499 REG/12 DSP，最小周期 15.771ns TNS=0（证据 35~37）；21:30:40 JTAG 下载后实物 `--demo`（种子 20261223，3 模式×8 条）**24/24 PASS** + H/V 手动命令交互全对（证据 38）；主机 `console_send.py --interactive` 即「输入演示指令」入口 |
| T3.44 | 安路 FPGA Phase C：小模型 MLP 推理（2026-12-23） | `fpga/anlogic/gen_mlp_rom.py`、`mlp_rom.v`、`vdot_mlp_top.v`、`tb_vdot_mlp.v`、`synth_anlogic_mlp.ys`、`mlp_td.al`、`docs/fpga_anlogic.md` §7.12 | **上板通过（2026-12-23）** | T3.43 | 2 层 int8 MLP（64→16→8），层1 = 16×8 次 vdot.vv、层2 = 8×2 次；h = clamp(acc >>> 7, 0, 127)；与 numpy 黄金模型逐位一致（MLP FFFF4714 …）；TD 5.6.4 实测 1912 LUT(9.76%)/12 DSP，最小周期 13.791ns TNS=0（证据 39~41）；21:34:01 JTAG 下载，板上抓 76B `MLP <8×8hex>` 与黄金模型逐位一致、白灯（证据 42） |
| T3.43 | 安路（Anlogic）低端 FPGA 实物验证（al_fpga 分支，2026-12-22 → 上板 2026-12-23） | `fpga/anlogic/`、`docs/fpga_anlogic.md`、`docs/phase4/11..20_*.log` | **Phase A 上板通过** | T3.42 | 可行性分析（EG4S20：19,600 LUT4 / 29 DSP / 1088 Kbit eRAM / 2M×32 SDRAM）：VDot 顶层 ≈ 4.0K LUT4 + 772 FF + 8 DSP（20%/4%/28%），可行；RiscvTpu 需裁剪（MXU 128→16–32 MAC、TMEM 16K→4K）；Qwen2.5-0.5B 不可行、≤8 MB 小模型可行。落地 `fpga/anlogic/`（VDot+ROM+UART 自检，Verilator 输出 `VDOT 24/24 OK`，Yosys synth_anlogic 通过）；**2026-12-23 TD 5.6.4 全流程 + AL-Link Mini JTAG 下载 + 实物串口 `VDOT 24/24 OK`（白灯），证据 `docs/phase4/16_board_bringup.log`**；同日升级**全程可视自检**（逐条 UART 打印 + LED 进度闪烁，PACE 200ms/条），实物抓到 1244 字节全过程 24/24 PASS（证据 `17_board_uart_visual.log`，TD 1864 LUT/13 DSP，TNS=0） |
| T3.42 | VDot 形式化验证（Yosys sat 时间归纳，2026-12-22） | `formal/vdot_formal.v`、`scripts/formal_vdot.sh`、`docs/formal_vdot.md`、`docs/phase4/10_formal_vdot.log` | **完成** | T2.x/T3.x | 模块级 7 条性质（写回正确性三模式、valid/illegal 对齐、互斥、dirty、高位清零、vl=0 不写回）；`sat -seq 4 -tempinduct -set-init-zero` 在 induction length 3 收敛（无界证明）；变异测试（改错参考模型）12 s 报 FAIL；未覆盖：香山集成层/Chisel 包装/异常路径 |
| T3.41 | vdotlang P3-1：tile 级 SPMD 层（映射到 RiscvTpu，2026-12-22） | `vdotlang/tpu.py`、`tests/test_vdotlang_tpu.py`、`docs/vdotlang.md` §9 | **完成** | T3.40 | `from vdotlang import tpu as tl`：`@tl.kernel(S=4)` + `program_id()`/`num_programs()`（slice = tile）、`all_gather`/`all_reduce`（跨 slice，模拟 NoC/L2）、`dot`（int8 精确整数矩阵乘 = RiscvTpu MXU prec=0 契约）；S 个 slice 用线程 + Barrier；测试 7/7 PASS，含与 `RiscvTpu/tests/ref_tpu.py` `group_sum` 的交叉验证；边界：不是 Verilator RTL |
| T3.40 | vdotlang P3-2：LLVM IR 后端（2026-12-21） | `vdotlang/llvm.py`、`vdotlang/{compiler,runtime}.py`、`tests/test_vdotlang.py`、`docs/vdotlang.md` | **完成** | T3.39 | `backend="llvm"`：IR → LLVM IR（`<vscale x 8 x i8>` + `llvm.riscv.vdot.vv` intrinsic）→ `llc` → as → ld → spike；标量用 alloca、循环用 br/phi 结构；因 intrinsic 不带 vl/policy，把 `llvm.riscv.vsetvli.i64(16,0,0)` 与 intrinsic 包进 noinline 包装函数避免 RVV pass 重排 vtype；harness 复用汇编后端（`external_call="kernel"` + 栈）；测试 25→28 项（spike 28/28、ref 27/27、llvm 27/27）；LLVM 后端不支持 quantize/float32 |
| T3.39 | vdotlang P2-3：动态形状（运行期循环边界，2026-12-21） | `vdotlang/{ir,language,compiler,runtime}.py`、`tests/test_vdotlang.py`、`docs/vdotlang.md` | **完成** | T3.38 | `ol.range(Scalar)`：循环边界可以是运行期标量（如 `ol.load(shape, 0)`）；IR `loop.imm` 可为 Scalar，活跃期把边界标量保到 loop 结束，代码生成 `blt cnt, bound_reg, L`；解释器按运行期值迭代；`stats` 记 `dynamic_loops`；测试 23→25 项（spike 25/25、ref 24/24） |
| T3.38 | vdotlang P2-1/P2-2：`ol.quantize` 降级 RVV FP + 批量回读（2026-12-21） | `vdotlang/{ir,language,compiler,runtime}.py`、`tests/test_vdotlang.py`、`docs/vdotlang.md`、`docs/phase3/18_vdotlang.log` | **完成** | T3.37 | ① float32 Buffer + `FVec` + `ol.load`→`vle32.v`；`ol.quantize(FVec, scale)` → `vfdiv.vf`/`vfcvt.rtz.x.f.v`/`vnclip.wx`×2（clip(trunc(x/scale))，与 numpy 对拍）；② spike 回读改 HTIF syscall 64（write）：一行十六进制一次 syscall，取代逐字符 bcd；③ 测试 20→23 项，spike 23/23、ref 22/22 PASS |
| T3.37 | vdotlang P1：运行期循环 + NEMU 后端 + 指令计数 + tile 级库函数（2026-12-21） | `vdotlang/{ir,language,compiler,runtime}.py`、`tests/test_vdotlang.py`、`docs/vdotlang.md`、`docs/phase3/18_vdotlang.log` | **完成** | T3.36 | ① `ol.range` 真循环（IR `loop` 体 + `addi/blt`，汇编里循环体只出现一次）+ `ol.local` 循环携带标量（固定寄存器）；② `backend="nemu"`（UART16550 0x310b0000 输出 + `nemu_trap` 退出，objcopy 平面镜像）；③ `Result.stats` 动态指令计数（vdot = N×(K/8)）与 `asm_insns`；④ tile 级 `ol.matvec`/`ol.gemv`/`ol.matvec_i4`/`ol.matvec_ternary`；测试 20/20 PASS（spike + ref 两后端，含 NEMU 后端用例） |
| T3.36 | Python 层 kernel 语言 vdotlang（仿 openTPU `@ol.jit`，2026-12-21） | `vdotlang/`（ir / language / compiler / runtime / kernels）、`tests/test_vdotlang.py`、`examples/vdotlang_demo.py`、`scripts/vdotlang_check.sh`、`docs/vdotlang.md`、`docs/phase3/18_vdotlang.log` | **完成** | T3.35 | `from vdotlang import language as ol`：`@ol.jit` trace → IR → RISC-V 汇编（vdot/vdot4x2/vtdot + vle8/vse8/vadd/vmul/vmax/vmv.x.s）→ GNU as → ld → spike，结果经 HTIF 控制台读回；另有 numpy 参考解释器；测试 12/12 PASS（spike 与 ref 两后端），含 gemv_i8 / gemv_i4 / gemv_ternary / mlp kernel、与 `tests/ref_vdot.py` 黄金模型交叉验证；限制：无运行期循环、单 program、寄存器 12 标量/29 向量 |
| T3.35 | Clang RVV builtin（`riscv_vector.td`，2026-12-16） | `clang/include/clang/Basic/riscv_vector.td`、`patches/clang-riscv-vdot.patch`、`tests/llvm/vdot-builtin.c`、`tests/llvm/vdot_builtin_e2e.c`、`scripts/clang_vdot_builtin_check.sh`、`docs/phase3/17_clang_vdot_builtin.log` | **完成** | T3.34 | 三条 builtin `__riscv_vdot_vv_i8m1` / `__riscv_vdot4x2_vv_i8m1` / `__riscv_vtdot_vv_i8m1`（`HasMasked=false, HasVL=false, RequiredFeatures=["xcievdot"]`，返回 `vint32m1_t`）；正例：clang -S 生成三条指令；负例：未启用 `xcievdot` 报 `builtin requires at least one of the following extensions: xcievdot`；端到端：clang → 打过补丁的 GNU as → ld → spike 实跑 PASS（0x78）。同时把 LLVM intrinsic 结果类型改为 `vint32m1`（`nxv2i32`），与 C 侧语义一致 |
| T3.34 | LLVM 回归测试（MC + CodeGen，2026-12-16） | `tests/llvm/vdot-mc.s`、`tests/llvm/vdot-intrinsic.ll`、`scripts/llvm_lit_vdot_check.sh` | **完成** | T3.32 | 上游风格测试（RUN + FileCheck）：MC 正例/负例（门控）+ CodeGen 正例/负例，4 项全 PASS；日志 `docs/phase3/16_llvm_lit_vdot.log` |
| T3.33 | LLVM IR 端到端执行（2026-12-16） | `tests/llvm/`、`scripts/llvm_e2e_check.sh`、`docs/phase3/15_llvm_e2e_spike.log` | **完成** | T3.32 | IR → llc → GNU as → ld → spike 实跑：`vdot.vv v8,v8,v9` 执行结果 0x78 正确（PASS）；沿途两个坑：① 链接基址 0x80000000 用 medlow 的 lui 会越界 → `-code-model=medium`（auipc）；② intrinsic 不带 vl，需 harness 先 `vsetvli e8,m1` |
| T3.32 | LLVM IR→汇编验证通过（2026-12-16） | `scripts/llvm_llc_intrinsic_check.sh`、`docs/phase3/14_llvm_llc_vdot.log` | **完成** | T3.31 | 根因：LLVM 里 `vint8m1_t = nxv8i8`（vscale=VLEN/64），测试 IR 误用 `<vscale x 16 x i8>`（=m2）→ `Cannot select`；改用 `.nxv8i8` 后三条 intrinsic 均选出 `vdot.vv`/`vdot4x2.vv`/`vtdot.vv`；另给三条 `Pat` 包 `let Predicates=[HasVendorXcievdot]`（此前不门控） |
| T3.31 | LLVM IR→汇编验证（llc，2026-12-15/16） | `ar/22 §2.4` | **未通过** | T3.30 | llc 构建完成（rc=0，约 4h，机器被抢占）；`llc -mattr=+v,+xcievdot` 报 `Cannot select: intrinsic %llvm.riscv.vdot.vv`；已确认模式在 `RISCVGenDAGISel.inc` 生成（VDOT_VV/VDOT4X2_VV/VTDOT_VV 三条）且类型检查 nxv16i8 正确，但匹配不到；需 debug 构建查 matcher 的 intrinsic id 分派 |
| T3.30 | LLVM 特性门控 + IR intrinsic（2026-12-15） | `patches/llvm-riscv-vdot.patch`（3 文件 +53 行）、`scripts/llvm_mc_vdot_check.sh` | **完成** | T3.29 | 加 `Xcievdot` 扩展（RISCVFeatures.td）+ 三条指令谓词改为 HasVendorXcievdot（未启用报 requires）；加 `int_riscv_vdot_vv/vdot4x2_vv/vtdot_vv` 与 `VI8M1.Vector` 选择模式（第一版类型推断失败已修）；llc 构建中待 IR→汇编验证 |
| T3.29 | LLVM MC 指令定义（2026-12-15） | `patches/llvm-riscv-vdot.patch`、`scripts/llvm_mc_vdot_check.sh` | **完成** | T3.24 | llvm-project sparse clone + `RISCVInstrInfoV.td` +20 行（OPIVV/OPMVV 弄错一次后修正）；`llvm-mc -triple=riscv64 -mattr=+v` 汇编得到三条正确编码并可反汇编；日志 `docs/phase3/13_llvm_mc_vdot.log` |
| T3.28 | 大规模随机压力 10⁶（2026-12-15） | `scripts/random_stress.sh`、`docs/phase3/12_random_stress_1m.log` | **完成** | T3.14 | 3 模式各 35 万条共 **1,050,000 条 → FAIL=0 PASS**；修 fu_prog 用例数立即数（改 set_addr）与大用例需 `--max-instr 200000000`；对应 ar/11 M-D「10⁶ 随机 0 mismatch」 |
| T3.27 | spike 全量向量自检（2026-12-15） | `tests/spike/gen_spike_vectors.py`、`scripts/spike_vectors_check.sh` | **完成** | T3.25 | 3032 条可运行向量在 spike 上全部通过（rc=0）；日志 `docs/phase3/11_spike_vectors.log`；vstart 合规性经 RVV 1.0 §3.7 确认允许（文档更正） |
| T3.26 | OpenSTA 综合级 STA（2026-12-15） | `scripts/sta_opensta.sh`、`docs/phase4/09_opensta_vdot.log` | **完成（pre-layout）** | — | OpenSTA 3.2.0（源码构建，需 Eigen3+CUDD）读 ICSprout55 liberty + PDK 网表：最长路径 **1.98 ns**（24 级门，setup 0.04 ns），10 ns 约束 slack +7.98 ns；对应 fmax ≈ 495 MHz（理想时钟、无线负载、TT 单角；非签核） |
| T3.25 | spike 自定义指令对拍（2026-12-15） | `tests/spike/`、`scripts/spike_vdot_check.sh` | **完成** | T3.16 | riscv-isa-sim 加三条 insn + encoding 注册；`spike --isa=rv64gcv` 跑 `spike_vdot_test.elf` → rc=0；日志 `docs/phase3/09_vdot_as_spike.log`；发现 funct6 0x3d/0x3e 与 Zvabd/T-HEAD 扩展编码冲突（登记 ar/18） |
| T3.24 | GNU as / objdump 指令定义（2026-12-15） | `patches/binutils-riscv-vdot.patch`、`scripts/gnu_as_vdot_check.sh` | **完成** | T3.15 | binutils-gdb 补 `include/opcode/riscv-opc.h` + `opcodes/riscv-opc.c`；`as-new` 汇编 `vdot.vv v3,v1,v2` → `fe2081d7`，`objdump -d` 正常显示；日志 `docs/phase3/10_gnu_as_vdot.log` |
| T3.23 | bench 三模式对比（2026-12-15） | `bench/bench_vdot.c`、`bench/build.sh` | **完成** | T3.22 | NEMU 指令数口径 GEMV：INT8 1.72×、INT4 2.22×、三值 14.94×；`docs/phase2/logs/21_bench_three_mode_nemu.log`；注明 rdcycle 非周期 |
| T3.22 | 三模式库补全 + 修复后回归（2026-12-15） | `lib/`（INT4 pack/dot/gemv/gemm + 三值 GEMM）、`scripts/run_emu_postfix.sh` | **完成** | T3.16/T3.21 | 库自检 50 项 OK（NEMU + emu）；P0 修复后 emu 9 项回归全 PASS，cycleCnt 逐项一致无性能回归 |
| T3.21 | **P0 写回缺陷修复**（2026-12-15） | `VDotUnit.scala`（vs1/vs2/mode 随 `pipeReg` 流水） | **完成** | T3.14 | 波形实证根因：FU 用当前输入 src 计算、pdest 来自 3 拍后 ctrlPipe；修复后 `diag_vdot2` 输出 `00000078 00000010`，`chain=4` 三模式 16 用例全 PASS（`docs/phase3/08_fu_difftest_chain4_fixed.log`），补丁已重生成 |
| T3.14 | 多条 vdot 在飞写回缺陷定位（P0） | `ar/12`、`tests/difftest/fu/diag_*.py` | **已修复（见 T3.21）** | T3.13 | 最小复现：2 条背靠背 vdot 期望 `78 10`、实测 `10 10`；3 条期望 `78 10 60`、实测 `78 60 60`。排除加载（4 条 vle8 内容正确）、延迟（`ctrlPipe_3` 与 `CertainLatency(3)` 一致）、测试程序（独立地址寄存器）、通用路径（`vmul` 背靠背正确）四类原因；定位为 VFEX0 单 `VfWB` 端口下的写回丢失/重复。修复需改 RTL 并重建 emu（约 2 h） |
| T3.19 | 三模式整程序加速比（P4） | `docs/phase3/11_perf_three_mode.md` | **完成（单条在飞）** | T3.11 | 四内核法实测：INT8 0.508 cyc/iter、INT4 0.502、三值 0.502；vs 标量/RVV = 9.8/11.8×、9.9/12.0×、9.9/12.0×；新增 `vdot_perf_dual.S` 与 2 份 emu 日志（均 `PERF result=OK`）；注明仅单条在飞口径 |
| T3.20 | FPGA 资源论证（P5） | `docs/phase4/08_yosys_synth_xilinx.log`、`ar/14` | **完成（综合级）** | — | 无 Vivado/板卡；Yosys `synth_xilinx -family xc7` 实测 2013 cells / 8 DSP48E1 / 228 FDRE / ≈777 LC / CHECK 0 问题；频率仅估算（100–250 MHz），如实标注非 STA/非上板 |
| T3.17 | CI 门禁（P4 部分） | `.github/workflows/regress.yml` | **完成** | — | 3 个 job：单元回归（`run_unit_tests.sh`）、严格 lint（`verilator -Wall` 零告警）、工具链（汇编宏编码校验，无交叉工具链时自动跳过）；本地已验证 lint 步骤 0 告警 |
| T3.18 | 边界用例与压力测试（P3 部分） | `--select boundary/random` | **完成（chain=1）** | T3.13 | 新增用例选择器：`boundary` 优先 `TC-4B*/TC-4F*`，`random` 按种子可复现；NEMU 上边界 3 配置 × 8 用例 PASS、压力 256 用例 × 3 模式 = **768 条连续 vdot / 0 fail**；香山 emu 边界验证日志 `docs/phase3/07_fu_difftest_boundary.log` |
| T3.16 | 算子库与基准（P2） | `lib/`、`bench/` | **完成（库）** | T3.15 | `lib/vdot_lib.{h,c}`：dot8/dot/gemv/pack_b/gemm/quant/dequant/ternary 共 8 个 API，纯 C 裸机可用；`lib/test_vdot_lib.c` 6 组自检在 NEMU 上 **RESULT: PASS**（GEMM 用转置 Bt 保证列连续）；`bench/bench_vdot.c` 用 rdcycle 对比标量基线 |
| T3.15 | C intrinsic 与汇编宏工具链（P1） | `include/riscv_vdot.h`、`include/vdot_macros.inc`、`examples/`、`docs/toolchain.md` | **完成** | — | 零依赖方案（不改 binutils/LLVM）：`register ... asm("v1")` 固定向量寄存器 + `.word` 常量编码；实测 `vle8.v v1,(a0)` 零额外搬运；`examples/vdot_demo` 在 NEMU 上 `vdot=00000078`、`vtdot=00000008`、`RESULT: PASS`；gas 宏 `VDOT_VV 3,1,2` → `0xfe2081d7` |
| T3.9 | 阶段一（环境/hello/vadd 波形） | 日志 + 波形 + 文档 | 完成 | xs-env | `docs/phase1/logs/01–04`、`wave/vadd_pipeline_wave.png`、`vadd_wave.md`；emu 构建 EXIT=0 |
| T4.1 | RTL 死逻辑清理与严格 lint 门禁 | `VDot.v` 修订 | 完成 | T2.2 | `02_verilator_lint.log`：4 告警 → **0** |
| T4.2 | generic 综合与逻辑深度评估 | 综合日志 | 完成（三模式） | T4.1 | `06_yosys_synth_3mode.log`：7427 单元 / 356 FF / 最长路径 25 级；INT8 对照 `05_yosys_synth_int8_recheck.log`：4187 / 172 / 25 |
| T4.3 | 面积估算（GE 口径） | 估算表 | 完成 | T4.2 | `release_report.md` §3.2：三模式 ≈10.1k–15.8k GE（INT8 单模式 5.35k–8.38k）；§3.4 补 PDK 映射 ≈10.87k GE |
| T4.9 | 55nm PDK 标准单元映射综合 | 面积报告 | 完成（2026-11-30） | T4.2 | `scripts/synth_pdk55.sh`、`docs/phase4/07_yosys_synth_pdk55.log`：**15,653.52 µm² / 4,936 单元 / 358 FF**；门级 3047/3047 PASS |
| T4.4 | 加速模型（延迟/吞吐）与答辩口径 | 模型表 | 完成 | T4.1 | `release_report.md` §5：4.0× 延迟 / 6.0× 吞吐（模型） |
| T4.5 | 清理后全量回归（单元/协同/基线） | 回归日志 | 完成 | T4.1 | 3047/3047；NEMU 3032 用例 / 4551 字，0 mismatch；基线 6.0× |
| T4.6 | 一键回归脚本（单元+lint+Chisel 等价+协同+基线） | `scripts/run_all.sh` | 完成 | T4.5 | 本机 `ALL : PASS`（7 步全绿） |
| T4.7 | 文档一致性同步（行号/信号/面积口径） | `design.md` v1.3、`perf_analysis.md` §6.5、`ipd/01` Q5 | 完成 | T4.1–T4.4 / T2.7 | 三模式语义、编码、结果布局、位宽与 §6.5 吞吐口径全系列对齐 |
| T4.8 | 三模式 Chisel 生成与等价回归 | `rtl/chisel/VDotCore.sv`（475 行） | 完成 | T2.7 | `mill` + firtool 生成含 `io_in_mode`；`scripts/run_chisel_equiv.sh` 3047/3047 PASS |

## 4. 阻塞与风险

| # | 阻塞项 | 缺什么 | 解锁条件 | 解锁后下一步 |
|---|---|---|---|---|
| B1 | 阶段一全部内容 | — | — | **已关闭（2026-11-01）**：emu 构建、hello 运行、vadd 波形与四份日志均已入库（见 §2 的 1.1–1.3 证据） |
| B2 | 香山内集成与回归 | — | — | **已关闭（2026-11-03）**：I1–I7 完成，RTL 重生成 + emu 重建；定向 7/7 difftest 0 mismatch、非法 5/5；见 `docs/phase2/logs/xs_emu_*.log` |
| B3 | 真实加速比 | — | — | **已关闭（2026-11-03）**：emu 实测 9.8×（对标量，8-lane 公平）/ 11.8×（对 RVV，16-lane，属上界），见 `perf_analysis.md` §6 |
| B4 | PDK 面积/时序签核 | 工艺库 + STA | 环境允许 | **面积已关闭（2026-11-30）**：icsprout55 55nm 映射 **15,653.52 µm² / 4,936 单元 / 358 FF**；**时序仍待做**（ns/GHz 需布局布线 + STA） |
| B5 | 三模式综合面积 | yosys 环境 + 三模式 `VDot.v` | 有 yosys | **已关闭（2026-11-10）**：`.tools/yosys`（0.52-2）实跑，7427 单元 / 356 FF / 25 级，见 `docs/phase4/06_yosys_synth_3mode.log` |
| B6 | INT4/三值系统级 emu | — | — | **已关闭（2026-12-14）**：重建 RTL + emu 后，`vdot_dual_directed.S`（INT4 D0–D5 + 三值 T0–T5，双结果 r0/r1 + 高位零 + 哨兵）在香山 emu + NEMU difftest 上 **DUAL fails=00000000**、`HIT GOOD TRAP`；日志 `docs/phase2/logs/xs_emu_vdot_dual_directed.log` |

> **表述口径（2026-12-14 更新）**：三模式（INT8/INT4/三值）的**单元级 + NEMU + Chisel + 香山 emu 系统级**证据已闭环。可宣称"`vdot` 三模式在模块级、NEMU 协同层与香山 emu + difftest 完成验证；INT8 定向 7/7、非法 5/5、INT4/三值双结果 D0–D5/T0–T5 全 PASS；INT8 实测加速比 9.8×（lane 公平）/11.8×（16-lane 上界）"以及"55nm PDK 逻辑综合面积 15,653.52 µm²"。不得把单元级 MAC/cycle 外推为整程序加速比，不得宣称 PDK 级**时序**签核、真实频率绝对性能与 FPGA/流片结果。程序级 FU difftest 在 `chain=1` 下 3 配置 × 16 用例全 PASS；`chain≥2` 的写回缺陷已定位并修复（T3.21，2026-12-15），`chain=4` 三模式 × 16 用例全 PASS（`docs/phase3/08_fu_difftest_chain4_fixed.log`）。仍不得把单元级「背靠背 1.0 inst/cycle」外推为系统级吞吐。

## 5. 当前环境复跑记录（2026-11-08 / 2026-11-02 / 2026-11-03）

### 2026-11-08 三模式回归（T2.7 / T3.12 / T4.8）

| 步骤 | 结果 | 说明 |
|---|---|---|
| `bash scripts/run_unit_tests.sh`（6 步） | **PASS** | 3047/3047，0 fail；延迟 3 cycle；三模式吞吐 1 inst/cycle；`total_cycles 21588`；`int4_nibble 16/16`、`ternary_boundary 3/3`、`reserved_mode` PASS |
| 行覆盖率 | **55/55 = 100%** | `--coverage-line` + `annotate-min 1`，`logs/07_coverage.log` |
| `python3 tests/run_nemu_cosim.py` | **PASS** | 3032 用例（int8=1513/int4x2=759/vtdot=760）/ 4551 字 / 0 fail；三模式 boundary PASS |
| `bash scripts/run_chisel_equiv.sh` | **PASS** | 三模式 `VDotCore.sv`（475 行）；3047/3047、3 cycle、三模式 1.0 inst/cycle |
| `mill -i xiangshan.compile` | **PASS** | 573 任务，0 error，28 s；`patches/xiangshan-vdot.patch` 重生成（5 文件 +157/−7） |

### 2026-11-03 香山 emu 系统级验证（B2/B3 关闭）

| 步骤 | 结果 | 说明 |
|---|---|---|
| RTL 重生成（mill + firtool） | **EXIT=0** | 27 min（主机负载较高）；`build/rtl/VDotUnit.sv` 中已出现 `vpu_vsew/vpu_vlmul/vpu_vill` 端口，`vecWen` 不再被抑制 |
| emu 重建（Verilator 5.034 + C++，`-j48`） | **EXIT=0** | 约 75 min；产物 `build/emu` |
| `vdot_directed`（difftest） | **PASS** | `DIRECTED fails=00000000`、`HIT GOOD TRAP`；992 inst / 13,565 cyc；0 mismatch |
| `vdot_illegal`（`--no-diff` 自检） | **PASS** | `ILLEGAL traps=00000005 other=00000000`、`HIT GOOD TRAP`；10,429 cyc |
| 普通非法指令对照（difftest） | 已知误报 | 陷阱指令提交时参考模型 CSR 滞后；DUT 侧正确（`logs/xs_emu_baseline_illegal_difftest.log`） |
| `perf_empty/vdot/rvv/scalar`（difftest） | **PASS** | cycleCnt 11,108 / 12,123 / 23,109 / 21,022（NITER=2000），`PERF result=OK` |
| 实测加速比 | **9.8× / 11.8×** | 对标量（8-lane 公平）/ 对 RVV 基线（16-lane，上界），见 `docs/phase3/perf_analysis.md` §6 |

### 2026-11-02 单元/协同回归

> 2026-11-01 的记录见本节末尾历史段；2026-11-02 在阶段二收口时复跑。

| 步骤 | 结果 | 说明 |
|---|---|---|
| `bash scripts/run_unit_tests.sh`（6 步） | **PASS** | 1518/1518，0 fail；延迟 3 cycle / 非法 3 cycle；吞吐 1 inst/cycle；`total_cycles 10220`；`lane_checks 8/8`、`replay_checks 3/3`、`reserved_sew`、`reset_idle` 均 PASS |
| 行覆盖率 | **36/36 = 100%** | `--coverage-line` + `verilator_coverage --annotate-min 1`，`logs/07_coverage.log` |
| `bash scripts/run_chisel_equiv.sh` | **PASS** | Chisel 6.6.0 编译 + firtool 1.62.1 生成 `VDotCore.sv`；同一测试台 1518/1518、3 cycle、1.0 inst/cycle |
| `bash scripts/run_all.sh`（7 步） | **ALL : PASS** | 单元 → 严格 lint → Chisel 等价 → NEMU 自测 → RTL↔NEMU → 基线全绿 |

### 历史复跑记录（2026-11-10，三模式综合）

本机装好 yosys 0.52-2（Debian deb 解包到 `.tools/yosys`，不改系统）后，关闭 B5：

| 步骤 | 结果 | 说明 |
|---|---|---|
| 三模式综合 `rtl/verilog/VDot.v` | **PASS** | **7427 单元 / 356 FF / 最长 R2R 25 级**；`docs/phase4/06_yosys_synth_3mode.log` |
| INT8 单模式复核（`20aab6e` 版 RTL） | **PASS** | 4187 单元 / 172 FF / 25 级，与历史 4186 一致；`docs/phase4/05_yosys_synth_int8_recheck.log` |
| 增量归因 | 确认 | +3240 单元（+77.4%）、+184 FF；关键路径深度与终点不变（仍为 EX2 的 INT8 20-bit 树） |
| 55nm PDK 映射（2026-11-30） | **PASS** | **15,653.52 µm² / 4,936 单元 / 358 FF（≈10.87k GE）**；icsprout55 9T SVT TT 1.2V/25°C；门级回归 3047/3047；`docs/phase4/07_yosys_synth_pdk55.log` |

### 历史复跑记录（2026-11-01）

工作区迁移后，在 `/home/dbqxxs/xsriscv/cieriscv` 重新执行全链路，用于确认"文档结论仍成立"：

| 步骤 | 结果 | 说明 |
|---|---|---|
| emu 构建（Chisel+firtool → Verilator → C++ 链接） | **PASS** | `EXIT=0`；三阶段 15:33 / 8:43 / 29:58，总约 54 min；148 条 elaboration warning（无 error）；产物 261,132,232 B |
| `hello.bin` 运行（1.1） | **PASS** | `hello xiangshan, I am qxriscv, IP address: 192.168.0.168`；`HIT GOOD TRAP at pc=0x80000020`；instrCnt 295 / cycleCnt 10,819；Host 74,084 ms |
| `vadd.bin` 运行 + 波形（1.3） | **PASS** | `HIT GOOD TRAP at pc=0x80000038`；instrCnt 18 / cycleCnt 8,351；VCD 100,664,602 B（8200–8360）；Host 42,404 ms |
| `bash scripts/run_unit_tests.sh` | **PASS** | 1518/1518，0 fail；延迟 3 cycle / 非法 3 cycle；吞吐 1 inst/cycle；`total_cycles 10148` |
| Verilator 严格 lint | **PASS** | 0 告警 0 错误 |
| NEMU 自测 + RTL↔NEMU | **PASS** | 1513 vs 1513，`mismatch=0`；NEMU 退出码 0 |
| RVV 组合基线 | **PASS** | 1513/1513，`alu_op_ratio 6.0x` |
| `bash scripts/run_all.sh` | **ALL : PASS** | 6 步全绿 |

本次复跑同时修复了一个环境迁移缺陷：`build/obj_dir` 中的旧 Makefile 写死旧工作区绝对路径，导致构建失败；已在 `scripts/build_sim.sh` 增加"陈旧构建目录自动清理"。本次**未能复跑** generic 综合（当时环境无 yosys），综合数据引用 `docs/phase4/01_yosys_synth.log` 历史证据；该项已于 2026-11-10 关闭（见上一条复跑记录）。

阶段一在三阶段复跑之外单独执行：`.tools/` 手工等价部署工具链 → 构建香山 `16ae9dd` 的 emu（约 54 min，`EXIT=0`）→ 跑 hello（Host 74,084 ms）→ 跑 vadd 并 dump 波形（Host 42,404 ms）→ `scripts/plot_phase1_wave.py` 出图。原始日志见 `docs/phase1/logs/`，波形分析见 `docs/phase1/vadd_wave.md`。

## 6. 变更记录

| 日期 | 变更 |
|---|---|
| 2026-12-27 | `tpu_top` 5h `synth_anlogic` 超时：根因 `u_tmem.mem` 走 FF 映射（131k FF → 242 万门）→ ABC 做不了；下一步把 `tpu_tmem` 改同步读 |
| 2026-12-26 | `tpu_top` `synth_anlogic`：memory 映射到 `$__ANLOGIC_BRAM32K_`（BRAM）✓；`abc -lut 4:6` 跑 60 min 未完 → 2h 超时；5h 版重启 |
| 2026-12-26 | **VDot 模块 RTL-to-GDS 完成**：ECOS Studio `ws_vdot_full` 21/21 步（44m48s），Die 42,683.4 µm²、Setup +2.448 ns / Hold +0.100 ns、Fmax 132 MHz、DRC 0、LVS MATCHED、LEC IDENTICAL、Total Power 0.7405 mW、GDS 15,423,092 B；签核 65 pass / 0 blocked / 4 advisory warning / 1 unavailable（天线规则缺失、EMIR 占位工艺如实披露）；提交包新增整体设计总览、后端报告、形式化/工具链/FPGA/QAT 专题、全量测试报告与阶段七视频 |
| 2026-12-26 | **ACT memory 改同步读 + MXU 1 拍 prefetch** → `synth_anlogic` 映射到 `$__ANLOGIC_BRAM32K_`（BRAM）；regress 87/87 + difftest 28/28 |
| 2026-12-26 | **tpu_act memory 改字数组**（`logic [511:0] dat [NBLK]`）：`$memrd` 276→少量，`memory_libmap` SAT 15,859→270（59×）；regress 87/87 + difftest 28/28；memory 映射到 LUTRAM（`DRAM16X4`）后 techmap 仍慢 |
| 2026-12-26 | `tpu_top` 综合阻塞在 `memory_libmap` SAT：NRD=8/2、ram_style=block 都超时（40~60 min）；`tpu_mxu` 单独 15 min 通过 |
| 2026-12-26 | **完整 TPU 综合**：`tpu_mxu` `synth_anlogic` 15 min 完成（AL_MAP_LUT4 35988 等，总 102091 单元）；`tpu_top` 卡 `memory_libmap` SAT（tpu_act NRD=8 读端口，60 min 超时） |
| 2026-12-26 | **Yosys 综合完整 tile 引擎通过**：`tpu_mxu_fp` 51646 单元（32 min）、`tpu_top` 218735 单元（38.5 min）；int 桩包 9395 单元 → FPGA 变体走 int-only |
| 2026-12-25 | `tpu_mxu_fp` 600s 只到 5095/35651 单元（约需 70 分钟）→ fp 路径仍慢；int 路径已可综合（tpu_mxu 1299 / tpu_top 9395） |
| 2026-12-25 | **MXU 拆成 4 个子模块**：Yosys 终于能综合（tpu_mxu 1299 单元 / tpu_top 9395 单元，int 桩包）；difftest 28/28、regress 87/87；修参考模型 VERSION 写死 0x01010840 的既有 bug |
| 2026-12-25 | tpu_mxu Yosys 友好化重写 4 步（无分支 grp_sum / 模块级数组 / i8_block 内联 / 局部变量提升）全部仍超时；诊断卡在 `proc_mux`（17,280 单元） |
| 2026-12-25 | D15 / RiscvTpu 上 FPGA 再试：极限缩小配置、fp 函数桩、MXU fp 桩、`-defer` 四条路全部超时 → 阻塞于 Yosys 0.52 前端（无法 elaborate `tpu_mxu`） |
| 2026-12-25 | **T3b 完整版通过**：emu 的 TPU 设备改由 Verilated `tpu_top` RTL 充当（`tpu_rtl_device.cpp` 桥 + `TPU_EMU_RTL`），寄存器级 + 描述符级 COPY 探针均通过；另输出完整测试验证记录 `docs/phase4/54` |
| 2026-12-25 | **T3a 闭环（描述符级）**：emu 里 TPU 设备跑通 COPY 描述符链 `PASS 0000000A 00000001`；修 AXI4TPU sub-beat 偏移、goldenmem 读、PMEM_BASE 索引、`ref_memcpy` 同步参考、门铃后 `fence`；证据 `docs/phase4/52` |
| 2026-12-23 | 未闭环项清单（`ar/37`，9 项）+ 推进：NEMU 启用 `CONFIG_TPU_DEV=y` 构建成功（`tpu.c`/`tpu_ref_model.c` 链接）；D15 装 sv2v v0.0.12、RiscvTpu RTL 转换成功、`tpu_csr` 综合 4022 单元（`RiscvTpu/scripts/synth.sh`）；MXU 在 Yosys 里过慢仍开着 |
| 2026-12-23 | **`al_fpga` 再次合入 `main`**（merge `512e5cc`）：Phase B 可视化逐条 trace 直播、A+ 控制台 / C MLP / B 迷你核 全部上板通过、SPI Flash 常驻（Puya P25Q16H，上电自动运行，与 JTAG 版逐字节一致）；证据 `docs/phase4/26..48` |
| 2026-12-23 | 安路 FPGA 上板：**Phase A 通过**（串口 `VDOT 24/24 OK` + RGB 白灯，TD 1864 LUT 9.5%）；审视修了两个极性错误（KEY1 低有效 `reset_n`、RGB 共阳低电平点亮）；**A+** 交互式串口控制台（`V m vs1 vs2` → `R vd OK/IL`，实物 24/24 PASS）；**C** 2 层 MLP 推理上板（76 B 与黄金模型逐位一致）；**B** 迷你 RISC-V 核上板（`00000198 FFFFFFEC 00000003 / OK`，修复 TD RAM 推断爆炸：DATA_WORDS 256→16）；**SPI Flash 常驻**（`flash_td.tcl`，断电重上电自动运行） |
| 2026-12-22 | 拉 `al_fpga` 分支做安路低端 FPGA 实物验证（T3.43）：可行性分析 `docs/fpga_anlogic.md`（EG4S20 选型/资源/工具链/LLM 规模）、板卡 PotatoPie V4.3（EG4S20NG88）适配、`fpga/anlogic/` 工程（VDot+ROM+UART 自检、TD 工程/下载/抓串口脚本） |
| 2026-12-22 | VDot 形式化验证（T3.42）：新增 `formal/vdot_formal.v`（组合参考模型 + 3 拍对齐 + 性质 p1..p7）与 `scripts/formal_vdot.sh`；Yosys 0.52 `sat -seq 4 -tempinduct -set-init-zero` 在 induction length 3 证明成功（无界，覆盖所有输入/所有时刻）；变异测试改错参考模型 12 s 报 FAIL（非空真）；文档 `docs/formal_vdot.md` + README 三处同步；日志 `docs/phase4/10_formal_vdot.log` |
| 2026-12-22 | 打 tag **v2.1.0**（annotated，指向 `3c0e145`）：自 v2.0.0 起的增量 = vdotlang Python 层（四后端、运行期循环、动态形状、quantize 降级、批量回读、tile 级 SPMD）；README §版本锁定 同步 |
| 2026-12-22 | 整理全量测试报告 `ar/33_详细测试报告_全量用例.md`：24 个套件（单元 3047、协同 3032、FU difftest 48×2、压力 1,050,000、spike 3032、GNU as、LLVM/Clang 五项、vdotlang 28 + tpu 7、算子库 50、emu 9、RiscvTpu 87 + 14 + 7、CI 3 job），逐项用例清单 + 失败修复记录 + 诚实边界 + 复跑入口 |
| 2026-12-22 | vdotlang P3-1 落地（T3.41）：新增 `vdotlang/tpu.py`（tile 级 SPMD：`@tl.kernel(S)`、`program_id`/`num_programs`、`all_gather`/`all_reduce`、`dot`/int8 精确整数矩阵乘、`load`/`store`）；S 个 slice 用线程 + `threading.Barrier`；`tests/test_vdotlang_tpu.py` 7/7 PASS（含与 `RiscvTpu/tests/ref_tpu.py` `group_sum` 的整数契约交叉验证）；`scripts/vdotlang_check.sh` 增 tpu 项；文档 `docs/vdotlang.md` §9、README、PROGRESS 同步；过程 `ar/32` |
| 2026-12-21 | vdotlang P3-2 落地（T3.40）：新增 `vdotlang/llvm.py`（IR → LLVM IR：`<vscale x 8 x i8>`、`llvm.riscv.vdot*` intrinsic、alloca 标量、br 循环、noinline vtype 包装）；`backend="llvm"` 接 llc→as→ld→spike，harness 复用汇编后端并加栈；测试 25→28 项（spike 28/28、ref 27/27、llvm 27/27）；`scripts/vdotlang_check.sh` 三后端；文档 `docs/vdotlang.md` §5.1–5.3/§7/§8 与 README、PROGRESS 同步；过程 `ar/31` |
| 2026-12-21 | vdotlang P2-3 落地（T3.39）：`ol.range` 支持运行期边界（Scalar，动态形状）；IR `loop.imm` 可为 Scalar，活跃期把边界保到 loop 结束，生成 `blt cnt, bound, L`；解释器按运行期值迭代，`stats` 记 `dynamic_loops`；测试 23→25 项全 PASS；文档同步 |
| 2026-12-21 | vdotlang P2-1/P2-2 落地（T3.38）：新增 float32 Buffer / `FVec` / `vle32.v` 与 `ol.quantize` 的 RVV FP 降级（`vfdiv.vf`→`vfcvt.rtz.x.f.v`→`vnclip.wx`×2，语义 clip(trunc(x/scale))）；spike 结果回读从逐字符 HTIF bcd 改为 HTIF syscall 64（write）整行输出（`hexbuf` + `htif_syscall` 块，N 元素 buffer 从 N×9 次往返降到 1 次）；测试 20→23 项全 PASS；文档 `docs/vdotlang.md` §3.2/3.8/5/7/8、README、PROGRESS 同步；过程 `ar/30` |
| 2026-12-21 | vdotlang P1 落地（T3.37）：`ol.range` 运行期循环（IR loop 体、活跃期摊平、汇编 addi/blt）+ `ol.local`（钉住寄存器的循环携带标量）；`backend="nemu"`（UART MMIO 输出 + nemu_trap，objcopy 平面镜像）+ `Result.stats` 动态指令计数 + `asm_insns`；tile 级 `ol.matvec`/`ol.gemv`/`ol.matvec_i4`/`ol.matvec_ternary`；测试 12→20 项全 PASS；文档 `docs/vdotlang.md` §3.5/3.7/5/7/8 与 README 同步；计划 `ar/28`、过程 `ar/29` |
| 2026-12-21 | Python 层 vdotlang 落地（T3.36）：新增 `vdotlang/` 包（`ir.py` 值/IR/Builder、`language.py` `@ol.jit` + load/store/vdot/vdot4x2/vtdot/relu/sum、`compiler.py` IR→RISC-V 汇编含活跃期寄存器回收、`runtime.py` numpy 参考解释器 + spike 执行 + HTIF 十六进制读回）、`vdotlang/kernels/{gemv,mlp,lib}.py`；`tests/test_vdotlang.py` 12/12 PASS（spike 与 ref 两后端），`scripts/vdotlang_check.sh` 日志 `docs/phase3/18_vdotlang.log`；文档 `docs/vdotlang.md` + README 三处同步；过程记录 `ar/27_Python层vdotlang过程记录.md` |
| 2026-12-16 | 打基线 tag **v2.0.0**（annotated，指向 `1c93cf2`）：覆盖 vdot 三模式 + 香山集成 + 工具链四份补丁 + RiscvTpu V1/V1.5/V2.0 + VDOT-LLM；README §版本锁定 增加基线 tag 说明 |
| 2026-12-16 | README 审视补齐（工具链维度）：阅读路径新增「工具链与上游生态」、项目状态新增工具链行、验证表扩 LLVM/Clang 回归行并把压力口径由 768 条更新为 1,050,000 条、当前环境补 LLVM/Clang/spike/binutils/OpenSTA 五行、仓库结构补 include/lib/bench/examples/tests/llvm/tests/spike/tests/difftest/tests/phase1 与四份新补丁、方案与交付文档补 toolchain.md 与答辩问答准备、复现新增「工具链」小节（8 条命令）、版本锁定补 LLVM/spike/binutils/dtc/OpenSTA 版本、并注明 ar/ 等本地目录在 GitHub 上不可访问 |
| 2026-12-16 | Clang RVV builtin 落地（T3.35）：`clang/include/clang/Basic/riscv_vector.td` 新增三条 `RVVBuiltin`（`RequiredFeatures=["xcievdot"]`、无 mask、无 vl、返回 `vint32m1_t`）；重建 clang（`cmake -DLLVM_ENABLE_PROJECTS=clang -DCLANG_ENABLE_CIR=OFF`，约 1.5 h）；`scripts/clang_vdot_builtin_check.sh` 三项全 PASS（正例/门控负例/clang→as→spike 端到端 0x78），日志 `docs/phase3/17_clang_vdot_builtin.log`；LLVM intrinsic 结果类型由 `nxv8i8` 改为 `vint32m1`（`nxv2i32`），`patches/llvm-riscv-vdot.patch` 重生成（87 行）；新增 `patches/clang-riscv-vdot.patch`（1 文件 +19 行）；内部资料 `ar/25_上游提交材料.md` 与 `ar/upstream_bundle/` |
| 2026-12-14 | 修复 INT8 累加截断缺陷（香山 `VDotUnit.scala` 原用 `reduce(_ + _)` 推断 16 bit，使 `(-128)×8·(-128)×8=131072` 截为 0），改 20-bit `toWidth` 折叠并同步 `patches/xiangshan-vdot.patch`（5 文件 +168/−7）；重生成 RTL（`VDotUnit.sv` 中 `_sum8_T_50` 为 20 bit）+ 重建 emu（`EXIT=0`）；UART 基址参数化（`mini_asm.set_addr`），修复 NEMU `0x310b0000` 与香山 `0x40600004` 镜像不兼容；系统级 emu 全绿：定向 7/7、非法 5/5、**INT4/三值双结果 DUAL fails=00000000（B6 关闭）**、4 个 perf `OK`；程序级 FU difftest（`tests/difftest/fu/`，D3/T1b）默认 3 配置 × 16 用例三层对拍 PASS；`int8:4` 背靠背写回竞争与 64 用例长循环错位两个香山集成边界如实记录；README 加主线/扩展阅读路径 + 数值口径卡，新增 `docs/submission/答辩问答准备.md`（15 题）；M5 技术侧 100%（PR 按用户要求暂不提交） |
| 2026-11-30 | 关闭 B4 面积部分：接入浙江创新 `icsprout55-pdk`（ICS55 v2，9T SVT，TT 1.2V/25°C NLDM），用 Yosys 0.52 + ABC 对三模式 `VDot.v` 做标准单元映射，得 **15,653.52 µm² / 4,936 单元 / 358 FF（≈10.87k GE）**，时序单元占 16.47%；映射后门级网表跑完整向量集 **3047/3047 PASS**，与 RTL 输出逐项一致（21,588 cycles）；新增 `scripts/synth_pdk55.sh`、`docs/phase4/07_yosys_synth_pdk55.log`；`release_report.md` 新增 §3.4 并更新 B4/B5、README、PROGRESS、phase2/3 文档与答辩 PPT 面积口径 |
| 2026-11-08 | 三模式差异化落地（T2.7/T3.12/T4.8）：新增 `vdot4x2.vv`（INT4 打包、双结果双累加流）与 `vtdot.vv`（BitNet b1.58 三值、无乘法器、双结果）；RTL/Chisel/Python/C/NEMU/香山译码与 `VDotUnit` 全系列同步；单元回归 3047/3047、覆盖率 55/55、NEMU 3032 用例/4551 字 0 fail、Chisel 3047/3047、香山 Scala 编译 573 任务 0 error；`design.md` 升至 v1.3（新增 §3 BitNet 融合章与 §3.7–§3.9 融合评审：量化前端边界、1.58-bit 打包密度取舍、理念映射矩阵）、`test_report.md` v1.3、`perf_analysis.md` 新增 §6.5、`release_report.md`/README 同步三模式口径；`patches/nemu-vdot.patch` 170 行、`patches/xiangshan-vdot.patch` 5 文件 +157/−7；提交包技术文档/证明材料/源码快照 PDF 与 zip 全部按三模式重生成 |
| 2026-11-06 | 阶段二新增 2-7「香山集成补丁与脚本」步骤（`apply_xiangshan_patch.sh check` + 补丁 numstat），步骤增至 26 个、截图 54 张；四阶段全部生成中文解说字幕版（`*_narrated.mp4` + `.srt`，AAC 音轨、硬字幕落底部黑边），统一由 `scripts/make_stage_narration.py` 生成；提交包视频位换为四段解说版并移除原版，索引见 `doc/operation_record/README.md` |
| 2026-11-04 | 操作留痕产物入库：新增 `doc/operation_record/`，按官方 1.1/1.2/1.3、2.1/2.2/2.3、3.1.1/3.1.2/3.2/3.3 拆为 25 个步骤，生成 50 张命令/结果截图 + 2 张 GTKWave 波形实景、4 段 MP4 录屏（1920×1080@30fps）与各阶段 `transcript.txt`；长耗时步骤回放已捕获日志并在画面标注；阶段一 1-7 用 GTKWave 打开 vadd VCD 并在录屏展示；索引见 `doc/operation_record/README.md`，`ipd/04` 视频提交行改为指向该索引 |
| 2026-11-04 | 性能数据 3 次重复测量（G5 关闭）：四个内核各独立跑 3 次（NITER=2000），cycleCnt 中位数 empty 11,108 / vdot 12,123 / rvv 23,109 / scalar 21,022，极差全为 0（0.00%，判据 <5%），12/12 次 `PERF result=OK` 且 `HIT GOOD TRAP`；新增 `docs/phase3/05_perf_repeat.log`，同步 `ipd/04` 勾选与 `perf_analysis.md` §6.1/§6.3 重复测量表；新增阶段三最终总结报告 `docs/phase3/final_report.md` |
| 2026-11-10 | 关闭 B5：本机安装 yosys 0.52-2（`yosys` + `yosys-abc` deb 包解包到 `.tools/yosys`，不写系统目录），对三模式 `VDot.v` 实跑 generic 综合得 **7427 单元 / 356 FF / 最长 R2R 25 级**，并复核 INT8 单模式为 4187 单元 / 172 FF / 25 级（历史 4186，差 1 个 OR 属等价）；新增 `docs/phase4/06_yosys_synth_3mode.log`、`05_yosys_synth_int8_recheck.log`；`release_report.md` §3 重写为三模式口径（含 +3240 单元/+77.4%、≈10.1k–15.8k GE、关键路径不变），README 环境表与综合行、PROGRESS T4.2/T4.3/M5/B4 同步 |
| 2026-11-09 | 三模式与 BitNet 融合全系列同步并推送 GitHub（`7c5adeb`，101 文件 +19358/−7151）：`design.md` 新增 §3.7–§3.9（量化前端边界、1.58-bit 打包密度取舍、理念映射矩阵），`vdot4x2.vv`/`vtdot.vv` RTL、Chisel、NEMU、香山译码与 `VDotUnit` 全链路同步；提交材料 PDF 与 zip 按 v1.3 重生成 |
| 2026-11-03 | 香山内集成闭环（T3.8/T3.10/T3.11，关闭 B2/B3）：`vdot` 接入 VFEX0 并在昆明湖 V2 上重生成 RTL、重建 emu；修复两个集成缺陷（D-07 `vl==0` 屏蔽写回导致架构 vd 变随机值；D-08 `VlData` 仅 8 bit 使 SEW/LMUL/vill 检查被优化掉）；定向 7/7 difftest 0 mismatch、非法 5/5、性能四内核全绿；实测加速比 9.8×（对标量，8-lane 公平）/11.8×（对 RVV 基线，16-lane，属上界）；新增 `docs/phase2/logs/xs_emu_*.log`、`tests/phase2/xs_emu/{vdot_directed,vdot_illegal,vdot_perf}.S`、`build.sh`、`run_emu.sh`；`test_report.md` §7/§8/§10、`perf_analysis.md` §6、`patches/xiangshan-vdot-integration.md` §5/§8/§10 同步 |
| 2026-11-02 | 阶段二收口（T2.4–T2.6）：修复 `in_sew` 2 bit 截断保留编码缺陷（改 3 bit，新增 TC-E05）；测试台新增复位空闲、逐 lane 8/8、`vstart` 重放 3/3 自检，`total_cycles` 更新为 10220；接入 Verilator 行覆盖率（36/36 = 100%）；Chisel 版编译通过并生成 `rtl/chisel/VDotCore.sv`，经 `VDotWrap.v` 完成 1518/1518 等价回归；新增 `scripts/run_chisel_equiv.sh`，`scripts/run_all.sh` 扩为 7 步；`design.md`/`test_report.md` 升至 v1.2，README/`ipd/04`/集成说明/`env.md` 同步 Chisel 状态 |
| 2026-11-01 | 阶段一闭环（T3.9 / M1）：`.tools/` 手工等价部署（Temurin 21.0.13、mill 0.12.3、xPack GCC 15.2.0、Verilator 5.034），构建香山 `16ae9dd` 的 emu（`EXIT=0`，约 54 min）；hello 输出 `hello xiangshan, I am qxriscv, IP address: 192.168.0.168`，vadd 波形（8200–8360）采集并出图；新增 `docs/phase1/logs/01–04`、`docs/phase1/wave/vadd_pipeline_wave.png`、`docs/phase1/vadd_wave.md`、`scripts/plot_phase1_wave.py`；`docs/phase1/env.md` 重写为"当前可用环境 + 旧机历史"；1.1–1.3 与 T3.9 标完成，B1 关闭 |
| 2026-11-01 | 环境迁移收口：文档内旧路径 `/mnt/hdata/qxriscv/cieriscv` 全部更新为 `/home/dbqxxs/xsriscv/cieriscv`；`docs/phase1/env.md` 重写为"当前环境基线 + 旧环境历史（已失效）"两段式；README/PROGRESS 当时记录 `xs-env`/香山源码/RISC-V 工具链缺失、阶段一阻塞（该状态已于同日随后闭环，见上一行）；`scripts/build_sim.sh` 增加陈旧构建目录自动清理；全链路复跑 `ALL : PASS` |
| 2026-10-28 | 阶段四文档一致性收口（T4.7）：`docs/phase2/design.md` v1.1 对齐清理后的 RTL 行号/信号与综合结果；`docs/phase3/perf_analysis.md` §5 面积改为 generic 综合口径；`docs/phase2/test_report.md` U-05 与 `ipd/01` Q5 标注"部分关闭"；`scripts/run_all.sh` 6 步一键回归本机全绿 |
| 2026-10-28 | 阶段四完成（T4.1–T4.5）：RTL 死逻辑清理（`sum_c` 加法树、`s1_valid`/`s2_valid`）+ 严格 lint 告警 4→0；yosys generic 综合 4186 单元 / 172 FF / 最长 R2R 路径 25 级，估算 ≈5.3k–8.4k GE；补加速模型（延迟 12→3 cycle，4.0×；吞吐 6.0×）；清理后全量回归 1518/1518、1513/1513 0 mismatch、基线 6.0× 全绿；B4 部分关闭，报告 `docs/phase4/release_report.md` |
| 2026-10-27 | 阶段三文档一致性收口：README 阶段三状态/证据链/仓库结构/复现命令/版本锁定（NEMU `a683e0b`）同步；`vdot` 编码由 `funct6=100000`（建议值）定值为 `111111`，回写至 `ipd/01` §2.2、`docs/phase2/design.md` §2.1、`patches/xiangshan-vdot-integration.md` I1，O2 关闭 |
| 2026-10-27 | 阶段三 T3.1–T3.7 全部完成：NEMU `vdot` 实现 + 协同仿真 1513/1513（RTL↔NEMU 0 mismatch）+ RVV 组合基线跑通（6→1 数据通路指令）+ 单元级实测 3 cycle/1.0 inst/cycle；M4 关闭，报告 `docs/phase3/cosim_report.md` |
| 2026-10-27 | 建立本表；阶段二（M2）标记完成，证据为 1518/1518 PASS + 3 cycle/1 inst/cycle；启动阶段三（M4/M5） |

