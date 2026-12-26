# VDot RTL-to-GDS 后端物理实现报告

> 版本：v1.0（2026-12-26）  
> 设计对象：`VDot`（`rtl/verilog/VDot.v`）  
> 平台：ECOS Studio + ECC nightly `v0.1.0-nightly.20261224`  
> 工艺：ICS55（55 nm，icsprout55 9T SVT，nightly PDK `v1.10.103`）  
> 目标：100 MHz（10 ns）  
> 工作区：`/mnt/sdc/fecos/ecosstd/reports/vdot/vdot/ws_vdot_full`

## 1. 结论摘要

| 项 | 结果 |
|---|---|
| 流程状态 | **21/21 steps Success** |
| 总墙钟时间 | **44m48s** |
| 峰值内存 | **3122.51 MB** |
| Die Area | **42,683.4 µm²**（0.0427 mm²） |
| Core Area | **41,046.6 µm²** |
| Core Utilization | **43.04%** |
| 标准单元面积 | **17,666.88 µm²** |
| 实例数 | **8,720**（placed cells） |
| IO Pins / Nets | 400 / 8,115 |
| Setup WNS / TNS | **+2.448 ns / 0 ns，TIMING MET** |
| Hold WNS / TNS | **+0.100 ns / 0 ns，TIMING MET** |
| 目标频率 / 实现 Fmax | 100 MHz / **132 MHz** |
| 关键路径延迟 | 7.55 ns |
| DRC | **CLEAN，0 violations** |
| LVS | **MATCHED (Clean)** |
| 后布线 LEC | **Circuits are IDENTICAL** |
| Total Power | **0.7405 mW**（动态 0.7340 mW + 漏电 6.47 µW） |
| EMIR | 87,949/87,949 项评估，0 violations，覆盖 100% |
| 最终 GDS | `VDot_harden.gds`，15,423,092 B（约 15.4 MB） |
| 签核清单 | **65 pass / 0 blocked / 4 advisory warning / 1 unavailable** |

> 结论：`VDot` 模块在 55 nm ICS55 工艺、100 MHz 目标约束下完成了从 RTL 到 GDS 的完整物理实现，时序、DRC、LVS、LEC 均通过，GDS 已生成并可被 KLayout 打开。该结果是**模块级后端实现**，不是整颗香山 SoC 或 RiscvTpu 全系统的流片签核。

## 2. 输入与约束

| 项 | 值 |
|---|---|
| 顶层模块 | `VDot` |
| RTL | `rtl/verilog/VDot.v`（自包含，无外部 RTL 文件依赖） |
| 时钟端口 | `clk` |
| 约束文件 | `timing_constraints_template.tcl` |
| 目标频率 | 100 MHz（10 ns） |
| 工艺库 | ICS55 nightly `v1.10.103` |
| 流程预设 | `rtl2gds` |
| 跳过步骤 | `diff_opt` |
| LEC 引擎 | Kepler Formal |

综合前 RTL 规模（ECOS 综合报告 `synthesis_stat.json`）：

| 指标 | 数值 |
|---|---|
| 单元数 | 7,044 |
| 寄存器 | 356 个 `$_SDFF_PP0_` |
| 端口 | 14 个端口 / 400 port bits |
| 线网 | 6,583 wires / 7,477 wire bits |
| 估算晶体管 | 45,914+ |

综合单元构成：`$_NAND_` 2,999、`$_XOR_` 1,386、`$_AND_` 944、`$_XNOR_` 539、`$_OR_` 342、`$_ANDNOT_` 216、`$_ORNOT_` 145、`$_MUX_` 60、`$_NOR_` 51、`$_NOT_` 6、`$_SDFF_PP0_` 356。

## 3. 流程、工具与 21 步结果

### 3.1 流程编排

ECOS Studio 将 RTL-to-GDS 拆为 21 个可审计步骤，覆盖"综合 → 布局规划 → 布局 → 时钟树 → 合法化 → 时序优化 → 布线 → 填充 → 物理验证 → 提取 → STA → 功耗 → EMIR → Harden"。每一步都有独立的 `report/`、`checklist.json` 与输出产物。

### 3.2 各步骤结果

| # | 步骤 | 工具 | 运行时间 | 峰值内存 | 状态 |
|---|---|---|---|---|---|
| 01 | synthesis | Yosys | 2m03s | 782.16 MB | Success |
| 02 | pre_floorplan | ECC | 10s | 238.78 MB | Success |
| 03 | macro_placement | ECC | 9s | 239.15 MB | Success |
| 04 | post_floorplan | ECC | 12s | 288.93 MB | Success |
| 05 | preplace | Sizer | 55s | 130.78 MB | Success |
| 06 | placement | DreamPlace | 3m47s | 3122.51 MB | Success |
| 07 | diff_sizing | DreamPlace | 1m50s | 2264.46 MB | Success |
| 08 | cts | ECC | 52s | 645.49 MB | Success |
| 09 | legalization | DreamPlace | 34s | 877.01 MB | Success |
| 10 | timing_optimization | Sizer | 7m53s | 1758.54 MB | Success |
| 11 | routing | ECC | 1m06s | 754.12 MB | Success |
| 12 | filler | ECC | 51s | 780.22 MB | Success |
| 13 | lvs | ECC | 11s | 311.61 MB | Success |
| 14 | drc | ECC | 8s | 266.73 MB | Success |
| 15 | antenna_check | ECC | 6s | 175.05 MB | Success |
| 16 | post_route_lec | Kepler Formal | 3m20s | 811.58 MB | Success |
| 17 | rcx | ECC | 1m28s | 2495.42 MB | Success |
| 18 | sta | ECC | 3m23s | 1520.06 MB | Success |
| 19 | power_analysis | ECC | 12m25s | 1475.77 MB | Success |
| 20 | emir | ECC | 13s | 621.12 MB | Success |
| 21 | harden | ECC | 3m12s | 1477.98 MB | Success |

## 4. 物理设计结果

### 4.1 面积与利用率

| 指标 | 数值 |
|---|---|
| Die Area | 42,683.40 µm²（bbox 206.2 × 207.0 µm） |
| Core Area | 41,046.60 µm²（bbox 202.2 × 203.0 µm） |
| Core Utilization | 43.04% |
| Die Utilization | 41.39% |
| Effective Cell Density | 44.12% |
| Core Physical Occupancy | 45.49% |
| Die Physical Occupancy | 43.75% |
| Standard Cell Area | 17,666.88 µm² |
| Total Instances | 8,720 |
| IO Pins | 400 |
| Total Nets | 8,115 |
| Site / Row / Track / Layer | 3 / 145 / 14 / 20 |
| Routing Layer / Cut Layer | 7 / 7 |
| Cell Master / Via Rule | 2,355 / 48 |

### 4.2 时钟树

| 指标 | 数值 |
|---|---|
| 时钟树深度 | 2 级 |
| 时钟 buffer | 14 个（41.44 µm²） |
| 路径 buffer | 2 / 2（min / max） |
| 时钟线长 | 2,590.58 µm（最大 236.34 µm） |
| 时钟网络 | 15 nets |
| 最大时钟偏差 | 69.10 ps |
| 插入延迟 | 0.36 ns |

### 4.3 布线

| 指标 | 数值 |
|---|---|
| HPWL | 113,253.72 µm |
| 最终布线长度 | 133,795.99 µm |
| Via 数 | 26,568 |
| Global Route Overflow | 4 tracks |

## 5. 时序与多角分析

### 5.1 主结果

| 指标 | 数值 |
|---|---|
| 目标时钟周期 | 10 ns（100 MHz） |
| 实现 Fmax | **132 MHz** |
| Setup WNS / TNS | **+2.448 ns / 0 ns** |
| Hold WNS / TNS | **+0.100 ns / 0 ns** |
| 关键路径延迟 | 7.55 ns |
| 违例端点（Setup/Hold） | 0 / 0 |
| 最大转换/电容/扇出违例 | 0 |

### 5.2 多角 STA

| Corner | Setup WNS | Setup TNS | Hold WNS | Hold TNS | 状态 |
|---|---|---|---|---|---|
| TYP_25 / TYPICAL | 2.45 ns | 0 ns | 0.21 ns | 0 ns | PASS |
| MIN_m40 / Cworst | 2.90 ns | 0 ns | 0.11 ns | 0 ns | PASS |
| MIN_m40 / RCworst | 2.96 ns | 0 ns | 0.10 ns | 0 ns | PASS |
| MIN_m40 / Cbest | 2.97 ns | 0 ns | 0.10 ns | 0 ns | PASS |
| MIN_m40 / RCbest | 2.94 ns | 0 ns | 0.10 ns | 0 ns | PASS |

> 说明：此前独立 OpenSTA 对 ICSprout55 网表的 pre-layout 分析得到最长路径 1.98 ns、估算 fmax ≈ 495 MHz（理想时钟、无线负载、TT 单角），该数字不是签核结果。本报告采用 ECOS 后端带寄生 RCX、多 corner、布线后 STA 的结果：100 MHz 约束下 Setup/Hold 均收敛，实现 Fmax 132 MHz。

## 6. 物理验证与签核

### 6.1 DRC

- 结果：**CLEAN，0 violations**。
- 报告：`14_drc_ecc/report/drc.db.rpt`。
- 检查对象：最终布线 + filler 后的 DEF/LEF。

### 6.2 LVS

| 项 | NETLIST | DEF | Difference |
|---|---:|---:|---:|
| IO（不含 PG） | 400 | 400 | 0 |
| Instance | 21,893 | 21,893 | 0 |
| Net | 8,115 | 8,115 | 0 |

连接性：Routing 8,115/8,115 连通（0 open / 0 short）；Power VDD 与 VSS 均 21,893/21,893 连通。**MATCHED (Clean)**。

### 6.3 后布线 LEC

- 结果：`Circuits are IDENTICAL`（`16_post_route_lec_kepler_formal/report/equiv_status.rpt`）。
- 说明：布局布线后的网表与综合后参考网表逻辑等价。

### 6.4 RCX

- 输出各 corner 的 SPEF，覆盖检查通过（`quality.rcx.corner_coverage`、`quality.rcx.spef_parse_health` 均 pass）。
- 报告：`17_rcx_ecc/report/rcx.db.rpt`。

### 6.5 功耗

| 项 | 数值 |
|---|---|
| Total Power | **0.7405 mW** |
| Cell Internal Power | 382.27 µW |
| Net Switching Power | 351.77 µW |
| Total Dynamic Power | 734.04 µW |
| Cell Leakage Power | 6.4662 µW |
| 时钟网络占比 | 35.89% |
| 组合逻辑占比 | 59.69% |
| 寄存器占比 | 4.42% |

工作电压 1.2 V。报告：`19_power_analysis_ecc/report/power_analysis.rpt`。

### 6.6 EMIR

| 项 | 数值 |
|---|---|
| 评估项 | 87,949 / 87,949 |
| Violations | 0 |
| 覆盖率 | 100% |
| 未映射 PG pin | 0 |
| 无完整接触的电源 | 0 |
| 总显式电源功耗 | 0.7405 mW |

报告：`20_emir_ecc/report/ir.rpt`、`em.rpt`、`em_summary.csv`、`supply_coverage.rpt`。

> 口径：EMIR 使用打包的占位工艺文件，IR/EM 数值不作为 foundry 签核数据；该步骤在签核清单中为 advisory warning。

### 6.7 天线检查

- 结果：签核清单中 `quality.antenna.clean` 为 **unavailable**；原因是加载的工艺 LEF 中没有天线规则（`antenna_signal_net_count=0`、`antenna_gate_pin_count=0`），因此无法完成天线违例分析。
- 对应 2 个 advisory warning：`quality.antenna.coverage` 与 `flow.antenna_check.completed`。
- 处理：作为未覆盖项显式披露，不宣称天线签核通过。

### 6.8 签核清单汇总

| 状态 | 数量 | 说明 |
|---|---:|---|
| pass | **65** | 产物、时序、DRC、LVS、LEC、RCX、功耗、EMIR、Harden 等 |
| blocked | **0** | 无阻塞项 |
| warning | **4** | 天线覆盖 ×2、EMIR 工艺数据 ×2（均 advisory） |
| unavailable | **1** | 天线违例分析（缺天线规则） |

## 7. 最终 GDS 与可视化

![VDot 最终版图（VDot_harden.png）](docs/submission/images/backend_layout.png)

![KLayout 打开 VDot_harden.gds](docs/submission/images/backend_klayout_gds.png)

![ECOS Studio 21/21 全流程](docs/submission/images/backend_gui_21.png)

最终 GDS 信息：

| 项 | 值 |
|---|---|
| 文件 | `21_harden_ecc/output/VDot_harden.gds` |
| 大小 | 15,423,092 B |
| SHA256 | `36c94d6713d1e86f2cbece21f9b218cf4e48f675914a83a6ad7e15b612315038` |
| 伴随文件 | `VDot_harden.lef`、`VDot_harden.lib`、`VDot_harden.png` |
| 读取工具 | KLayout 0.28.16 / 0.30.14 |

## 8. 过程中修复的问题

### 8.1 Placement 失败：`KeyError: getpwuid(): uid not found: 1008`

- 现象：GUI 容器以宿主机 UID 1008 运行，但容器 `/etc/passwd` 无该 UID，DreamPlace 调用 `getpwuid` 失败。
- 修复：`Dockerfile.live` 按 `HOST_UID/HOST_GID` 创建用户；`run-gui-live.sh` 在 UID 缺失时自动重建镜像。
- 结果：placement 重试成功（3m47s）。

### 8.2 RCX 失败：nightly PDK 缺少 process 文件

- 现象：nightly ECC 的 ICS55 v1 RCX 配置要求 `pdk/corners/{TYP,RCbest,RCworst,Cbest,Cworst}.itf`、对应 `.captab` 与 `ICsprout_55LLULP_1P6M_5lc_V1p1_cell.map`，但 nightly PDK `v1.10.103` 未提供。
- 修复：从 PDK v2 `techfile/` 提供 ITF/captab，并建立 v1 LEF 到 ITF 的层映射（`MET1→M1 ... MET5→M5, T4M2→TM, RDL→RDL, VIA1→V1 ... T4V2→TV, RV→RV`）；同时把文件补到 nightly PDK 的 `pdk/corners/`。
- 结果：RCX 成功（1m28s），后续 STA、Power、EMIR、Harden 全部完成。

## 9. 复现入口

```bash
cd /mnt/sdc/fecos/ecosstd/platform
make gui-live            # 启动浏览器 GUI（http://127.0.0.1:6080/vnc.html）
make gds-view            # 用 KLayout 打开 VDot 最终 GDS
```

工程目录：`/mnt/sdc/fecos/ecosstd/reports/vdot/vdot`  
完整工作区：`ws_vdot_full`（21/21 Success）  
快速综合工作区：`ws_vdot`（Synthesis-only，Success）

核心命令（在工程目录内）：

```bash
ecc check
ecc run --workspace ws_vdot_full --from synthesis --to harden
ecc signoff inspect --workspace ws_vdot_full
```

## 10. 证据清单

| 类别 | 文件 |
|---|---|
| 设计摘要 | `signoff/VDot_design_summary.txt` |
| 签核清单 | `home/checklist.json`（65 pass / 0 blocked / 4 warning / 1 unavailable） |
| QoR | `home/qor_report.json` |
| 综合 | `01_synthesis_yosys/report/synthesis_stat.json`、`synthesis_check.rpt` |
| DRC | `14_drc_ecc/report/drc.db.rpt` |
| LVS | `13_lvs_ecc/report/lvs.rpt` |
| LEC | `16_post_route_lec_kepler_formal/report/equiv_status.rpt` |
| RCX | `17_rcx_ecc/report/rcx.db.rpt` |
| STA | `18_sta_ecc/report/sta.db.rpt` |
| 功耗 | `19_power_analysis_ecc/report/power_analysis.rpt` |
| EMIR | `20_emir_ecc/report/{ir,em}.rpt`、`em_summary.csv` |
| Harden | `21_harden_ecc/output/VDot_harden.gds`、`.lef`、`.lib`、`.png` |
| 截图 | ECOS GUI 21/21、KLayout 打开 GDS |
| 过程日志 | `reports/vdot-synthesis.log`、`vdot-full-synthesis.log`、`vdot-placement-retry.log`、`vdot-rcx-retry4.log`、`vdot-resume-after-rcx.log` |

## 11. 边界

1. 对象为 `VDot` 模块，不是香山 SoC、RiscvTpu 全系统或含 IO/封装的全芯片。
2. 未做 IO pad ring、封装、模拟 IP、全芯片电源网络与 foundry 级天线/EM 签核。
3. 天线规则缺失导致天线检查 unavailable；EMIR 使用占位工艺文件。
4. 100 MHz 为目标约束；132 MHz 为当前实现 Fmax，不等于芯片规格或流片保证。
5. GDS 已生成且可读，但未做 tape-out、未做 silicon validation。
