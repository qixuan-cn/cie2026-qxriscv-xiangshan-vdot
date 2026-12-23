# fpga/anlogic —— 安路低端 FPGA 实物验证（al_fpga 分支）

目标器件：**EG4S20CG324**（EAGLE 4，19,600 LUT4 / 29 DSP / 1088 Kbit eRAM / 内置 2M×32 SDRAM）。
只做 VDot 时可换 EG4X15BG256。

## 文件

| 文件 | 说明 |
|---|---|
| `gen_rom.py` | 用黄金模型 `tests/ref_vdot.py` 生成 24 条测试向量 |
| `vdot_rom.v` | 生成的向量 ROM（vs1/vs2/mode/期望 vd） |
| `uart_tx.v` | 8N1 UART 发送器（`DIV = CLK_HZ/BAUD`） |
| `vdot_anlogic_top.v` | 顶层：VDot + ROM + UART + 可视化自检 FSM（逐条打印 + LED 进度闪烁） |
| `tb_vdot_anlogic.v` | Verilator 自检平台（校验最终行 `VDOT 24/24 OK`） |
| `synth_anlogic.ys` | Yosys 综合脚本 |
| `vdot_anlogic.adc` | 管脚约束（PotatoPie V4.3 已填好） |
| `vdot_anlogic.sdc` | 时钟约束（10 MHz） |
| `gen_td_project.py` | 生成 TD 可直接综合的工程副本（build/td_anlogic/） |
| `build_td.tcl` | TD 全流程脚本：综合→布局布线→比特流（TD 5.6.4 实测） |
| `vdot_td.al` | TD 工程模板（含 `program_b=gpio` 器件设置） |
| `download_td.tcl` | JTAG 下载比特流到板卡（AL-Link，TD 5.6.4 实测） |
| `capture_uart.py` | 串口抓取自检输出（pyserial，期望 `VDOT 24/24 OK`） |

## 1. 仿真（本机可跑）

```bash
cd <repo>
python3 fpga/anlogic/gen_rom.py
verilator --binary --timing -Wno-fatal -MAKEFLAGS "OPT=-O2" \
    --top-module tb_vdot_anlogic --Mdir build/anlogic_tb -o Vtb \
    fpga/anlogic/tb_vdot_anlogic.v fpga/anlogic/vdot_anlogic_top.v \
    fpga/anlogic/uart_tx.v fpga/anlogic/vdot_rom.v rtl/verilog/VDot.v
./build/anlogic_tb/Vtb
# 期望输出：横幅 + 24 行逐条 PASS + 分模式统计 + VDOT 24/24 OK + [tb] TB_PASS
```

**Windows 本机实测环境（2026-12-23）**：MSYS2 MINGW64（`C:\msys64`），
`pacman -S mingw-w64-x86_64-verilator mingw-w64-x86_64-gcc make`（Verilator 5.048 + GCC 16.2）。
在 `MSYSTEM=MINGW64` 的 bash 里跑上面的命令。两个已踩平的坑：

1. **`OPT=-O2` 必须加**：GCC 16 在 `-Os`（Verilator 默认）下对 `std::string` 移动构造
   产生 C4 统一构造函数外部引用，而 msys2 的 libstdc++ DLL 只导出 C1/C2 → 链接报
   `undefined reference to basic_string(basic_string&&)`。`-O2` 下完全内联，无此问题。
2. **System32 里有旧 `zlib1.dll`**（其他软件放的）：Windows DLL 搜索 System32 优先于
   PATH，会让 msys2 的 cc1plus/as/ld 静默崩溃（0xC0000139）。新版 msys2 包已改用
   `libz-1.dll` 不受影响；若用旧包，把 `mingw64/bin/zlib1.dll` 复制到
   `mingw64/lib/gcc/x86_64-w64-mingw32/<版本>/` 和 `mingw64/x86_64-w64-mingw32/bin/`
   （应用目录优先于 System32）即可，**不要动 System32**。

## 2. 综合（本机可跑，Yosys）

```bash
cd fpga/anlogic
../../.tools/yosys/usr/bin/yosys -s synth_anlogic.ys
# 产出 ../../build/anlogic/vdot_anlogic_top.{json,edif} + 资源报告
```

实测（Yosys 0.52）：≈ 4.0K LUT4 / 772 FF / 8 DSP，约占 EG4S20 的 20% / 4% / 28%。

## 3. 上板（需要安路 TD）

1. 安装安路 **TD（TangDynasty）**（官网下载；Windows 版为主，部分版本提供 Linux）。
   **实测用 TD 5.6.4_Release_97.693**（与板卡例程同版本）。
2. 新建工程，器件选 `EG4S20CG324`（或实际板载型号，如 PotatoPie 的 `EG4S20NG88`）。
3. 添加文件：`rtl/verilog/VDot.v`、`vdot_rom.v`、`uart_tx.v`、`vdot_anlogic_top.v`，
   顶层 `vdot_anlogic_top`。**`VDot.v` 必须按 SystemVerilog 文件类型加入**（见 §4）。
4. 添加约束 `vdot_anlogic.adc`（clk / reset_n / uart_tx / led_rgb / done，已按 PotatoPie V4.3 填好）。
5. 设置 `DIV = CLK_HZ / BAUD`（默认 434 = 50 MHz / 115200；PotatoPie 10 MHz 用 87）。
6. 综合 → 布局布线 → 生成比特流 → 用 TD Programmer 下载。
7. 串口（115200 8N1）应看到 `VDOT 24/24 OK`。

> 注意：README 旧版提到的「Yosys 出 EDIF 交给 TD 布局布线」在 TD 5.6 上**不成立**——
> TD 吃的是门级 **Verilog 网表**（`write_verilog`），不是 EDIF。既然 RTL 能直接进 TD
> （见 §4 的一键脚本），这条弯路不需要走。

## 4. 板级适配：PotatoPie V4.3（EG4S20NG88，已填好）

板卡资料见 ar/PotatoPie V4.0（原理图/例程/规格书）。

| 设计端口 | 板卡引脚 | 说明 |
|---|---|---|
| clk | **P11** | 10 MHz 晶振 → DIV = 87（10e6/115200，误差 0.23%） |
| reset_n | **P83**（KEY1） | **低有效**（按下=0，SW1→GND+上拉）；顶层有上电自动复位，可不接 |
| uart_tx | **P3** | CH340 USB-UART，115200 8N1（板载 USB 口即虚拟串口） |
| led_rgb[0..2] | **P67 / P68 / P8** | R/G/B，**共阳→低电平点亮**：蓝=运行中，白=通过，红=失败 |
| done | **P66** | GPIO_A[0] 排针 |

- 约束：vdot_anlogic.adc（管脚）、vdot_anlogic.sdc（10 MHz 时钟）。
- 板载资源：合封 **EM638325 2M×32 SDRAM（8 MB）**、SPI Flash（P82/P69/P80/P81）、
  CH340 串口、RGB LED、KEY1；JTAG 为 P4/P5/P10/P12（例程 ADC 注释；与 TD 器件表
  的差异见 `docs/fpga_anlogic.md` §2，本工程未约束 JTAG，不受影响）。
- 只做 Phase A（VDot 自检）时用不到 SDRAM；Phase C 小模型 LLM 可以用它存权重。

### TD 操作步骤（TD 5.6.4 实测跑通，推荐一键脚本）

`rtl/verilog/VDot.v` 是 SystemVerilog，直接丢进 TD 有 3 个坑，`gen_td_project.py`
已全部处理（只改构建副本，不动仓库源文件）：

| # | 坑 | 处理 |
|---|---|---|
| 1 | `.v` 默认按 Verilog-2000 解析，SV 语法报错 | 副本改名 `VDot.sv`，工程里按 `System_Verilog` 分组加入 |
| 2 | `` `default_nettype none `` 下 `input logic` 端口报 "net type must be explicitly specified" | 副本把输入端口 `input logic` → `input wire`（仅端口声明，语义不变） |
| 3 | `led_rgb[0]` 的 **P67 默认是 PROGRAM_B 专用引脚**，`read_adc` 报错 | 工程模板 Device_Settings 设 `program_b=gpio`（与板卡例程 `test.al` 一致） |

一键流程（Windows，TD 5.6 为例）：

```powershell
cd <repo>
python fpga/anlogic/gen_td_project.py          # 生成 build/td_anlogic/（VDot.sv 副本 + 工程）
cd build/td_anlogic
& "C:/Anlogic/TD_5.6.4_Release_97.693/bin/td_commands_prompt.exe" build_td.tcl
# 产出 vdot_td_Runs/phy_1/vdot_td.bit + vdot_td_phy.area / .timing / .tsm

# 上板（接好 AL-Link JTAG + 板卡 USB/CH340，板卡上电）：
& "C:/Anlogic/TD_5.6.4_Release_97.693/bin/td_commands_prompt.exe" download_td.tcl
python capture_uart.py                          # 抓串口，期望 VDOT 24/24 OK
```

下载完成后设计自动上电复位→跑 24 条向量→UART 打印，无需按键。**全程可视**：
串口先出横幅，然后**逐条实时打印** `#NN MODE exp=<hex> got=<hex> PASS|FAIL`，
最后分模式统计 + `VDOT 24/24 OK`；默认每条间隔 200 ms（`PACE_MS` 参数），
整轮约 6 秒，RGB 蓝灯随进度**逐条闪烁**，结束变**白**（通过）/**红**（失败）。
按 KEY1 可复位重跑。`capture_uart.py` 实时逐行显示（带时间戳）。

> JTAG 下载是**易失**的，断电丢失；需常驻请烧板载 SPI Flash（TD Programmer 的
> PROGRAM FLASH 模式）。

手工 GUI 流程等价要点：新建工程选 **EG4S20NG88**（TD 里封装名是 **QFN88**，
NG88 是订购型号）；`VDot.v` 按 SystemVerilog 加入并把输入端口改 `wire`；
Device Settings 里把 `program_b` 设为 `gpio`；加 `.adc`/`.sdc`；综合→布局布线→比特流。

> `build_td.tcl` 的 TD 5.6.4 实测注意事项（脚本头部有详注）：
> 必须 cd 到工程目录（相对路径）；`launch_runs` 前先 `import_device`；
> **不要用 `reset_runs`**（会清掉报告/db，只剩比特流）；重跑前在 `open_project`
> 之前删除 `vdot_td_Runs` 目录即可。

### TD 5.6.4 实测结果（EG4S20NG88，布局布线后）

初版（单行结论）与可视化升级版（逐条打印 + LED 进度闪烁）对比：

| 资源 | 初版 | 可视化版 | 占比（可视化版） |
|---|---|---|---|
| LUT | 1121 | **1864** | 9.5% / 19600 |
| REG | 594 | **930** | 4.7% / 19600 |
| DSP | 13 | 13 | 44.8%（VDot 占 12） |
| BRAM | 0 | 0 | 0% |
| IO | 7 | 7 | 10.4% / 67 |

- 时序（10 MHz 约束）：初版最小周期 9.616 ns（≈104 MHz）；可视化版 **11.575 ns
  （≈86.4 MHz）**，TNS 均为 0，余量巨大。
- 证据：初版 `docs/phase4/13_td_56_flow.log` / `14_td_56_phy_area.rpt` / `15_td_56_phy_timing.tsm`；
  可视化版 `18_td_visual_flow.log` / `19_td_visual_phy_area.rpt` / `20_td_visual_phy_timing.tsm`。
- 资源比 Yosys 估算（≈3.3K LUT4 等效）小很多：TD 把乘法器映射进了 DSP。

### 上板实测结果（2026-12-23，PotatoPie V4.3 实物）

**✅ 24/24 全部通过**——RTL→TD→比特流→JTAG→实物自检全链路闭环：

| 证据 | 初版结果 | 可视化版结果 |
|---|---|---|
| JTAG 下载 | AL-Link Mini，芯片校验 `EAGLE_S20_QFN88`，编程 100%（约 11 s） | 同左（19:24:22） |
| RGB LED | **白色**（R/G/B 全亮 = 通过；共阳 `led_rgb=000`） | 蓝灯逐条闪烁 ≈5 s → **白** |
| UART（COM8 / CH340 / 115200 8N1） | 14 字节：`VDOT 24/24 OK\n` | **1244 字节**：横幅 + 24 行逐条 `PASS` + `INT8 8/8 INT4 8/8 BNET 8/8` + `VDOT 24/24 OK`，FAIL 数=0 |

- 比特流 SHA256：初版 `47F7A97C…607DE7`；可视化版 `BACB738C…C9A83A`（完整值见证据文件）。
- 证据：`docs/phase4/16_board_bringup.log`（初版）、`17_board_uart_visual.log`
  （可视化版带时间戳全文）。
- 上板前修复的两个极性错误（`reset_n` 低有效、RGB 共阳取反，提交 `a535a4b`）
  经实物验证正确，见 `docs/fpga_anlogic.md` §7.7。

## 5. 边界

- 本分支已做到 **「Yosys 综合 + Verilator 仿真 + TD 5.6.4 综合/布局布线/比特流 +
  实物上板自检通过」**（2026-12-23，PotatoPie V4.3：白灯 + 串口 `VDOT 24/24 OK`，
  证据 `docs/phase4/16_board_bringup.log`）。
- JTAG 下载易失，断电丢失；常驻需烧 SPI Flash（尚未做）。
- RiscvTpu 上 FPGA 需先把 RTL 转成 Verilog-2001（Yosys 的 SV 前端不支持其 `return` 式
  function，见 `RiscvTpu/docs/06` D15），且需裁剪 MXU 列数与 TMEM/ACT 规模。
- LLM 只有 ≤8 MB 权重的小模型可行（Qwen2.5-0.5B 943 MiB 放不下）。
