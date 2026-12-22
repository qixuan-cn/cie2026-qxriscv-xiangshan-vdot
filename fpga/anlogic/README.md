# fpga/anlogic —— 安路低端 FPGA 实物验证（al_fpga 分支）

目标器件：**EG4S20CG324**（EAGLE 4，19,600 LUT4 / 29 DSP / 1088 Kbit eRAM / 内置 2M×32 SDRAM）。
只做 VDot 时可换 EG4X15BG256。

## 文件

| 文件 | 说明 |
|---|---|
| `gen_rom.py` | 用黄金模型 `tests/ref_vdot.py` 生成 24 条测试向量 |
| `vdot_rom.v` | 生成的向量 ROM（vs1/vs2/mode/期望 vd） |
| `uart_tx.v` | 8N1 UART 发送器（`DIV = CLK_HZ/BAUD`） |
| `vdot_anlogic_top.v` | 顶层：VDot + ROM + UART + 自检 FSM |
| `tb_vdot_anlogic.v` | Verilator 自检平台 |
| `synth_anlogic.ys` | Yosys 综合脚本 |
| `vdot_anlogic.adc` | 管脚约束模板（TD 用，需按板子填） |

## 1. 仿真（本机可跑）

```bash
cd <repo>
python3 fpga/anlogic/gen_rom.py
.tools/verilator/bin/verilator --binary --timing -Wno-fatal \
    --top-module tb_vdot_anlogic --Mdir build/anlogic_tb -o Vtb \
    fpga/anlogic/tb_vdot_anlogic.v fpga/anlogic/vdot_anlogic_top.v \
    fpga/anlogic/uart_tx.v fpga/anlogic/vdot_rom.v rtl/verilog/VDot.v
./build/anlogic_tb/Vtb
# 期望输出：VDOT 24/24 OK
```

## 2. 综合（本机可跑，Yosys）

```bash
cd fpga/anlogic
../../.tools/yosys/usr/bin/yosys -s synth_anlogic.ys
# 产出 ../../build/anlogic/vdot_anlogic_top.{json,edif} + 资源报告
```

实测（Yosys 0.52）：≈ 4.0K LUT4 / 772 FF / 8 DSP，约占 EG4S20 的 20% / 4% / 28%。

## 3. 上板（需要安路 TD）

1. 安装安路 **TD（TangDynasty）**（官网下载；Windows 版为主，部分版本提供 Linux）。
2. 新建工程，器件选 `EG4S20CG324`（或实际板载型号）。
3. 添加文件：`rtl/verilog/VDot.v`、`vdot_rom.v`、`uart_tx.v`、`vdot_anlogic_top.v`，
   顶层 `vdot_anlogic_top`。
4. 添加约束 `vdot_anlogic.adc`（**按实际板卡填管脚**：clk / reset / uart_tx / led / done）。
5. 设置 `DIV = CLK_HZ / BAUD`（默认 434 = 50 MHz / 115200）。
6. 综合 → 布局布线 → 生成比特流 → 用 TD Programmer 下载。
7. 串口（115200 8N1）应看到 `VDOT 24/24 OK`。

> 也可以只用 Yosys 出 EDIF 再交给 TD 做布局布线：`synth_anlogic.ys` 已产出
> `build/anlogic/vdot_anlogic_top.edif`。

## 4. 板级适配（EG4S20NG88 / PotataPie 4.3）

| 项 | 做法 |
|---|---|
| 器件 | TD 选 EG4S20NG88（19,600 LUT4 / 29 DSP / 64 BRAM9K，TD 6.2.1 支持） |
| 时钟 | DIV = CLK_HZ/115200：24 MHz→208、50 MHz→434、100 MHz→868 |
| 复位 | **可不接**（顶层自带 256 拍上电自动复位）；接按键也可以 |
| UART | 有 USB-UART 就接 uart_tx；没有就只看 LED |
| LED | led[3:0] = 通过数低 4 位（24 → 4'b1000） |
| 管脚 | 按原理图填 vdot_anlogic.adc |

只需要 7–8 个引脚：clk、reset（可省）、uart_tx、led[3:0]、done（可省）。
Phase A（VDot 自检）**不需要 SDRAM**；Phase C 的小模型 LLM 才需要。

## 5. 边界

- 本分支目前**只到「综合 + Verilator 仿真」**，尚未上板（本机无板卡、无 TD）。
- RiscvTpu 上 FPGA 需先把 RTL 转成 Verilog-2001（Yosys 的 SV 前端不支持其 `return` 式
  function，见 `RiscvTpu/docs/06` D15），且需裁剪 MXU 列数与 TMEM/ACT 规模。
- LLM 只有 ≤8 MB 权重的小模型可行（Qwen2.5-0.5B 943 MiB 放不下）。
