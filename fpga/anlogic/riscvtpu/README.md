# RiscvTpu FPGA 变体（EG4S20NG88）— 2026-12-24 进展

## 1. 做了什么

| 文件 | 内容 |
|---|---|
| `tpu_pkg_fpga.sv` | RiscvTpu `tpu_pkg.sv` 的 FPGA 变体：`MCOLS 8→2`、`ACT_BLOCKS 32→8`、`TMEM_WORDS 16384→4096` |
| `build_fpga_rtl.sh` | sv2v 把 FPGA 变体 RTL 转成 Verilog-2001（2512 行） |

## 2. 仿真结果（Verilator）

用 FPGA 变体 RTL + `RiscvTpu/sim/tb_tpu.cpp`（`tpu_sim_top`）跑现有用例：

| 用例 | 结果 |
|---|---|
| `bf16_1x1_k32.case` | ✅ **3/3 PASS** |
| `tern_2x4_k70.case` | ❌ 4 fails（用例按 MCOLS=8 / TMEM 16384 生成） |
| `chk_i8.case` | ❌ 515 fails（同上） |

→ **功能上 MCOLS=2 变体可跑（m=1 通过）**；用例需按缩减参数重新生成（m ≤ 2、tmem 地址 < 4096、act block < 8）。

## 3. 综合（Yosys）

`read_verilog + hierarchy + proc` 在 MCOLS=2 变体上 > 8 分钟仍未完成（`tpu_pkg` 的 fp32 模拟函数在 MXU 里被展开）。
→ **本机 Yosys 无法在合理时间内综合**；需要商业综合工具，或把 MXU 的 fp32 路径替换成整数近似/查表。

## 4. 结论

- **未闭环**：RiscvTpu 上 FPGA 的 RTL 变体已能做 Verilator 仿真（小 m 通过），但综合未过（Yosys 太慢）。
- 下一步：① 用商业综合（或先只综合 MXU 的整数路径）；② 按缩减参数重生成用例；③ 写 FPGA 顶层（描述符 FSM + UART）。

## 5. 2026-12-25 再试（全部超时）

| 尝试 | 结果 |
|---|---|
| 极限缩小（D=16、MCOLS=1、ACT_BLOCKS=2、TMEM=1024） | read_verilog 120s 未完成 |
| fp 函数桩（`tpu_pkg_fpga_int.sv`） | 300s 超时 |
| MXU 的 fp8_dot/bf16_dot/sparse_expand 桩 | 200s 超时 |
| `read_verilog -defer` | 卡在 AST derive（tpu_mxu） |

→ 阻塞于 Yosys 0.52 前端；需要商业综合工具或重写 MXU 结构。

## 6. 2026-12-25 重写尝试（4 步，仍未通过）

- `grp_sum` 无分支化 → 超时
- `grp_sum` 提到模块级数组 → 超时
- `i8_block` 内联 + `wb_exp` 组合 → 超时
- always_ff 局部变量提升 → 超时

诊断：Yosys 卡在 `proc_mux`（17,280 单元）。WIP：`tpu_mxu_ys_wip.sv`。

## 7. 2026-12-25 拆分成功

MXU 拆成 `tpu_mxu_gs` / `tpu_mxu_i8` / `tpu_mxu_i4` / `tpu_mxu_fp` 四个子模块后：
- Yosys 可综合 `tpu_mxu`（1299 单元）和 `tpu_top`（9395 单元，int 桩包）
- 功能验证：difftest 28/28、regress 87/87（拆分后等价）
- `tpu_mxu_fp` 仍慢（fp32 函数链）
