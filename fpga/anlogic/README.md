# fpga/anlogic —— 安路（Anlogic）EG4S20 低端 FPGA 实物验证

`al_fpga` 分支：把 VDot 三条指令做到**真实硅片**上。

**链路**：RTL → Verilator 仿真 → Yosys 综合 → 安路 TD 5.6.4（综合/布局布线/时序/比特流）
→ AL-Link JTAG 下载 → 板载 CH340 串口 + RGB LED

**状态（2026-12-23）**

| 阶段 | 内容 | 状态 |
|---|---|---|
| **A** | VDot 三模式自检（24 条向量，逐条 UART 打印 + LED 进度闪烁） | ✅ **上板通过**：`VDOT 24/24 OK`，RGB 白灯 |
| **B** | **迷你 RISC-V 核 + vdot**（取指-译码-执行，真 vdot 编码，跑汇编程序） | ✅ **实物上板通过（可视化版）**：273 条指令逐条 trace 直播 + 结果块 `00000198 FFFFFFEC 00000003 / OK`（证据 `docs/phase4/31_board_core_visual_uart.log`）；**已烧 SPI Flash 常驻**（证据 43~48） |
| **C** | 小模型 MLP 推理（2 层 int8，vdot 驱动，权重/期望在 ROM） | ✅ **上板通过**：`MLP <8×8hex>` 与黄金模型逐位一致（证据 `docs/phase4/42_board_mlp_uart.log`） |
| **A+** | **交互式串口调试控制台**（终端里喂向量调 vdot：`V m vs1 vs2` → `R vd OK`） | ✅ **上板通过**：`--demo` 24/24 PASS + H/手动命令实物交互（证据 `docs/phase4/38_board_console_demo.log`） |

**板卡**：PotatoPie V4.3（EG4S20NG88，QFN88）。器件 19,600 LUT4 / 19,600 REG / 64 BRAM9K / 29 DSP。

---

## 1. 目录与文件

| 文件 | 作用 | 阶段 |
|---|---|---|
| `gen_rom.py` → `vdot_rom.v` | 用黄金模型 `tests/ref_vdot.py` 生成 24 条测试向量 ROM | A |
| `vdot_anlogic_top.v` | 顶层：VDot + ROM + UART + 可视化自检 FSM（逐条打印 + LED 进度） | A |
| `tb_vdot_anlogic.v` | Verilator 自检平台（校验最终行 `VDOT 24/24 OK`） | A |
| `gen_mlp_rom.py` → `mlp_rom.v` | 生成 2 层 MLP 的权重/输入/期望 ROM（78 字） | C |
| `vdot_mlp_top.v` | MLP 推理顶层：层1（16×8 次 vdot）→ 量化 → 层2（8×2 次 vdot）→ 打印 | C |
| `tb_vdot_mlp.v` | Verilator 自检平台（校验 `MLP <8×hex>` 与黄金模型一致） | C |
| `uart_tx.v` | 8N1 UART 发送器（`DIV = CLK_HZ/BAUD`） | A/C |
| `vdot_anlogic.adc` / `vdot_anlogic.sdc` | 管脚约束 / 时钟约束（10 MHz） | A/C |
| `synth_anlogic.ys` / `synth_anlogic_mlp.ys` | Yosys `synth_anlogic` 综合脚本 | A / C |
| `vdot_td.al` / `mlp_td.al` | TD 工程模板（含 `program_b=gpio` 器件设置） | A / C |
| `gen_td_project.py` | 生成 TD 可直接综合的工程副本（`--variant vdot\|core\|console\|mlp`） | A/B/C/A+ |
| `build_td.tcl` | TD 全流程：综合→布局布线→时序→比特流（TD 5.6.4 实测） | A/C |
| `download_td.tcl` | JTAG 下载比特流（AL-Link，TD 5.6.4 实测；**易失**） | A/C |
| `flash_td.tcl` | **SPI Flash 常驻烧录**（PROGRAM FLASH + 回读校验，掉电不丢；TD 5.6.4 实测） | A/B/C/A+ |
| `capture_uart.py` | 串口抓取自检输出（pyserial，实时逐行 + 时间戳） | A/C |
| `uart_rx.v` | 8N1 UART 接收器（调试控制台用） | A+ |
| `vdot_console_top.v` | **交互式串口调试控制台**：收 `V m vs1 vs2` 命令 → 驱动 VDot → 回 `R vd OK/IL` | A+ |
| `tb_vdot_console.v` | 控制台 Verilator 自检（发 3 条命令 + H） | A+ |
| `console_send.py` | 主机侧：发命令 / `--demo` 与黄金模型比对 | A+ |
| `vdot_console.adc` / `console_td.al` | 控制台约束（加 uart_rx=P2）/ TD 工程模板 | A+ |
| `vdot_core.v` | **Phase B 迷你 RISC-V 核**：RV32I 子集 + RVV 子集（vdot 三指令 + vle8/vse8）+ 向量寄存器 v0..v7 | B |
| `vdot_soc_top.v` | Phase B 顶层（POR + 核 + **退休 trace FSM** + 64B FIFO + UART + LED 逐条闪烁） | B |
| `vdot_core_prog.S` | 测试程序（汇编：vle8 → 三条 vdot → vse8 → UART 打印 hex → halt） | B |
| `build_core_prog.py` → `vdot_prog_rom.v` | 用 patched binutils 汇编/链接 → ROM（62 字） | B |
| `tb_vdot_core.v` | Phase B Verilator 自检 | B |
| `core_td.al` | Phase B 的 TD 工程模板 | B |

---

## 2. 快速开始

### 2.1 仿真（Verilator，任意平台）

```bash
python3 fpga/anlogic/gen_rom.py
verilator --binary --timing -Wno-fatal -MAKEFLAGS "OPT=-O2" \
    --top-module tb_vdot_anlogic --Mdir build/anlogic_tb -o Vtb \
    fpga/anlogic/tb_vdot_anlogic.v fpga/anlogic/vdot_anlogic_top.v \
    fpga/anlogic/uart_tx.v fpga/anlogic/vdot_rom.v rtl/verilog/VDot.v
./build/anlogic_tb/Vtb          # 期望：横幅 + 24 行逐条 PASS + VDOT 24/24 OK + [tb] TB_PASS

# Phase C（MLP）
python3 fpga/anlogic/gen_mlp_rom.py
verilator --binary --timing -Wno-fatal -MAKEFLAGS "OPT=-O2" \
    --top-module tb_vdot_mlp --Mdir build/anlogic_mlp_tb -o Vtb \
    fpga/anlogic/tb_vdot_mlp.v fpga/anlogic/vdot_mlp_top.v \
    fpga/anlogic/uart_tx.v fpga/anlogic/mlp_rom.v rtl/verilog/VDot.v
./build/anlogic_mlp_tb/Vtb      # 期望：MLP FFFF4714 FFFFC8C5 00005D49 ... + [tb] TB_PASS
```

### 2.2 Yosys 综合（任意平台）

```bash
cd fpga/anlogic
../../.tools/yosys/usr/bin/yosys -s synth_anlogic.ys       # Phase A
../../.tools/yosys/usr/bin/yosys -s synth_anlogic_mlp.ys   # Phase C
```

### 2.3 TD 全流程（Windows，TD 5.6.4）

```powershell
python fpga/anlogic/gen_td_project.py --variant vdot     # 或 --variant mlp
cd build/td_anlogic
& "C:/Anlogic/TD_5.6.4_Release_97.693/bin/td_commands_prompt.exe" build_td.tcl
# 产出 vdot_td_Runs/phy_1/vdot_td.bit + 面积/时序报告
```

### 2.4 上板 + 抓串口

```powershell
& "C:/Anlogic/TD_5.6.4_Release_97.693/bin/td_commands_prompt.exe" download_td.tcl
python fpga/anlogic/capture_uart.py 300 30        # 期望 VDOT 24/24 OK
```

下载完成后设计自动上电复位→跑 24 条向量→UART 打印，无需按键。**全程可视**：
串口先出横幅，然后逐条实时打印 `#NN MODE exp=<hex> got=<hex> PASS|FAIL`，
最后分模式统计 + `VDOT 24/24 OK`；默认每条间隔 200 ms（`PACE_MS` 参数），
整轮约 6 秒，RGB 蓝灯随进度逐条闪烁，结束变**白**（通过）/**红**（失败）。按 KEY1 可复位重跑。

> JTAG 下载是**易失**的，断电丢失；常驻用 `flash_td.tcl` 烧板载 SPI Flash
> （TD 的 PROGRAM FLASH 模式 + 回读校验，已实测，见 §4.4）。

---

## 2.5 调试控制台：在终端里直接调 vdot 指令

Phase A 的 `vdot_anlogic_top` 是**固定 24 条向量的自检**（UART 只发不收、没有指令译码器），
终端里只能看输出。想“喂向量看结果”，用 `vdot_console_top`：

```powershell
python fpga/anlogic/gen_td_project.py --variant console
cd build/td_anlogic_console
& "C:/Anlogic/TD_5.6.4_Release_97.693/bin/td_commands_prompt.exe" build_td.tcl
& "C:/Anlogic/TD_5.6.4_Release_97.693/bin/td_commands_prompt.exe" download_td.tcl
python ../../fpga/anlogic/console_send.py --demo      # 3 模式 24 条，与黄金模型比对
```

协议（ASCII，行结束 `\n`）：

| 命令 | 含义 | 响应 |
|---|---|---|
| `V m vs1:32hex vs2:32hex` | 执行一条 vdot（m=0 `vdot.vv` / 1 `vdot4x2.vv` / 2 `vtdot.vv`） | `R &lt;32hex&gt; OK` 或 `R &lt;32hex&gt; IL` |
| `H` | 帮助 | 一行提示 |

例（vdot.vv，x=1..8，w=8..1 → 0x78）：

    > V 0 00000000000000000807060504030201 00000000000000000102030405060708
    < R 00000000000000000000000000000078 OK

其它模式（自检平台 `tb_vdot_console.v` 已验）：

    > V 1 77777777777777777777777777777777 77777777777777777777777777777777
    < R 00000000000000000000018800000188 OK
    > V 2 01010101010101010101010101010101 00000000000000000000000055555555
    < R 00000000000000000000000800000008 OK

主机侧 `console_send.py`：

```bash
python console_send.py --demo                 # 3 模式随机向量 + 边界，与 tests/ref_vdot.py 比对
python console_send.py --demo --n 64          # 每模式 64 条
python console_send.py "V 0 00000000000000000807060504030201 00000000000000000102030405060708"
python console_send.py --interactive          # 逐行输入
```

Yosys `synth_anlogic`：≈4.1K LUT 单元（≈4.9K LUT4 等效）/ 841 adder / 1754 FF ≈ EG4S20 的 25% LUT。
`vdot_console.adc` 比 `vdot_anlogic.adc` 多一个 `uart_rx = P2`（CH340 TX）。

**上板实测（2026-12-23，✅ 通过）**：TD 5.6.4 全流程 **1910 LUT（9.7%）/ 15.771 ns（≈63 MHz），TNS=0**；
21:30:40 JTAG 下载后实物交互：

- `console_send.py --demo`（种子 20261223，3 模式 × 8 条）：**24/24 PASS**，与黄金模型逐位一致；
- 手动命令：`H` 帮助、`V 0 …` → `R …0078 OK`（0x78）、`V 2 …` → `R …03F8 OK`（0x3F8）全对。

证据：`docs/phase4/35..37_td_console_*`（TD）、`38_board_console_demo.log`（实物交互全文）。
比特流 SHA256 `1385C3B4…E94B3760`。

## 2.6 Phase B：迷你 RISC-V 核（真正取指-译码-执行 vdot）

Phase A/A+ 是“直接驱动 FU 的向量级调用”。Phase B 加一个**真的核**：

| 项 | 内容 |
|---|---|
| 指令集 | RV32I 子集（LUI/AUIPC/JAL/JALR/BEQ..BGEU/LB,LBU,LW/SB,SW/ADDI..SLTU/EBREAK）+ RVV 子集 |
| 向量指令 | **vdot.vv / vdot4x2.vv / vtdot.vv**（OP-V 0x57，funct3=000，vm=1，funct6=111111/111110/111101）+ **vle8.v**(0x07) / **vse8.v**(0x27) |
| 寄存器 | x0..x31（32 bit）+ v0..v7（128 bit） |
| 存储 | 0x0000_0000+ 程序 ROM（256 字）；0x0000_1000+ 数据 RAM（**64 B / 16 字**，上板修复后）；0x1000_0000 UART TX；0x1000_0004 halt |
| 微架构 | 多周期：FETCH → EXEC → {LOAD, STORE, VISSUE, VWAIT(3), VLD, VST} → FETCH |

测试程序 `vdot_core_prog.S`（62 字，patched binutils 汇编 `-march=rv32iv`）：
`vle8.v` 读 x/w → 三条 vdot → `vse8.v` 存 RAM → `lw` → 逐位打印 hex → halt。

```bash
python3 fpga/anlogic/build_core_prog.py        # 汇编 + 生成 vdot_prog_rom.v + 打印期望
verilator --binary --timing -Wno-fatal -MAKEFLAGS "OPT=-O2" \
    --top-module tb_vdot_core --Mdir build/anlogic_core_tb -o Vtb \
    fpga/anlogic/tb_vdot_core.v fpga/anlogic/vdot_soc_top.v fpga/anlogic/vdot_core.v \
    fpga/anlogic/vdot_prog_rom.v fpga/anlogic/uart_tx.v rtl/verilog/VDot.v
./build/anlogic_core_tb/Vtb
# 期望输出（可视化版）：273 行逐条指令 trace（#001..#111，十六进制序号），如
# #006 PC=00000014 I=fe2081d7 VDOT   v3=0000000000000198
# 末尾是程序自身结果块（经 FIFO 缓存后原样输出）：
# 00000198 FFFFFFEC 00000003
# OK
# 以及 [tb] done=1 ... trace_lines=273 + TB_PASS
```

输出与黄金模型一致（vdot=0x198，vdot4x2=0xFFFFFFEC，vtdot=3）。
Yosys `synth_anlogic`：≈8.9K LUT 单元（≈12.5K LUT4 等效）/ 907 adder / 2600 FF ≈ EG4S20 的 64% LUT。
上板：`gen_td_project.py --variant core`。

### Phase B 上板实测（2026-12-23，✅ 通过）+ 一个 TD 专属坑

**TD 首次综合失败**：`PHY-9011` 47480 LUT 超 slice 上限 9800（Yosys 估算才 ≈12.5K）。
根因：1 KB 数据 RAM（异步读 + 字节写使能）**没被 TD 推断成 RAM**，展开成
8192 FF + 每比特写使能译码（49671 AND / 12727 MUX）。VDot 本体仅 1313 LUT，正常。

**最小修复**（`vdot_core.v`）：`DATA_WORDS` 256→16（程序只用 0x1000/0x1010/0x1020
共 12 字）+ RAM 索引参数化 + ROM 地址位宽对齐。仿真回归输出不变。

| 项 | 修复后 TD 实测 |
|---|---|
| 资源 | **16146 LUT（82.4%）/ 3278 FF / 12 DSP / 0 BRAM** |
| 时序 | 最小周期 21.314 ns（≈46.9 MHz），TNS=0 |
| JTAG | 21:00:09 下载校验通过（约 11 s），自动 POR 执行程序 |
| UART | COM8 抓到 **31 字节**：`00000198 FFFFFFEC 00000003` + `OK`，与黄金模型逐位一致 |

- 比特流 SHA256：`5F124169…9F873BA`（完整值见证据文件）。
- 证据：`docs/phase4/27_td_core_flow.log` / `28_td_core_phy_area.rpt` /
  `29_td_core_phy_timing.tsm` / `30_board_core_uart.log`（含首次失败与修复记录）。
- 教训：**Yosys 估算不能替代 TD 实测**——两家工具 RAM 推断策略不同，
  带字节使能的异步读 RAM 在 TD 里可能直接 FF 化。上板前必须跑一遍 TD 全流程。

### Phase B 可视化升级版（2026-12-23，✅ 实物通过）——逐条指令 trace 直播

旧版只打印 3 个结果值（黑盒）。升级版让核**每退休一条指令**就经 UART 打印一行：

```
#NNN PC=<8hex> I=<8hex> <助记符> [附加段]
```

- 助记符：LUI/AUIPC/JAL/JALR/BRANCH/OP-IMM/OP/LOAD/STORE/VLE8/VSE8/VDOT/VDOT4/VTDOT/HALT/UNK；
- 附加段：标量写回 `xNN=<8hex>`、向量结果 `vN=<16hex>`、访存 `vN @<8hex>` /
  `@<8hex> =<8hex>`、分支 `taken|next`、UART 写 `TX=<2hex>`；
- 每条间隔 `PACE_MS=30`（仿真置 0），整轮 273 条 ≈ 9.5 s；蓝灯逐条闪烁，结束白灯；
- 程序自身的结果输出经 **64B FIFO** 缓存，trace 全部结束后原样发出——
  最终 31 字节与旧版逐位一致，字符不与 trace 行交错。

| 项 | 可视化版 TD 实测 |
|---|---|
| 资源 | **17611 LUT（89.85%）/ 3791 FF / 12 DSP / 0 BRAM**（trace 逻辑 +1465 LUT） |
| 时序 | 最小周期 28.805 ns（≈34.7 MHz），TNS=0（10 MHz 余量充足） |
| JTAG | 21:28:11 下载校验通过，自动 POR → 逐条 trace |
| UART | COM8 抓到 **12436 字节 / 273 条 trace**（#001→#111）+ 结果块 `00000198 FFFFFFEC 00000003 / OK`，FAIL=0 |

- 比特流 SHA256：`F1E591EE…9B92EE25`（629631 B）。
- 证据：`docs/phase4/26_anlogic_core_tb.log`（仿真 TB_PASS）、
  `31_board_core_visual_uart.log`（板上 273 行全文）、`32_td_core_visual_flow.log` /
  `33_td_core_visual_phy_area.rpt` / `34_td_core_visual_phy_timing.tsm`。
- **已烧 SPI Flash 常驻**（见 §4.4）：上电自动直播，无需 JTAG。

## 3. 板级适配：PotatoPie V4.3（EG4S20NG88）

| 设计端口 | 板卡引脚 | 说明 |
|---|---|---|
| `clk` | **P11** | 10 MHz 晶振 → `DIV = 87`（10e6/115200，误差 0.23%） |
| `reset_n` | **P83**（KEY1） | **低有效**（SW1→GND + 上拉，按下=0）；顶层有上电自动复位，可不接 |
| `uart_tx` | **P3** | CH340 USB-UART，115200 8N1 |
| `led_rgb[0..2]` | **P67 / P68 / P8** | R/G/B，**共阳→低电平点亮**：蓝=运行中，白=通过，红=失败 |
| `done` | **P66** | GPIO_A[0] 排针 |

板载资源：合封 **EM638325 2M×32 SDRAM（8 MB）**、SPI Flash（P82/P69/P80/P81）、CH340 串口、
RGB LED、KEY1；JTAG 为 P4/P5/P10/P12（例程 ADC 注释；本工程未约束 JTAG）。
Phase A/C 都不需要 SDRAM（权重/向量在 ROM 里）；后续更大模型可用。

**两个极性坑**（TD 综合看不出来，只有看原理图才知道，已在 RTL 里修正）：

- KEY1 经 R21 接 SW1 → **GND**，靠 PULLUP 上拉 → **按下=0**（低有效）→ 端口叫 `reset_n`，`rst = ~reset_n | por_rst`；
- RGB1：**3V3 → LED → 1K 电阻 → 管脚**（共阳）→ **低电平点亮** → `led_rgb = ~led_on`。

---

## 4. 实测结果

### 4.1 Phase A（VDot 自检）

| 资源 / 时序 | 初版（单行结论） | 可视化版（逐条打印 + LED 进度） |
|---|---|---|
| LUT | 1121 / 19600（5.7%） | **1864**（9.5%） |
| REG | 594（3.0%） | **930**（4.7%） |
| DSP | 13 / 29（44.8%） | 13（44.8%） |
| BRAM | 0 | 0 |
| IO | 7 / 67 | 7 / 67 |
| 最小周期（10 MHz 约束） | 9.616 ns（≈104 MHz） | **11.575 ns（≈86.4 MHz）**，TNS=0 |

上板证据（2026-12-23，PotatoPie V4.3 实物）：

| 证据 | 结果 |
|---|---|
| JTAG 下载 | AL-Link Mini，芯片校验 `EAGLE_S20_QFN88`，编程 100% |
| RGB LED | 蓝灯逐条闪烁 ≈5 s → **白**（通过） |
| UART（COM8 / CH340 / 115200） | **1244 字节**：横幅 + 24 行逐条 PASS + `INT8 8/8 INT4 8/8 BNET 8/8` + `VDOT 24/24 OK`，FAIL 数=0 |

证据文件：`docs/phase4/13..15_td_56_*`（初版 TD）、`16_board_bringup.log`（初版上板）、
`17_board_uart_visual.log`（可视化版串口全文）、`18..20_td_visual_*`（可视化版 TD）。

### 4.2 Phase C（MLP 推理，✅ 上板通过）

```
MLP FFFF4714 FFFFC8C5 00005D49 FFFF55B1 FFFF4AFE FFFFCE82 FFFFC9A8 FFFF867E
[tb] done=1 led_rgb=000 nchar=76 cycles=4065
[tb] TB_PASS
```

与黄金模型（numpy int32）逐位一致：h = 0 68 0 127 0 127 127 0 0 127 0 127 126 0 127 0，
y = -47340 -14139 23881 -43599 -46338 -12670 -13912 -31106。Yosys 综合：≈4.1K LUT 单元
（≈6.2K LUT4 等效）/ 408 adder / 1436 FF，约占 EG4S20 的 32% LUT。

**上板实测（2026-12-23）**：TD 5.6.4 全流程 **1912 LUT（9.8%）/ 13.791 ns（≈72.5 MHz），TNS=0**；
21:34:01 JTAG 下载，COM8 抓到 **76 字节** `MLP <8×8hex>` 与黄金模型逐位一致，白灯。
证据：`docs/phase4/39..41_td_mlp_*`（TD）、`42_board_mlp_uart.log`（板上抓取）。
比特流 SHA256 `1E53DA19…F29628B4`。TD 工程一键生成：`gen_td_project.py --variant mlp`。

### 4.3 Phase A+（交互控制台，✅ 上板通过）

见 §2.5：TD 1910 LUT / 15.771 ns TNS=0；`--demo` 24/24 PASS + H/V 手动命令实物交互全对
（证据 `docs/phase4/35..38`）。

### 4.4 SPI Flash 常驻（✅ 已烧录 + 回读校验 + 上电自动运行）

JTAG 下载是易失的。用 `flash_td.tcl` 把比特流烧进板载 SPI Flash，掉电不丢、上电自动运行：

| 项 | 实测（2026-12-23，TD 5.6.4 + AL-Link Mini） |
|---|---|
| 板载 Flash | **Puya P25Q16H**（JEDEC ID `85 60 15`，2 MB），地址 0 起 |
| 烧录命令 | `download -bit <file.bit> -mode PROGRAM_SPI -sec 64 -cable 0`（= GUI 的 PROGRAM FLASH） |
| 烧录镜像 | Phase B 可视化核 `core_td.bit`（SHA256 `F1E591EE…9B92EE25`） |
| 烧录耗时 | 21:45:14 起，`program_spi` 69.5 s，无错误 |
| 回读校验 | `download -mode verify_spi -bit <file.bit>`（= GUI 的 VERIFY FLASH）11.4 s 逐位比对通过 |
| 上电验证 | 拔插 USB 断电重上电 → **自动从 Flash 加载并逐条 trace 直播**（蓝闪→白，用户目视确认）；UART 抓到 **12436 字节，与 JTAG 版逐字节一致**，KEY1 可重跑 |

```powershell
cd build/td_anlogic_core
& "C:/Anlogic/TD_5.6.4_Release_97.693/bin/td_commands_prompt.exe" flash_td.tcl
# 烧完给板卡断电重上电（拔插 USB）即自动运行；换镜像重跑本脚本即可（先擦后写）
```

证据：`docs/phase4/43_board_flash_persist.log`（总述）、`44_td_flash_program.log`（烧录）、
`45_td_flash_verify.log`（回读校验）、`46_td_flash_id_readback.log`（Flash 识别）、
`47_board_flash_boot_uart.log`（上电自动运行抓取全文）、
`48_board_flash_boot_compare.log`（与 JTAG 版逐字节比对：12436 B 完全一致）。

---

## 5. 踩坑记录

### 5.1 TD 5.6.4 的三个坑（`gen_td_project.py` 已全部处理）

| # | 坑 | 处理 |
|---|---|---|
| 1 | `.v` 默认按 Verilog-2000 解析，SV 语法报错 | 副本改名 `VDot.sv`，按 `System_Verilog` 分组加入 |
| 2 | `input logic` 端口报 "net type must be explicitly specified" | 副本把输入端口 `input logic` → `input wire`（仅端口声明） |
| 3 | P67 默认是 PROGRAM_B 专用引脚，`read_adc` 报错 | 工程模板 Device_Settings 设 `program_b=gpio` |

### 5.2 TD 脚本化的坑（`build_td.tcl` 头部有详注）

- `open_project` 用相对路径；必须 cd 到工程目录。
- `launch_runs` 前先 `import_device`。
- **不要用 `reset_runs`**（会清掉报告/db，只剩比特流）；重跑前在 `open_project` 之前删除 `*_Runs` 目录。
- TD 里封装名是 **QFN88**（`import_device eagle_s20.db -package QFN88`）；NG88 是订购型号。
- 「Yosys 出 EDIF 交给 TD」在 TD 5.6 不成立：TD 吃门级 **Verilog 网表**，不是 EDIF。

### 5.3 Windows 仿真环境的两个坑（MSYS2 + Verilator 5.048 + GCC 16.2）

- 必须加 `-MAKEFLAGS "OPT=-O2"`（GCC 16 在 `-Os` 下链接报 `basic_string(basic_string&&)` 未定义）；
- System32 里的旧 `zlib1.dll` 会劫持 msys2 工具链（改用 `libz-1.dll` 的新包即无此问题）。

### 5.4 数值/语义坑

- `>>> 7` 只有在左操作数是 `signed` 时才是算术右移；`acc_now` 是 unsigned，必须先 `$signed()` 再移位，否则负数被当成大正数 → clamp 到 127（Phase C 修过这个 bug）。

---

## 6. 后续（更大规模集成）

| 阶段 | 内容 | 状态 |
|---|---|---|
| A / A+ / B / C | VDot 自检 / 交互控制台 / 迷你 RISC-V 核 / MLP 推理 | ✅ **全部上板通过**（B 可视化核已烧 SPI Flash 常驻，上电自动直播） |
| **B′** | 精简 RiscvTpu tile 引擎（MXU MCOLS 8→2、TMEM 16384→4096 字、ACT 32→8 block；UART 简口） | ⏳ 需先把 RiscvTpu RTL 转 Verilog-2001（Yosys SV 前端不支持其 `return` 式 function，见 `RiscvTpu/docs/06` D15） |
| **C′** | 小模型 LLM（≤8 MB 权重，合封 SDRAM/SPI Flash 存权重，vdot GEMV） | 🔧 MLP 2 层已上板；下一步接 SDRAM 存更大权重 |

---

## 7. 边界

- **已上板（2026-12-23）**：Phase A（24/24 自检 + 可视化逐条）、A+（交互控制台 24/24 + 手动命令）、
  B（迷你核可视化版 273 条 trace 直播 + 结果块）、C（MLP 8 输出与黄金模型一致）。
- **已常驻**：Phase B 可视化核烧入板载 P25Q16H SPI Flash（地址 0），TD 回读校验通过，
  断电重上电自动运行（实物确认）；换镜像重跑 `flash_td.tcl`。
- JTAG 下载易失，断电丢失；常驻用 `flash_td.tcl`（§4.4）。
- LLM 只有 ≤8 MB 权重的小模型可行（Qwen2.5-0.5B 943 MiB 放不下）。
- 资源/时序数字是 TD 5.6.4 实测（A/A+/B/C 全部）；Yosys 估算仅作上板前参考。
