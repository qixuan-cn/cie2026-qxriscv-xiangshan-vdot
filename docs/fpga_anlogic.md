# 安路（Anlogic）低端 FPGA 实物验证：可行性分析与工程

> 分支：`al_fpga`（从 `main` 的 `ff3bc2a` 拉出，2026-12-22）。
> 器件参数来源：安路科技官网选型表（`anlogic.com/product/fpga/saleagle`，2026-12-22 抓取）。
> 资源数字来源：Yosys 0.52 `synth_anlogic`（本机实跑，日志 `docs/phase4/11_anlogic_synth.log`）。

## 1. 结论

**可行（科学），但必须按器件规模裁剪**：

| 目标 | 结论 | 依据 |
|---|---|---|
| **VDot FU 独立实物验证** | ✅ **可行** | 全顶层 ≈ 4.0K LUT4 / 781 FF / 8 DSP，占 EG4S20 的 20% / 4% / 28% |
| **精简版 RiscvTpu tile 引擎** | ⚠️ 可行但需裁剪 | MXU 8 列 → 128 MAC 需 128 DSP（EG4S20 只有 29）；TMEM+ACT 1536 Kbit > eRAM 1088 Kbit |
| **完整 RiscvTpu V1 / V1.5 / V2** | ❌ 不可行 | DSP / eRAM / IO 都不够，V1.5 的 DMA/L2/PCIe 外壳更大 |
| **LLM：Qwen2.5-0.5B** | ❌ 不可行 | 权重 943 MiB；低端 FPGA 无外部 DDR，片上 eRAM 1 Mbit、内置 SDRAM 8 MB |
| **LLM：≤8 MB 权重的小模型** | ✅ 可行（基础演示） | EG4S20CG324 内置 2M×32 SDRAM（8 MB）或 SPI Flash 存权重 |

## 2. 候选器件（安路官网选型表）

| 器件 | LUT4 | DFF | eRAM 总量 | M18×18 DSP | 内置 SDRAM | 用户 IO | 封装 |
|---|---|---|---|---|---|---|---|
| **EG4S20CG324** | 19,600 | 19,600 | 1088 Kbit | 29 | **2M×32（8 MB）** | 215 | LFBGA324 |
| EG4S20BG256B | 19,600 | 19,600 | 1088 Kbit | 29 | — | 193 | LFBGA256 |
| EG4X15BG256 | 14,720 | 14,720 | 724 Kbit | 24 | — | 193 | LFBGA256 |
| EG4X20LG144 | 19,600 | 19,600 | 1088 Kbit | 29 | — | 107 | LQFP144 |

EAGLE 4（“猎鹰”）系列；另有更低端的 ELF（SALELF 2/3/5：1.5K–16K LUT，内置 4–16 Mb Flash，部分内置 64 Mb PSRAM）与 AL3（8.6K LUT）。

### PotatoPie V4.3 板卡（EG4S20NG88，QFN88）—— 板卡资料实测

| 项 | 值 | 依据 |
|---|---|---|
| 器件 | **EG4S20NG88**（QFN88） | 工程 `.al` 文件 |
| 逻辑 | 19,600 LUT4 / 19,600 REG / 64 BRAM9K / 29 DSP | 公开 TD 报告（VF-E20NG88） |
| 时钟 | **10 MHz**，引脚 **P11**（`clkin`/`clk_ref`，周期 100 ns） | 例程 `test.sdc`、`potatoPieV4.adc` |
| 复位按键 | **KEY1 = P83**（`rstn`） | `potatoPieV4.adc` |
| 串口 | **CH340 USB-UART**：TX=P3、RX=P2（`uart1_tx`/`uart1_rx`） | `potatoPieV4.adc`、`USB转串口驱动` |
| LED | **RGB 单灯**：R=P67、G=P68、B=P8 | `test.adc` |
| SDRAM | **合封 EM638325：2M×32 = 8 MB**（64 Mbit，4 bank） | `规格书/EG4S20合封SDRAM的资料 EM638325_Rev-3.2.pdf` |
| SPI Flash | 时钟 P82、片选 P69、MISO P80、MOSI P81 | `potatoPieV4.adc` |
| JTAG | TCK P4、TDI P5、TDO P10、TMS P12 | `potatoPieV4.adc` |
| 其他 | GPIO_A[0..7] = P66/P87/P67/P13/P14/P16/P39/P38；I2C P57/P62 | `potatoPieV4.adc` |
| 例程 | LED/按键/蜂鸣器/OLED/SPI LCD/七段数码管/UART 回环/SDRAM/HDMI/LVDS/OV5640/... + **RISC-V（VexRiscv）例程** | `实验教程例程源码/` |

**结论：EG4S20NG88 可以跑本分支的 Phase A**（顶层 ≈ 3.3K LUT4 / 781 FF / 8 DSP，占 17% / 4% / 28%）。
只做 VDot 自检时不需要 SDRAM；Phase C 的小模型 LLM 才需要。

> **推荐器件**：`EG4S20CG324`（唯一内置 SDRAM 的型号，做 LLM 小模型演示时需要它）。
> 如果只做 VDot FU 验证，`EG4X15BG256` 也够。

## 3. 资源测算（Yosys `synth_anlogic` 实跑）

| 设计 | LUT 单元（AL_MAP_LUT1–6） | ≈ LUT4 等效 | 加法器 | FF（AL_MAP_SEQ） | DSP |
|---|---|---|---|---|---|
| `VDot` 模块 | 2257 | ≈ 3.75K | 486 | 356 | 8（TD 映射） |
| `vdot_anlogic_top`（VDot + ROM + UART + FSM） | 2449 | ≈ 3.3K | 738 | 781 | 8 |

对照 EG4S20（19,600 LUT4 / 19,600 DFF / 29 DSP）：**LUT ≈ 20%、FF ≈ 4%、DSP ≈ 28%**，余量充足。
（LUT4 等效按 LUT1–4 = 1、LUT5 = 2、LUT6 = 4 估算；Yosys 不做 DSP 推断，乘法器落在 LUT/加法器上，
TD 会映射到 M18×18。）

### RiscvTpu V1 为什么放不下（要裁多少）

| 资源 | V1 需求 | EG4S20 | 结论 |
|---|---|---|---|
| DSP | MXU MCOLS=8 × GROUP=16 = **128 个 8×8 MAC** | 29 | 需把 MCOLS 降到 1–2（16–32 MAC） |
| eRAM | TMEM 16384×32b = 512 Kbit + ACT 2048×64B = 1024 Kbit = **1536 Kbit** | 1088 Kbit | TMEM 缩到 4096 words、ACT 缩到 8 blocks |
| IO | V1.5 的 AXI/DMA/PCIe 外壳 | 215 | 低端只做 UART/SPI 简口 |

## 4. 工具链

| 环节 | 工具 | 状态 |
|---|---|---|
| 综合 | Yosys 0.52 `synth_anlogic` | ✅ 本机已跑通（VDot 与顶层） |
| 布局布线 + 比特流 | 安路 TD（TangDynasty，厂商 EDA） | ⚠️ 本机未安装，需用户装（Windows/Linux 版） |
| 仿真 | Verilator 5.034 | ✅ 自检平台已跑通（UART 打印 `VDOT 24/24 OK`） |
| 下载 | TD Programmer / 板载 USB-JTAG | — |

**已知限制**：Yosys 的 SystemVerilog 前端**不能**解析 RiscvTpu 的 RTL
（`return` 式 function、`4'(...)` 等，见 `RiscvTpu/docs/06` D15）→ 上 FPGA 前需要
`sv2v` 或手工改成 Verilog-2001。

## 5. 本轮已落地（`al_fpga` 分支）

```
fpga/anlogic/
├── gen_rom.py            测试向量生成（黄金模型 tests/ref_vdot.py）
├── vdot_rom.v            24 条向量 ROM（生成物）
├── uart_tx.v             8N1 UART 发送器
├── vdot_anlogic_top.v    顶层：VDot + ROM + UART + 自检 FSM
├── tb_vdot_anlogic.v     Verilator 自检（收 UART，期望 "VDOT 24/24 OK"）
├── synth_anlogic.ys      Yosys 综合脚本（JSON/EDIF + 资源报告）
└── vdot_anlogic.adc      管脚约束模板
```

顶层行为：复位后逐条发 24 条向量（三模式 + 边界），等 3 拍取 `out_vd` 与 ROM 期望值比较，
统计通过数，UART 输出 `VDOT <pass>/24 OK|NG`，LED[3:0] = 通过数低 4 位，`done` 拉高。

## 6. 复跑

```bash
# 1) 生成 ROM（黄金模型）
python3 fpga/anlogic/gen_rom.py
# 2) Verilator 自检
.tools/verilator/bin/verilator --binary --timing -Wno-fatal \
    --top-module tb_vdot_anlogic --Mdir build/anlogic_tb -o Vtb \
    fpga/anlogic/tb_vdot_anlogic.v fpga/anlogic/vdot_anlogic_top.v \
    fpga/anlogic/uart_tx.v fpga/anlogic/vdot_rom.v rtl/verilog/VDot.v
./build/anlogic_tb/Vtb        # -> VDOT 24/24 OK
# 3) 安路综合（Yosys）
cd fpga/anlogic && ../../.tools/yosys/usr/bin/yosys -s synth_anlogic.ys
```

日志：`docs/phase4/11_anlogic_synth.log`（综合）、`docs/phase4/12_anlogic_tb.log`（仿真）。

## 7. 后续路线（`al_fpga` 分支）

| 阶段 | 内容 | 状态 |
|---|---|---|
| **A** | VDot FU 独立实物验证（UART 自检） | ✅ 综合 + 仿真通过，等上板 |
| **B** | 精简 RiscvTpu tile 引擎（MCOLS=2、TMEM 4K、ACT 8 blocks） | ⏳ 需先转 Verilog-2001 |
| **C** | 小模型 LLM 演示（≤8 MB 权重，SDRAM/SPI Flash 存权重，vdot GEMV） | ⏳ |

**吞吐粗估（EG4S20，50 MHz）**：VDot INT8 = 8 MAC/cycle → 400 MMAC/s；
1M 参数模型每 token 1M MAC → 约 2.5 ms/token（算力侧）；
权重带宽（8 MB SDRAM 约 100–400 MB/s）→ 1 MB 权重/token 约 2.5–10 ms/token；
即 **几十到几百 token/s** 量级（仅量级估算，未实测）。

## 7.5 板级映射（PotatoPie V4.3，已填好）

| 设计端口 | 板卡引脚 | 说明 |
|---|---|---|
| `clk` | **P11** | 10 MHz 晶振；`DIV = 87`（10e6/115200，误差 0.23%） |
| `reset` | **P83**（KEY1） | 低有效按键；顶层另有上电自动复位，可不接 |
| `uart_tx` | **P3** | CH340 → USB 虚拟串口，115200 8N1 |
| `led_rgb[0..2]` | **P67 / P68 / P8** | R / G / B：蓝=运行中，白=通过，红=失败 |
| `done` | **P66** | GPIO_A[0] 排针 |

约束文件：`fpga/anlogic/vdot_anlogic.adc`（管脚）+ `fpga/anlogic/vdot_anlogic.sdc`（时钟）。
只需 7 个引脚。

## 8. 诚实边界

- **尚未上板**：本机没有安路板卡、未装 TD，目前只做到「综合 + Verilator 仿真通过」。
- 资源数字是 Yosys 估算（不含 TD 的优化/打包），最终以 TD 报告为准。
- 器件参数来自安路官网选型表（2026-12-22 抓取），以官方最新手册为准。
- LLM 只有 ≤8 MB 权重的小模型可行；Qwen2.5-0.5B 不行。
- 吞吐是量级估算，不是实测。
