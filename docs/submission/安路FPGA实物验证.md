# 安路（Anlogic）低端 FPGA 实物验证：可行性分析与工程

> 提交版：2026-12-26。对应整体设计中的“FPGA 原型与实物验证”环节。

> 分支：`al_fpga`（从 `main` 的 `ff3bc2a` 拉出，2026-12-22）。
> 器件参数来源：安路科技官网选型表（`anlogic.com/product/fpga/saleagle`，2026-12-22 抓取）。
> 资源数字来源：Yosys 0.52 `synth_anlogic`（本机实跑，日志 `docs/phase4/11_anlogic_synth.log`）。
> **TD 实测来源：本机 TD 5.6.4_Release_97.693 全流程实跑（2026-12-23），
> 日志 `docs/phase4/13_td_56_flow.log`、面积 `14_td_56_phy_area.rpt`、时序 `15_td_56_phy_timing.tsm`。**
> **上板实测来源：PotatoPie V4.3 实物（2026-12-23），AL-Link JTAG 下载 + CH340 串口抓取，
> 证据 `docs/phase4/16_board_bringup.log`（白灯 + `VDOT 24/24 OK`）。**

## 1. 结论

**可行（科学），但必须按器件规模裁剪**：

| 目标 | 结论 | 依据 |
|---|---|---|
| **VDot FU 独立实物验证** | ✓ **已上板通过（24/24）** | 初版 1121 LUT / 可视化版 1864 LUT，13 DSP；实物白灯 + 串口逐条 24/24 PASS（§7.7） |
| **精简版 RiscvTpu tile 引擎** | 注意 可行但需裁剪 | MXU 8 列 → 128 MAC 需 128 DSP（EG4S20 只有 29）；TMEM+ACT 1536 Kbit > eRAM 1088 Kbit |
| **完整 RiscvTpu V1 / V1.5 / V2** | × 不可行 | DSP / eRAM / IO 都不够，V1.5 的 DMA/L2/PCIe 外壳更大 |
| **LLM：Qwen2.5-0.5B** | × 不可行 | 权重 943 MiB；低端 FPGA 无外部 DDR，片上 eRAM 1 Mbit、内置 SDRAM 8 MB |
| **LLM：≤8 MB 权重的小模型** | ✓ 可行，**2 层 int8 MLP 已上板通过**（2026-12-23） | EG4S20CG324 内置 2M×32 SDRAM（8 MB）或 SPI Flash 存权重；MLP 权重在 ROM，TD 1912 LUT（§7.12） |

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

**结论：EG4S20NG88 可以跑本分支的 Phase A**（Yosys 估算 ≈ 3.3K LUT4 / 781 FF / 8 DSP；
**TD 5.6.4 实测仅 1121 LUT / 594 FF / 13 DSP，见 §7.6**）。
只做 VDot 自检时不需要 SDRAM；Phase C 的小模型 LLM 才需要。

> 注：表中 JTAG 管脚（P4/P5/P10/P12）来自板卡例程 ADC 注释；TD 5.6.4 器件表里
> QFN88 的 JTAG 专用脚是 TDI/TMS/TCK/TDO = P25/P22/P26/P21。本工程 ADC 未约束 JTAG，
> 下载走 TD Programmer 默认 JTAG 即可，不受影响。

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
| 综合 | Yosys 0.52 `synth_anlogic` | ✓ 本机已跑通（VDot 与顶层） |
| 布局布线 + 比特流 | 安路 TD（TangDynasty，厂商 EDA） | ✓ **本机 TD 5.6.4 已跑通全流程**（综合→P&R→时序→比特流，见 §7.6） |
| 仿真 | Verilator 5.034 | ✓ 自检平台已跑通（UART 打印 `VDOT 24/24 OK`） |
| 下载 | TD Programmer / 板载 USB-JTAG | ✓ **AL-Link JTAG 已下载实物**（`download_td.tcl`）；✓ **SPI Flash 常驻已烧**（`flash_td.tcl`：PROGRAM_SPI + verify_spi 回读校验，上电自动运行，§7.11） |

**已知限制**：Yosys 的 SystemVerilog 前端**不能**解析 RiscvTpu 的 RTL
（`return` 式 function、`4'(...)` 等，见 `RiscvTpu/docs/06` D15）→ 上 FPGA 前需要
`sv2v` 或手工改成 Verilog-2001。

## 5. 本轮已落地（`al_fpga` 分支）

```
fpga/anlogic/
├── gen_rom.py            测试向量生成（黄金模型 tests/ref_vdot.py）
├── vdot_rom.v            24 条向量 ROM（生成物）
├── uart_tx.v / uart_rx.v 8N1 UART 发送/接收器
├── vdot_anlogic_top.v    Phase A 顶层：VDot + ROM + UART + 可视化自检 FSM
├── tb_vdot_anlogic.v     Verilator 自检（期望 "VDOT 24/24 OK"）
├── vdot_console_top.v    A+ 交互控制台（V/H 命令 → R vd OK/IL）
├── tb_vdot_console.v / console_send.py   控制台仿真自检 / 主机侧发命令+--demo
├── vdot_core.v           Phase B 迷你 RISC-V 核（RV32I 子集 + vdot 三指令 + vle8/vse8）
├── vdot_soc_top.v        Phase B 顶层（POR + 核 + 退休 trace FSM + 64B FIFO + UART + LED）
├── vdot_core_prog.S / build_core_prog.py / vdot_prog_rom.v   汇编程序→ROM
├── tb_vdot_core.v        Phase B 仿真自检（273 条 trace + 结果块）
├── gen_mlp_rom.py / mlp_rom.v / vdot_mlp_top.v / tb_vdot_mlp.v   Phase C MLP
├── synth_anlogic.ys      Yosys 综合脚本（JSON/EDIF + 资源报告）
├── vdot_anlogic.adc / vdot_console.adc / *.sdc   管脚/时钟约束
├── gen_td_project.py     生成 TD 工程副本（--variant vdot|core|console|mlp）
├── build_td.tcl          TD 全流程脚本（综合→P&R→比特流，TD 5.6.4 实测）
├── download_td.tcl       JTAG 下载（易失）
├── flash_td.tcl          SPI Flash 常驻烧录 + 回读校验（掉电不丢）
├── capture_uart.py       串口实时抓取（占用重试 + 断电自动重连）
└── vdot_td.al / core_td.al / console_td.al / mlp_td.al   TD 工程模板
```

顶层行为：复位后逐条发 24 条向量（三模式 + 边界），等 3 拍取 `out_vd` 与 ROM 期望值比较，
统计通过数，UART 输出 `VDOT <pass>/24 OK|NG`，LED[3:0] = 通过数低 4 位，`done` 拉高。

## 6. 复跑

```bash
# 1) 生成 ROM（黄金模型）
python3 fpga/anlogic/gen_rom.py
# 2) Verilator 自检（Windows 本机：MSYS2 MINGW64 bash，pacman 装 verilator/gcc/make）
#    OPT=-O2 必须：GCC16 -Os 下 std::string 移动构造 C4 符号链接失败（见 fpga/anlogic/README.md §1）
verilator --binary --timing -Wno-fatal -MAKEFLAGS "OPT=-O2" \
    --top-module tb_vdot_anlogic --Mdir build/anlogic_tb -o Vtb \
    fpga/anlogic/tb_vdot_anlogic.v fpga/anlogic/vdot_anlogic_top.v \
    fpga/anlogic/uart_tx.v fpga/anlogic/vdot_rom.v rtl/verilog/VDot.v
./build/anlogic_tb/Vtb        # -> 横幅 + 24 行逐条 PASS + 统计 + VDOT 24/24 OK + TB_PASS
# 3) 安路综合（Yosys）
cd fpga/anlogic && ../../.tools/yosys/usr/bin/yosys -s synth_anlogic.ys
# 4) 安路 TD 全流程（需本机装 TD 5.6；Windows）
python3 fpga/anlogic/gen_td_project.py
cd build/td_anlogic
"C:/Anlogic/TD_5.6.4_Release_97.693/bin/td_commands_prompt.exe" build_td.tcl
# 5) 上板（接好 AL-Link JTAG + 板卡 USB/CH340，板卡上电）
"C:/Anlogic/TD_5.6.4_Release_97.693/bin/td_commands_prompt.exe" download_td.tcl
python capture_uart.py        # -> VDOT 24/24 OK
```

日志：`docs/phase4/11_anlogic_synth.log`（Yosys 综合）、`docs/phase4/12_anlogic_tb.log`（仿真）、
`docs/phase4/13_td_56_flow.log`（TD 全流程）、`14_td_56_phy_area.rpt`（TD 面积）、
`15_td_56_phy_timing.tsm`（TD 时序摘要）、`16_board_bringup.log`（上板下载 + UART 抓取 + LED）、
`17_board_uart_visual.log`（可视化版逐条 UART 全文）、`18_td_visual_flow.log` /
`19_td_visual_phy_area.rpt` / `20_td_visual_phy_timing.tsm`（可视化版 TD 实测）；
`21~24`（MLP / 控制台 Yosys 综合 + 仿真）、`25_anlogic_core_synth.log` /
`26_anlogic_core_tb.log`（Phase B 综合 + 仿真，26 为可视化版 TB_PASS）、`27_td_core_flow.log` /
`28_td_core_phy_area.rpt` / `29_td_core_phy_timing.tsm`（Phase B TD 实测，修复后）、
`30_board_core_uart.log`（Phase B 上板下载 + UART + RAM 推断修复记录）、
`31_board_core_visual_uart.log`（Phase B 可视化版板上 273 条 trace 全文）、
`32~34_td_core_visual_*`（可视化版 TD）、`35~37_td_console_*`（A+ TD）、
`38_board_console_demo.log`（A+ 实物交互 24/24 + 手动命令）、`39~41_td_mlp_*`（C TD）、
`42_board_mlp_uart.log`（C 板上 76 字节与黄金模型一致）、
`43_board_flash_persist.log`（SPI Flash 常驻总述）、`44_td_flash_program.log`（烧录）、
`45_td_flash_verify.log`（回读校验）、`46_td_flash_id_readback.log`（Flash 识别）、
`47_board_flash_boot_uart.log`（Flash 上电自动运行抓取全文）、
`48_board_flash_boot_compare.log`（与 JTAG 版逐字节比对：12436 B 完全一致）。

## 7. 后续路线（`al_fpga` 分支）

| 阶段 | 内容 | 状态 |
|---|---|---|
| **A** | VDot FU 独立实物验证（UART 自检） | ✓ **已上板通过**（白灯 + 串口 `VDOT 24/24 OK`；可视化版逐条 24/24 PASS 实时抓取，2026-12-23） |
| **A+** | 交互式串口调试控制台（终端喂向量调 vdot） | ✓ **已上板通过**（`--demo` 24/24 PASS + H/V 手动命令，§7.9） |
| **B** | 迷你 RISC-V 核 + vdot（取指-译码-执行，可视化 trace 直播） | ✓ **已上板通过 + SPI Flash 常驻**（273 条 trace 直播，上电自动运行，§7.10/7.11） |
| **B′** | 精简 RiscvTpu tile 引擎（MCOLS=2、TMEM 4K、ACT 8 blocks） | 待 需先转 Verilog-2001 |
| **C** | 小模型 MLP 推理（2 层 int8，vdot 驱动） | ✓ **已上板通过**（8 输出与黄金模型逐位一致，§7.12） |
| **C′** | 更大权重（≤8 MB，合封 SDRAM/SPI Flash，vdot GEMV） | 待 |

**吞吐粗估（EG4S20，50 MHz）**：VDot INT8 = 8 MAC/cycle → 400 MMAC/s；
1M 参数模型每 token 1M MAC → 约 2.5 ms/token（算力侧）；
权重带宽（8 MB SDRAM 约 100–400 MB/s）→ 1 MB 权重/token 约 2.5–10 ms/token；
即 **几十到几百 token/s** 量级（仅量级估算，未实测）。

## 7.5 板级映射（PotatoPie V4.3，已填好）

| 设计端口 | 板卡引脚 | 说明 |
|---|---|---|
| `clk` | **P11** | 10 MHz 晶振；`DIV = 87`（10e6/115200，误差 0.23%） |
| `reset_n` | **P83**（KEY1） | **低有效**（SW1→GND + 上拉，按下=0）；顶层另有上电自动复位，可不接 |
| `uart_tx` | **P3** | CH340 → USB 虚拟串口，115200 8N1 |
| `led_rgb[0..2]` | **P67 / P68 / P8** | R / G / B，**共阳→低电平点亮**：蓝=运行中，白=通过，红=失败 |
| `done` | **P66** | GPIO_A[0] 排针 |

约束文件：`fpga/anlogic/vdot_anlogic.adc`（管脚）+ `fpga/anlogic/vdot_anlogic.sdc`（时钟）。
只需 7 个引脚。

## 7.6 TD 5.6.4 实测（2026-12-23，本机跑通全流程）

用本机 **TD 5.6.4_Release_97.693**（与板卡例程同版本）把 Phase A 工程实际跑通了
**综合 → 布局布线 → 时序分析 → 比特流**。结论：**不能「零改动」直接综合，但差得很近**，
需要 3 处修正（都已固化进 `gen_td_project.py` / `vdot_td.al`，只改构建副本、不动仓库源文件）：

| # | 问题 | 现象 | 修正 |
|---|---|---|---|
| 1 | `VDot.v` 是 SystemVerilog | TD 默认按 Verilog-2000 解析，`signed` 数组 / `+:` / `for(int)` 报语法错 | 副本改名 `VDot.sv`，按 `System_Verilog` 分组加入 |
| 2 | TD 的 SV 前端限制 | `` `default_nettype none `` 下 `input logic` 报 "net type must be explicitly specified" | 输入端口 `input logic` → `input wire`（仅端口声明，语义不变） |
| 3 | ADC 管脚冲突 | `led_rgb[0]` 的 **P67 默认是 PROGRAM_B 专用引脚**，`read_adc` 报 USR-8027 | 工程 Device_Settings 设 `program_b=gpio`（与板卡例程 `test.al` 一致） |

其余文件（`vdot_rom.v` / `uart_tx.v` / `vdot_anlogic_top.v` / `.sdc`）都是干净 Verilog-2001，
TD 直接接受；10 MHz 约束、7 个管脚全部通过。

**实测资源 / 时序（EG4S20NG88，布局布线后；初版=单行结论，可视化版=逐条打印）**：

| 资源 | 初版 | 可视化版 | 占比（可视化版） |
|---|---|---|---|
| LUT | 1121 | **1864** | 9.5% / 19600 |
| REG | 594 | **930** | 4.7% / 19600 |
| DSP | 13 | 13 | 44.8%（VDot 占 12） |
| BRAM | 0 | 0 | 0% |
| IO | 7 | 7 | 10.4% / 67 |

- 时序（10 MHz 约束）：初版最小周期 9.616 ns（≈104 MHz）；可视化版 **11.575 ns
  （≈86.4 MHz）**。最差路径均在顶层消息格式化逻辑（不在 VDot 内），TNS=0，余量巨大。
- 比特流已生成：`build/td_anlogic/vdot_td_Runs/phy_1/vdot_td.bit`（约 615 KB）。
- 资源比 Yosys 估算（≈3.3K LUT4 等效）小很多：TD 把乘法器映射进了 DSP。

**复跑**：`python3 fpga/anlogic/gen_td_project.py` → `cd build/td_anlogic` →
`td_commands_prompt.exe build_td.tcl`（详见 `fpga/anlogic/README.md` §4）。

**TD 5.6.4 脚本化的坑**（`build_td.tcl` 头部有详注）：
- `open_project` 用相对路径（绝对路径报 "does not exist"）；必须 cd 到工程目录。
- `launch_runs` 前先 `import_device`，否则生成的 run 脚本器件参数为空、综合失败。
- **不要用 `reset_runs`**：会让 run 结束后产物（db/报告）被清理，只剩比特流。
- run 已完成时直接 `launch_runs` 报 "Runs need to be reset first"；在 `open_project`
  **之前**删除 `vdot_td_Runs` 目录即可让 TD 按全新工程重跑且保留全部产物。
- TD 里封装名是 **QFN88**（`import_device eagle_s20.db -package QFN88`）；NG88 是订购型号。
- 「Yosys 出 EDIF 交给 TD」在 TD 5.6 不成立：TD 吃门级 **Verilog 网表**，不是 EDIF。

## 7.7 上板前审视发现的问题（2026-12-23，已修）

TD 综合/布局布线**看不出来**、只有对板卡原理图 + 实物才会暴露的两个极性错误：

| # | 问题 | 原理图依据 | 现象（如果不修） | 修正 |
|---|---|---|---|---|
| 1 | `reset` 写成高有效 | KEY1(P83) 经 R21 接 SW1 → **GND**，靠 PULLUP 上拉 → **按下=0** | 按键松开时 P83=1 → `rst = reset \| por_rst` 恒为 1 → **设计永远停在复位**，串口无输出、LED 不动 | 端口改名 `reset_n`，`rst = ~reset_n \| por_rst` |
| 2 | `led_rgb` 写成高有效 | RGB1：**3V3 → LED → 1K 电阻 → 管脚**（共阳） | 「通过=全亮(111)」会变成**全灭**，运行中显示青/黄等反色 | 内部算 `led_on`，输出取反 `led_rgb = ~led_on` |

两处修完后 Verilator 自检仍为 `VDOT 24/24 OK`（`led_rgb=000` 即全亮白灯），
Yosys `synth_anlogic` ≈ 2.4K LUT 单元（≈3.3K LUT4）/ 738 adder / 781 FF。

**上板自检清单（可视化版，建议按顺序看）**：

1. 下载/上电后串口（CH340，115200 8N1）先打印横幅
   `VDOT FPGA self-test: 24 vectors (INT8/INT4/BNET)`。
2. 随后**逐条实时打印** 24 行 `#NN MODE exp=<12位hex> got=<12位hex> PASS|FAIL`
   （默认每条间隔 200 ms，整轮约 6 秒；`PACE_MS=0` 可全速）。
   同时 RGB **蓝灯随每条向量闪烁**（前半段亮、后半段灭）。
3. 结束打印分模式统计 `INT8 8/8  INT4 8/8  BNET 8/8` + 最终行 `VDOT 24/24 OK`；
   RGB 变**白**（通过）或**红**（有失败）。
4. 按下 KEY1（P83）复位重跑一遍（白→蓝闪→白）。
5. 若灯一直蓝且串口无输出：检查 ① 是否重新用 TD 生成了比特流（改过 RTL 后要重跑）；
   ② 串口是否连到 P3（CH340 RX）；③ 时钟是否 10 MHz（P11）；④ COM 口是否被其他
   串口工具占用（`capture_uart.py` 会自动重试等待）。

> 显示只取 exp/got 的低 48 位（当前 24 条期望值均 ≤48 位）；PASS/FAIL 判定仍是
> 完整 128 位比较。`capture_uart.py` 实时逐行显示并带时间戳。

### 上板实测结果（2026-12-23，✓ 通过）

修复后重跑 TD 生成新比特流，经 **AL-Link Mini** JTAG 下载到 PotatoPie V4.3 实物：

| 证据 | 结果 |
|---|---|
| JTAG | 芯片校验 `EAGLE_S20_QFN88` 通过，编程 100%（约 11 s） |
| RGB LED | **白色**（全亮 = 24/24 通过；共阳 `led_rgb=000`，用户目视确认） |
| UART | COM8（CH340）115200 8N1 抓到 14 字节：**`VDOT 24/24 OK\n`**（HEX `56 44 4f 54 20 32 34 2f 32 34 20 4f 4b 0a`） |

- 比特流 SHA256：`47F7A97C85978A60A774EC9E8AA45161E918E0CDE96B0CC5340F272DA2607DE7`。
- 证据：`docs/phase4/16_board_bringup.log`（下载日志 + UART 抓取 + LED 观察）。
- 上板脚本已固化：`fpga/anlogic/download_td.tcl`（JTAG 下载）、`capture_uart.py`（串口抓取）。
- 两处极性修复经实物验证正确。**Phase A 闭环**：RTL→TD→比特流→JTAG→实物自检。
- 注：JTAG 配置易失（断电丢失）；常驻烧 SPI Flash 已完成（§7.11）。

### 可视化升级版上板实测（2026-12-23，✓ 通过）

针对「只有一句结论、过程黑盒」的反馈，顶层升级为**全程可视**：横幅 + 逐条
`#NN MODE exp=<hex> got=<hex> PASS|FAIL` + 分模式统计 + 最终行；`PACE_MS=200`
每条间隔 200 ms（整轮约 5 s），蓝灯随每条向量闪烁；`capture_uart.py` 实时逐行
显示（带时间戳，COM 被占用自动重试）。

| 证据 | 结果 |
|---|---|
| 仿真 | Verilator 5.048（MSYS2 MINGW64 + GCC 16.2，`OPT=-O2`）TB_PASS（`12_anlogic_tb.log`） |
| TD | 1864 LUT(9.51%) / 930 REG / 13 DSP / 0 BRAM；最小周期 11.575 ns，TNS=0 |
| JTAG | 19:24:22 下载校验通过，自动触发一轮完整自检 |
| UART | COM8 实时抓到 **1244 字节**：24 行逐条 PASS + `INT8 8/8 INT4 8/8 BNET 8/8` + `VDOT 24/24 OK`，FAIL 数=0，整轮 ≈5.0 s |

- 比特流 SHA256：`BACB738CDF1D5B69C5DD99B9E5BBC15801722CF3823CA4D5453F1D6EFEC9A83A`。
- 证据：`docs/phase4/17_board_uart_visual.log`（带时间戳全文）、`18_td_visual_flow.log`、
  `19_td_visual_phy_area.rpt`、`20_td_visual_phy_timing.tsm`。
- 本机仿真环境搭建与两个工具链坑（System32 旧 zlib1.dll、GCC16 `-Os` C4 链接问题）
  见 `fpga/anlogic/README.md` §1。

## 7.9 调试控制台：在终端里直接调 vdot 指令（A+，2026-12-23）

**先回答一个问题**：Phase A 的 `vdot_anlogic_top` 是**固定 24 条向量的自检**——
UART 只发不收（只有 `uart_tx`），没有指令译码器，终端里**不能**“执行 vdot 指令”。
要在终端里喂向量，用新的 `vdot_console_top`：

| 命令 | 含义 | 响应 |
|---|---|---|
| `V m vs1:32hex vs2:32hex` | 执行一条 vdot（m=0/1/2 = vdot / vdot4x2 / vtdot） | `R &lt;32hex&gt; OK` / `R &lt;32hex&gt; IL` |
| `H` | 帮助 | 一行提示 |

例：`V 0 00000000000000000807060504030201 00000000000000000102030405060708`
→ `R 00000000000000000000000000000078 OK`。

**实测（Verilator）**：3 条命令 + H 全通过（`tb_vdot_console.v`）：
0x78 / 0x18800000188 / 0x800000008 与黄金模型一致。
Yosys `synth_anlogic`：≈4.1K LUT 单元（≈4.9K LUT4 等效）/ 841 adder / 1754 FF。
主机侧 `console_send.py --demo` 会发 3 模式随机向量并与 `tests/ref_vdot.py` 比对。

**上板**：`gen_td_project.py --variant console`（`vdot_console.adc` 多一个 `uart_rx = P2`）。

**上板实测（2026-12-23，✓ 通过）**：TD 5.6.4 全流程 **1910 LUT(9.74%) / 1499 REG /
12 DSP / 0 BRAM**，最小周期 **15.771 ns（≈63.4 MHz）**，TNS=0；21:30:40 JTAG 下载后：

- `console_send.py --demo`（种子 20261223，3 模式 × 8 条）：**24/24 PASS**；
- 手动命令实物交互：`H` 帮助 / `V 0 …` → `R …0078 OK`（0x78）/ `V 2 …` → `R …03F8 OK`（0x3F8）。
- 证据：`35_td_console_flow.log` / `36_td_console_phy_area.rpt` / `37_td_console_phy_timing.tsm` /
  `38_board_console_demo.log`。比特流 SHA256 `1385C3B4…E94B3760`。
- **这就是「输入演示指令」的入口**：`python console_send.py --port COM8 --interactive`
  逐行输入 `V <m> <vs1:32hex> <vs2:32hex>`，板子实时回 `R <vd:32hex> OK|IL`。

## 7.10 Phase B：迷你 RISC-V 核（取指-译码-执行 vdot，2026-12-23）

| 项 | 内容 |
|---|---|
| 核 | `vdot_core.v`：RV32I 子集 + RVV 子集（vdot 三指令、vle8/vse8），x0..x31 + v0..v7 |
| 顶层 | `vdot_soc_top.v`（POR + 核 + UART + LED） |
| 程序 | `vdot_core_prog.S`（62 字，patched binutils `-march=rv32iv`）→ `build_core_prog.py` → `vdot_prog_rom.v` |
| 实测 | Verilator：273 条指令 trace + 结果块 `00000198 FFFFFFEC 00000003` + `OK`，与黄金模型一致（TB_PASS） |
| 资源 | Yosys ≈8.9K LUT 单元（≈12.5K LUT4 等效）；**TD 实测：修复版 16146 LUT → 可视化版 17611 LUT(89.85%) / 3791 FF / 12 DSP** |
| 上板 | ✓ **可视化版已上板通过（2026-12-23 21:28）**：JTAG 下载后逐条 trace 直播 ≈9.5 s + 结果块 31 字节与旧版逐位一致（证据 `31_board_core_visual_uart.log`）；**已烧 SPI Flash 常驻，上电自动直播**（§7.11） |

**上板调试（TD 与 Yosys 的 RAM 推断差异）**：首次 TD 综合报 `PHY-9011`——
47480 LUT 超 slice 上限 9800（Yosys 估算仅 ≈12.5K）。根因：1 KB 数据 RAM
（异步读 + 字节写使能）被 TD 展开成 8192 FF + 写使能译码，而非推断成 RAM。
最小修复：`DATA_WORDS` 256→16（程序只用 12 字）+ 索引参数化 + ROM 地址位宽对齐；
仿真回归输出不变，TD 重跑 16146 LUT / 最小周期 21.314 ns（≈46.9 MHz）/ TNS=0。
证据：`27_td_core_flow.log` / `28_td_core_phy_area.rpt` / `29_td_core_phy_timing.tsm` /
`30_board_core_uart.log`（含首次失败报错与修复记录）。

**可视化升级（2026-12-23，✓ 实物通过）**：针对「只有结果值、过程黑盒」的反馈，
核每退休一条指令就经 UART 打印 `#NNN PC=<8hex> I=<8hex> <助记符> [附加段]`
（标量写回 / 向量结果 / 访存 / 分支走向 / UART 写）；`PACE_MS=30` 每条间隔 30 ms，
整轮 273 条 ≈9.5 s，蓝灯逐条闪、结束白灯。程序自身输出经 **64B FIFO** 缓存，
trace 结束后原样发出（尾部 31 字节与旧版逐位一致，不交错）。
TD 实测 **17611 LUT(89.85%) / 3791 FF / 12 DSP**，最小周期 **28.805 ns（≈34.7 MHz）**，TNS=0；
COM8 抓到 **12436 字节 / 273 条 trace（#001→#111）**，FAIL=0。
证据：`26_anlogic_core_tb.log`（仿真）、`31_board_core_visual_uart.log`（板上全文）、
`32~34_td_core_visual_*`（TD）。比特流 SHA256 `F1E591EE…9B92EE25`。

**意义**：vdot 从“FU 自检”走到“真的作为指令被取指-译码-执行”，且已在实物硅片上验证；
可视化版让**每一条指令的执行过程**在串口终端里全程直播。

## 7.11 SPI Flash 常驻（2026-12-23，✓ 已烧录 + 回读校验 + 上电自动运行）

JTAG 下载易失；用 `flash_td.tcl` 把比特流烧进板载 SPI Flash，掉电不丢、上电自动运行：

| 项 | 实测（TD 5.6.4 + AL-Link Mini） |
|---|---|
| 板载 Flash | **Puya P25Q16H**（`get_flash_manufacturer` → JEDEC ID `85 60 15`，2 MB） |
| 烧录命令 | `download -bit <file.bit> -mode PROGRAM_SPI -sec 64 -cable 0`（= GUI 的 PROGRAM FLASH；内部 `bit_to_vec -m PROGRAM_SPI` → `program_spi -spd 6`） |
| 烧录镜像 | Phase B 可视化核 `core_td.bit`（SHA256 `F1E591EE…9B92EE25`），21:45:14 起 69.5 s 无错误 |
| 回读校验 | `download -mode verify_spi -bit <file.bit>`（= GUI 的 VERIFY FLASH）11.4 s 逐位比对通过 |
| 上电验证 | 拔插 USB 断电重上电 → **自动从 Flash 加载、逐条 trace 直播**（蓝闪→白，用户目视确认）；UART 抓到 **12436 字节与 JTAG 版逐字节一致**，KEY1 重跑再一轮 |

- 烧录前只读探测确认 Flash 头部出厂镜像未被误擦；无效 mode/缺失 bit 均在碰硬件前报错。
- 地址 0 只放一个镜像；换镜像重跑 `flash_td.tcl`（先擦后写）。
- 证据：`43_board_flash_persist.log`（总述）、`44_td_flash_program.log`、`45_td_flash_verify.log`、
  `46_td_flash_id_readback.log`、`47_board_flash_boot_uart.log`（上电抓取全文）、
  `48_board_flash_boot_compare.log`（与 JTAG 版逐字节比对：12436 B 完全一致）。

## 7.12 Phase C：2 层 int8 MLP 推理（2026-12-23，✓ 上板通过）

`vdot_mlp_top.v`：层1 16×8 次 `vdot.vv`（int8×int8→int32）→ ReLU+重量化 →
层2 8×2 次 `vdot.vv`；权重/输入/期望全在 ROM（`gen_mlp_rom.py`，78 字），无需 SDRAM。

| 证据 | 结果 |
|---|---|
| 仿真 | Verilator TB_PASS：`MLP <8×8hex>` 与黄金模型（numpy int32）逐位一致 |
| TD | **1912 LUT(9.76%) / 12 DSP / 0 BRAM**；最小周期 **13.791 ns（≈72.5 MHz）**，TNS=0 |
| JTAG | 21:34:01 下载校验通过，自动 POR → 自动跑一遍推理 |
| UART | COM8 抓到 **76 字节** `MLP FFFF4714 FFFFC8C5 00005D49 FFFF55B1 FFFF4AFE FFFFCE82 FFFFC9A8 FFFF867E`，y = -47340 -14139 23881 -43599 -46338 -12670 -13912 -31106，白灯 |

证据：`39~41_td_mlp_*`（TD）、`42_board_mlp_uart.log`（板上抓取 + 头部说明）。
比特流 SHA256 `1E53DA19DDB1CF9544CC7D3C81ED7374AC24A5A14D106D2A301C766CF29628B4`。

## 8. 诚实边界

- **已上板验证通过**（2026-12-23，PotatoPie V4.3）：Phase A 白灯 + 串口 `VDOT 24/24 OK`
  （证据 `16_board_bringup.log`）；可视化升级版逐条 24/24 PASS 实时抓取
  （证据 `17_board_uart_visual.log`）；**A+ 交互控制台** `--demo` 24/24 + 手动命令
  （证据 `38_board_console_demo.log`）；**Phase B 迷你核可视化版** 273 条 trace 直播 +
  结果块（证据 `31_board_core_visual_uart.log`）；**Phase C MLP** 8 输出与黄金模型一致
  （证据 `42_board_mlp_uart.log`）。此前「本机无板卡」的边界已解除。
- **已常驻**：Phase B 可视化核烧入板载 P25Q16H SPI Flash，TD 回读校验通过；
  断电重上电自动运行 + KEY1 重跑均经实物确认（§7.11，证据 43~48）。
- 资源/时序已有 **TD 实测**（§7.6/7.9/7.10/7.12，A/A+/B/C 全部）；Yosys 数字仅作对照估算。
- 器件参数来自安路官网选型表（2026-12-22 抓取），以官方最新手册为准。
- LLM 只有 ≤8 MB 权重的小模型可行；Qwen2.5-0.5B 不行。
- 吞吐是量级估算，不是实测。
