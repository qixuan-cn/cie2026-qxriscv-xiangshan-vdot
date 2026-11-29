# 09 开源 PHY 与 HBM 控制器集成方案

> 本文对应「用开源项目健全真实 PCIe PHY 与 HBM 控制器，并与项目整体无缝
> 衔接」这一工程项。所有结论均以实际可拉取、可编译、可仿真的开源代码为准，
> 不夸大能力边界。

## 0. 口径边界（务必先读）

- 本项目 V2 为**仿真级实现**：无 PDK 面积/时序、无真实 PCIe PHY、无真实
  HBM PHY。
- 78.6–196 TOPS 为**设计目标**，当前实现约为其 **1/8**；签核与 PHY 集成
  为后续工程项。
- **开源界不存在可直接流片的 PCIe Gen4 x16 PHY，也不存在 HBM2e PHY。**
  PCIe 侧最完整的开源实现是 Gen1 x1 软 EndPoint；HBM 侧只有周期级 DRAM
  模型（ramulator2）与控制器数字接口，PHY 始终是厂商/晶圆厂硬 IP。
- 因此本次集成的定位是：**用开源代码补齐可仿真的协议栈与控制器前端，并把
  接口契约固定下来**，使后续替换为真实 PHY/控制器 IP 时上层（tile、CSR、
  DMA、驱动）零改动。

## 1. 选型结论

| 方向 | 选用项目 | 许可证 | 固定 commit | 说明 |
|------|----------|--------|-------------|------|
| PCIe 协议栈 | chili-chips/**openCologne-PCIE** | BSD-3-Clause / CC-BY-SA | `970daae6…` | Gen1 x1 软 EP，含 TL/DLL/MAC + PIPE + `openSERDES_BFM`，REUSE 合规 |
| PCIe SOC 适配 | 本项目 `tpu_pcie_tlp_bridge` | 随本项目 | — | TLP AXI-Stream ↔ `cfg_*`/BAR0 AXI4-Lite |
| HBM 控制器前端 | 本项目 `tpu_hbm_dfi_ctrl` | 随本项目 | — | DFI 5.0 子集，端口兼容 `tpu_hbm2e` |
| HBM PHY（仿真） | 本项目 `tpu_hbm_dfi_model` | 随本项目 | — | 行为级 DFI 从设备（固定读延迟） |
| HBM 周期精准 PHY（仿真） | 本项目 `tpu_hbm_dfi_phy_cycle` | 随本项目 | — | FAMSE 风格：行缓冲 + 时序代价 + 刷新 + 频率倒挂（路径 A） |
| HBM 性能后端（可选） | CMU-SAFARI/**ramulator2** | MIT | `7bead6cb…` | 周期级 HBM2/2E 模型，可替换行为模型 |
| DFI 验证方法学参照 | OpenXiangShan/**YuQuan** | Mulan PSL v2 | `1d758b7d…`(V0.9) | DFI 3.1 + DDR4；提供 TinyPHY/FAMSE 三层验证思路 |

未采用的候选与原因：

- **PCIe**：开源社区无 Gen3/Gen4 完整控制器+PHY；openCologne 是当前唯一
  接口清晰、可直接在 PIPE 上替换、且许可证宽松的端到端软 EP。
- **HBM**：SmartDV / NWL 的 HBM2e 控制器与 PHY 为商业授权；PULP Occamy
  的 HBM 子系统绑定晶圆厂 PHY，不可独立复用。故控制器前端自研、PHY 用
  行为模型，性能后端可选 ramulator2。

### 1.1 已评估的两个候选（定位不同，均不纳入当前仿真流）

| 项目 | 许可证 | 实质 | 结论 |
|------|--------|------|------|
| **litepcie** | BSD-2-Clause | Migen/LiteX 生成的 PCIe 核（TLP/MSI-X/DMA/MMAP + Linux 驱动）；PHY 主要复用 Xilinx/Intel **PCIe 硬核**，`SoftPCIEPHY` 为 2026-11 起 WIP | **FPGA 原型路径**选用；非 ASIC/仿真流可插拔件 |
| **DRAM-Bender** | MIT | FPGA 可编程 DRAM 测试基础设施，支持 DDR4 DIMM 与 **HBM2（Alveo U50）** | **真机 HBM2 表征平台**；非通用控制器、不可 RTL 集成 |

- **litepcie 不能进当前仿真流的原因**：它用 Migen/Python 生成 Verilog，依赖
  LiteX/LiteICLink 与具体 FPGA 收发器原语（GTP/GTX/GTY/ECP5/Gowin/
  GateMate），并需要 Vivado/Quartus；无法用 `verilator --lint-only` 直接
  检查，也无法与现有 C++ TB 联动。其 `SoftPCIEPHY` 是 FPGA 收发器上的软
  PHY（Gen1/Gen2 8b/10b，UltraScale+ GTY 可到 Gen3 x8），**不是模拟/ASIC
  PHY，也不到 Gen4**。
- **DRAM-Bender 不能做控制器的原因**：它是面向 RowHammer/表征研究的**可
  编程内存测试平台**（自带 ISA/GPR），非高带宽通用 HBM 控制器；板级/厂商
  绑定（Alveo U200/U50、Bittware XUSP3S/XUPP3R/XUPVVH），依赖 Xilinx
  DDR4/HBM2 硬控制器 IP，Vivado 2018.2–2020.2 锁定，Verilog 与引脚/IP 强
  耦合。

两者的固定 commit 与拉取方式见 [third_party/README.md](../third_party/README.md)。
FPGA 原型路径与 litepcie 的对接契约见本文第 8 节。

## 2. PCIe 集成架构

```
  主机(host)                       openCologne-PCIE                   本项目
 ┌──────────┐   PIPE    ┌─────────────────────────────┐   TLP AXI-Stream   ┌──────────────────────┐
 │ Root     │◄─────────►│ MAC + DLL + TL + SerDes BFM  │◄──────────────────►│ tpu_pcie_tlp_bridge  │
 │ Complex  │           │ (Gen1 x1, PIO)              │  m_axis_rx/s_axis_tx│                      │
 └──────────┘           └─────────────────────────────┘                     └──────────┬───────────┘
                                                                                      │ cfg_* + BAR0 AXIL
                                                                          ┌───────────▼───────────┐
                                                                          │ tpu_pcie_top          │
                                                                          │  ├ tpu_pcie_ep (CFG)  │
                                                                          │  └ tile/CSR/DMA/MSI-X │
                                                                          └───────────────────────┘
```

- openCologne 原本在两条 TLP 流后接 eduBOS5 软核（`soc_top`）。本项目用
  `tpu_pcie_tlp_bridge` 替换 `soc_top`，把 TLP 直接落到既有寄存器接口，
  从而**复用**配置空间、CSR、命令队列与 MSI-X，无需改 tile 与驱动。
- TLP 流格式遵循 openCologne `trn_rx` 约定：每拍 64-bit，DW0 在
  `tdata[31:0]`、DW1 在 `tdata[63:32]`，`tkeep` 恒 `8'hFF`，`tlast` 标记
  一个 TLP 末拍；3DW 头占 2 拍、4DW 头占 2 拍且 payload 从第 3 拍起。
- 桥支持的闭环：`MRd/MWr`（3DW/4DW）、`CfgRd0/CfgWr0`、读生成 `CplD`、
  不支持/越界生成 `UR Completion`；`MWr/CfgWr` 无完成，符合 PCIe 语义。

### 2.1 无缝封装

`rtl/integ/tpu_pcie_open_wrap.sv` 把「TLP 桥 + `tpu_pcie_top`」封成一个
可综合顶层：对外只暴露 TLP AXI-Stream、`hm_*`（主机内存）、DMA AXI4 主口、
`m_*`、后门、ECC、act/tm、MSI-X 与调试计数。上层看到的是一个**标准 PCIe
端点**；把 openCologne 的 PIPE 侧接到真实或仿真 SerDes 即可。

## 3. HBM 集成架构

```
   tile/L2 ──64B flit req/rd/wr──► tpu_hbm_dfi_ctrl ──DFI 5.0 子集──► tpu_hbm_dfi_model
                (端口兼容 tpu_hbm2e)   (自有控制器前端)                 (行为 PHY；可换厂商硬 IP)

   性能评估替换：                                     └──► tpu_hbm_dfi_phy_cycle
                                                          (FAMSE 风格周期精准 PHY)
                                                          └─► hbm_perf_backend (可选 ramulator2)
```

- `tpu_hbm_dfi_ctrl` 对外请求/读/写端口与 `rtl/v2/tpu_hbm2e.sv` **完全
  兼容**，可直接替换；内部把每个 64 B flit 翻成一次 `ACT + RD/WR` 的
  合法 DFI 命令序列。
- `tpu_hbm_dfi_model` 是 DFI 从设备行为模型：`ACT` 锁存 bank/row，`WR` 按
  `wrdata_mask` 落盘，`RD` 经固定 `LAT` 返回 `dfi_rddata_valid/dfi_rddata`。
- 地址映射（与 `tpu_hbm2e` 一致）：`line=addr[19:10]`、`chan=addr[9:8]`、
  `bank=addr[13:10]`、`row=addr[27:14]`；burst 时第 `i` 个 flit 地址
  `+i*1KB`（line 粒度 1 KB）。
- 调度：每通道独立读写队列（深度 `QD`）、轮转授权、**读优先**、队列满反压；
  队列在**请求完成时**出队，使 `full_q` 反映「在飞 + 排队」深度，反压语义
  与参考实现一致。
- **周期精准替换件**：`tpu_hbm_dfi_cycle_top` 保持与 `tpu_hbm_dfi_top` 相同的
  外部端口，仅把 PHY 换成 `tpu_hbm_dfi_phy_cycle`，并额外输出
  `phy_ref_cnt/phy_row_hit/phy_row_miss/phy_cycles`；详见第 10 节路径 A。

### 3.1 与真实 HBM 的差距（明确说明）

`tpu_hbm_dfi_ctrl` + `tpu_hbm_dfi_model` **不是**可流片的 HBM2e 控制器：

- 无 `tCK/tRCD/tRP/tRAS/tFAW` 等时序、无 refresh、无 bank group/伪通道拆分；
- 无行命中合并与重排调度；
- 无 ECC、无 DQ 训练。

这些属于真实控制器 IP 的时序/调度部分。本方案的贡献是**固定 DFI 接口
契约**：后续把 `tpu_hbm_dfi_model` 换成厂商 HBM PHY 时，控制器前端与上层
无需改动；需要评估调度/带宽时，可用 ramulator2 作为周期级后端。

## 4. 时钟、复位与集成点

- 全链路单时钟 `clk`/`rst_n`（1:1 DFI，便于行为仿真）；真实 PHY 集成时
  在 DFI 边界插入 PHY 时钟域与 `dfi_init_done` 握手。
- PCIe：`tpu_pcie_open_wrap` 对外 TLP 流可直接接 openCologne 的
  `m_axis_rx/s_axis_tx`；`s_axis_tx_tready` 由对端给出。
- HBM：`tpu_hbm_dfi_top` 对外端口与 `tpu_hbm2e` 同构，替换处只改例化名。

## 5. 验证

新增 `scripts/integ_phy_test.sh`，一次构建并运行三套仿真：

1. `tb_pcie_tlp`（`sim/integ/tb_pcie_tlp.cpp`）：
   配置空间身份/能力 → BAR0 尺寸探测 → MSI-X 使能/屏蔽 → BAR0 `MRd`
   （3DW/4DW）→ `MWr` 队列配置 → NOP 全链路 → `CQ`/MSI-X 向量 → TLP 统计。
   结果：**PASS**。
2. `tb_hbm_dfi`（`sim/integ/tb_hbm_dfi.cpp`）：
   DFI 初始化 → 地址交织/写 → 读回 → 4-flit 突发 → 反压 → 读优先。
   结果：**PASS（0 failures）**。
3. `tb_hbm_dfi_cycle`（`sim/integ/tb_hbm_dfi_cycle.cpp`）：
   同一控制器 + 周期精准 PHY，执行上述功能项，并追加行缓冲命中与性能采样
   （`hbm_perf_backend.h`）。结果：**PASS（0 failures）**；实测样例
   `cycles=467, rd=1472B, wr=1472B, act=46, ref=28, row_hit=23, miss=1`，
   行命中率 95.8%。该数字仅用于自检与口径演示，**不是芯片性能结论**。

三套均纳入 `scripts/lint.sh`（Verilator `-Wall`）静态检查，集成目标全部
`clean`。

## 6. 风险与后续

| 项 | 现状 | 后续 |
|----|------|------|
| PCIe 速率/宽度 | Gen1 x1 PIO（开源上限） | 换商业 PCIe 控制器+PHY；TLP 桥可复用 |
| HBM 时序签核 | 未做 | 接厂商控制器 IP，补时序约束与 STA |
| HBM PHY | 行为模型 | 集成厂商/晶圆厂 HBM PHY 硬 IP |
| 面积/功耗 | 未评估 | PDK 就绪后做综合与签核 |
| TOPS | 约设计目标 1/8 | 通过扩充阵列/频率逐步逼近 |

## 7. 许可证与合规

- openCologne-PCIE：BSD-3-Clause（RTL）/ CC-BY-SA（文档），文件级 REUSE
  合规；本仓库不 vendor 其源码，仅提供 `third_party/fetch.sh` 按固定
  commit 拉取。
- ramulator2：MIT。
- litepcie：BSD-2-Clause（允许闭源），仅用于 FPGA 原型路径。
- DRAM-Bender：MIT，仅用于真机 HBM2 表征，不复制其 RTL 进本仓库。
- YuQuan：Mulan PSL v2（宽松、可商用），仅作**方法学参照**与路径 B 的
  独立上游工程，不复制其 RTL。
- UberDDR4：**GPL-3.0**。因 GPL 的传染性，**不链接、不分发**到本项目任何
  交付物；仅作为独立克隆的对照/上板工程使用（路径 B）。
- 本项目的 `rtl/integ/*` 为自研代码，随本项目许可证发布。

## 8. FPGA 原型路径与 litepcie 对接契约

当前仿真流用 openCologne；进入 **FPGA 上板（Alveo/UltraScale+）** 阶段时，
用 litepcie 提供真实端点（Gen3 x16 硬核 + SG-DMA + Linux 驱动），复用
本项目的配置空间/CSR/队列/MSI-X 与 tile。对接只在**端点前端**替换，tile
及其以上零改动。

### 8.1 分层与替换点

```
FPGA 原型：
  litepcie(硬核 PHY + TLP/DLL/DMA) ──AXI-Stream/Wishbone──► tpu_pcie_tlp_bridge ──cfg_*/BAR0──► tpu_pcie_top ──► tile
仿真（现状）：
  openCologne(BFM PHY + TLP/DLL)   ──TLP AXI-Stream──────► tpu_pcie_tlp_bridge ──cfg_*/BAR0──► tpu_pcie_top ──► tile
```

两种前端在 `tpu_pcie_tlp_bridge` 的 **TLP AXI-Stream 边界**汇合，故桥与
以下全部逻辑（`tpu_pcie_top`、CSR、命令队列、DMA、MSI-X、tile）**完全
复用**。

### 8.2 TLP 流契约（桥的北向接口，需满足）

| 信号 | 方向 | 含义 |
|------|------|------|
| `m_axis_rx_tdata[63:0]` | in | 主机→EP TLP：DW0 在 `[31:0]`、DW1 在 `[63:32]` |
| `m_axis_rx_tkeep[7:0]` | in | 恒 `8'hFF`（整拍有效） |
| `m_axis_rx_tlast` | in | 一个 TLP 的末拍 |
| `m_axis_rx_tvalid/tready` | in | 反压握手 |
| `s_axis_tx_tdata[63:0]` | out | EP→主机 TLP（完成包），格式同上 |
| `s_axis_tx_tkeep[7:0]` | out | 恒 `8'hFF` |
| `s_axis_tx_tlast` | out | TLP 末拍 |
| `s_axis_tx_tvalid/tready` | out | 握手 |
| `cfg_*` | 桥内部 | 已由桥翻译到 `tpu_pcie_top`，不对外 |

桥已实现：`MRd/MWr`（3DW/4DW）、`CfgRd0/CfgWr0`、读生成 `CplD`、不支持/
越界生成 `UR Completion`；`MWr/CfgWr` 无完成。只要前端产出的 TLP 流符合
上表，即可无缝替换。

### 8.3 迁移步骤（上板时）

1. 用 `third_party/fetch.sh litepcie` 拉取固定 commit。
2. 在 LiteX 目标里例化 litepcie，获得其 AXI-Stream（或 Wishbone）TLP 前端；
   若为 Wishbone，用一个薄的 `Wishbone→AXI-Stream` 适配层（仅搬 64-bit
   数据 + `tlast`）接到桥的 `m_axis_rx/s_axis_tx`。
3. 桥、`tpu_pcie_top`、CSR/队列/DMA/MSI-X、tile 原样复用。
4. 驱动侧由 litepcie 的 Linux 驱动提供字符设备/DMA，用户态用现有
   `drv/tpu_uapi.h` 的寄存器与描述符布局访问。

> 注意：litepcie 的 `SoftPCIEPHY` 仍在 WIP，上板优先用器件 PCIe 硬核 +
> litepcie 的 TLP/DMA 层；其软 PHY 可作为无硬核 FPGA 的备选，但不属于
> ASIC 路径。

## 9. HBM 真机表征路径（DRAM-Bender）

若需在真实 HBM2 器件上校核命令/时序/带宽，可在 **Alveo U50** 上用
DRAM-Bender 作为外部表征平台：它直接驱动 HBM2 硬控制器，暴露可编程命令
级接口。该平台**不参与 RTL 集成**，仅用于：

- 验证 HBM2 命令序列（ACT/RD/WR/PRE）与实际器件行为的一致性；
- 采集带宽/延迟数据，反标到 `tpu_hbm_dfi_ctrl` 的调度参数；
- 与 ramulator2 的周期级模型做交叉校准。

> 边界：DRAM-Bender 面向内存测试研究，非高带宽通用控制器，且绑定特定
> 板卡与 Vivado 版本；不改变「开源无 HBM2e PHY」的结论。

## 10. DFI 验证方法学：路径 A（已落地）/ B / C（规划）

### 10.0 参照 YuQuan 的三层验证

香山「玉泉」（OpenXiangShan/YuQuan）用三层验证把 DDR 控制器从功能级推向
签核前评估：**MCSim**（时序对齐 RTL 的性能仿真）→ **TinyPHY**（DFI 功能级
PHY）→ **FAMSE**（周期精准、含真实时序延迟与 CDC/频率倒挂的 PHY 仿真）。
其开源部分为 MCSim 与 TinyPHY，FAMSE 计划后续开源。

本项目映射如下：

| 层次 | YuQuan | 本项目对应件 | 状态 |
|------|--------|--------------|------|
| 时序对齐 RTL 的性能仿真 | MCSim | `tests/` 性能模型 + ramulator2 适配位 | 规划（路径 A 的下一跳） |
| DFI 功能级 PHY | TinyPHY | `tpu_hbm_dfi_model` | **已实现** |
| 周期精准 PHY | FAMSE | `tpu_hbm_dfi_phy_cycle` | **路径 A 本轮实现（简化版）** |

**关键前提**：YuQuan 是 **DDR4 + DFI 3.1**，本项目是 **HBM2e + DFI 5.0
子集**。两者数据宽度、bank 结构、刷新与训练序列均不同，**代码不可直接
复用**；可借鉴的是「把控制器验证拆成功能级/周期级/性能级三层」的方法学，
以及「命令管理 + 时序参数化」的组织方式。

### 10.1 路径 A：DFI 5.0 周期精准 PHY（本轮已实现）

#### 10.1.1 目标

在不改控制器 RTL、不改对外端口的前提下，给 `tpu_hbm_dfi_ctrl` 换一个
**会体现时序代价的 PHY 从设备**，使集成仿真能回答三个问题：

1. 行缓冲命中/换行对读延迟与带宽的影响有多大；
2. 周期性刷新占用的带宽比例；
3. PHY 工作频率低于 DFI 时钟（频率倒挂）时的吞吐折损。

#### 10.1.2 组件与文件

| 文件 | 作用 |
|------|------|
| `rtl/integ/tpu_hbm_dfi_phy_cycle.sv` | FAMSE 风格周期精准 PHY 从设备 |
| `rtl/integ/tpu_hbm_dfi_cycle_top.sv` | `tpu_hbm_dfi_ctrl` + 周期 PHY，端口与 `tpu_hbm_dfi_top` 同构 |
| `sim/integ/hbm_perf_backend.h` | 性能采样结构 + 解析式参考后端 + ramulator2 适配位 |
| `sim/integ/tb_hbm_dfi_cycle.cpp` | 自检 + 性能采样 TB（7 个阶段） |
| `scripts/integ_phy_test.sh` | 新增第 3 套构建/运行 |
| `scripts/lint.sh` | 新增 2 个 lint 目标 |

#### 10.1.3 时序模型（周期级）

参数与公式（`R = PHY_RATIO`，缺省 1）：

| 参数 | 缺省 | 含义 |
|------|------|------|
| `PHY_RATIO` | 1 | DFI 时钟 : PHY 有效节拍；>1 表示 PHY 慢于控制器（频率倒挂） |
| `T_RCD` | 3 | 行激活到列命令 |
| `T_CL` | 4 | 列命令到读数据 |
| `T_RP` | 3 | 换行时的隐式预充电惩罚 |
| `T_RFC` | 8 | 刷新占用窗口 |
| `T_REFI` | 64 | 刷新间隔 |

- **读延迟**：`(T_RCD + T_CL) * R + penalty + (ref_busy ? T_RFC : 0)`，
  其中 `penalty` 在 ACT 时按“行命中=0 / 换行=`T_RP*R` / 冷启动=0”写入。
- **行缓冲**：每通道 16 bank，记录 `open`/`orow`；ACT 同行命中计
  `phy_row_hit`，打开不同行计 `phy_row_miss`。控制器当前每 flit 发
  `ACT+RD/WR` 且不发 `PRE`，故换行按“隐式预充电”计惩罚。
- **刷新**：每 `T_REFI` 触发一次占用 `T_RFC` 的窗口，窗口内到达的读命令
  延迟叠加 `T_RFC`；`phy_ref_cnt` 记录按通道累计的刷新次数。
- **初始化**：`dfi_init_done` 在 `16 * R` 拍后拉高，模拟 DFI 训练窗口。
- **频率倒挂**：用整数 `R` 统一缩放延迟与初始化窗口，近似“控制器快、
  PHY 慢”；**不是**多比特 CDC 握手。

#### 10.1.4 接口契约

`tpu_hbm_dfi_cycle_top` 的请求/读/写/带宽端口与 `tpu_hbm_dfi_top`、
`tpu_hbm2e` **逐位一致**，额外输出：

| 信号 | 位宽 | 含义 |
|------|------|------|
| `phy_ref_cnt` | 32 | 刷新次数（按通道累计） |
| `phy_row_hit` | 32 | 行命中 ACT 次数 |
| `phy_row_miss` | 32 | 换行 ACT 次数 |
| `phy_cycles` | 32 | 自由运行周期计数 |

因此替换点只有一个例化名，tile/L2/CSR/驱动零改动。

#### 10.1.5 性能后端

`hbm_perf_backend.h` 定义 `HbmPerfSample`/`HbmPerfReport`：

- `bw_bytes_per_cycle = (rd_bytes + wr_bytes) / cycles`；
- `bw_gbps = bw_bytes_per_cycle × clk_ghz`；
- `row_hit_rate = hit / (hit + miss)`；
- `cmd_per_cycle = (act + rd + wr) / cycles`。

默认后端为自包含解析式计算，**无第三方依赖**，保证 CI 可跑。需要更真实
的 bank 冲突/调度评估时，按文件末尾说明实现 `HbmPerfBackend` 适配
ramulator2：把采样窗口内的命令流喂给其 `Request`，逐周期 `tick` 后读取
统计并替换 `hbm_perf_compute` 的输出，测试逻辑不变。

#### 10.1.6 验证结果（2026-11-29）

`scripts/integ_phy_test.sh` 三套仿真全部 PASS；`scripts/lint.sh` 37 个目标
零告警（新增 `tpu_hbm_dfi_phy_cycle`、`tpu_hbm_dfi_cycle_top`）。周期 TB
覆盖：初始化 → 交织/写 → 读回 → 4-flit 突发 → 队列满反压 → 读优先 →
行缓冲命中 → 性能采样；样例输出
`cycles=467, rd=1472B, wr=1472B, act=46, rd=23, wr=23, ref=28, hit=23, miss=1`。

#### 10.1.7 与 FAMSE 的差距（诚实边界）

| 项 | 本实现 | FAMSE（目标） |
|----|--------|----------------|
| 命令反压 | **无**（控制器子集不产生 valid/ready） | DFI 全握手 |
| CDC | 整数缩放近似 | 真实跨时钟域 RTL |
| 时序合法性 | 仅行缓冲/读延迟/刷新 | tRAS/tFAW/tRRD 等硬约束 |
| 训练序列 | 仅 `init_done` 窗口 | 完整 DFI 训练 |
| 性能后端 | 解析式 + ramulator2 适配位 | 内置周期级模型 |

结论：本实现是**性能趋势评估器**，不是时序签核工具；吞吐上限仍由控制器
状态机（每 flit 一次 ACT+RD/WR、每通道单未完成读）决定。

### 10.2 路径 B：FPGA 真实 DDR4 子系统（规划，不实现代码）

**依据**：YuQuan V0.9（AXI4 + DFI 3.1 + DDR4-2400）与 UberDDR4（Verilog +
DFI 3.1 + SelectIO/XiPHY + Wishbone）。

**目标**：把本项目的「请求→DFI 命令」翻译逻辑接到真实 DDR4 上，验证命令
序列、调度与反压语义在真实器件上成立，为路径 A 的周期模型提供实测标定。

**架构**：

```
 tile/L2 ──64B flit──► tpu_hbm_dfi_ctrl ──DFI 3.1 适配层──► YuQuan 控制器 ──► DDR4
                          (现有前端)        (位宽/命令映射)      (DFI 3.1)      (FPGA MIG/SelectIO)
```

**工作包（仅规划）**：

| 编号 | 内容 | 退出准则 |
|------|------|----------|
| B1 | DFI 5.0 子集 → DFI 3.1 命令映射表（ACT/RD/WR/PRE 字段对齐） | 映射表评审通过，命令逐拍可对照 |
| B2 | 在 YuQuan V0.9 的 AXI4 从口前加 64 B flit 适配层 | 单条 GEMM 的访存序列在仿真中一致 |
| B3 | FPGA 上板（UltraScale+ / DDR4 DIMM），跑读写遍历 + 行命中模式 | 读回 0 误码，带宽/延迟日志归档 |
| B4 | 用 B3 实测标定路径 A 的 `T_RCD/T_CL/T_RP/T_REFI` | 模型与实测偏差 < 15% |

**许可证**：YuQuan 为 Mulan PSL v2，可作为独立上游工程使用；UberDDR4 为
**GPL-3.0**，只作为独立克隆的对照工程，**不得链接/分发**进本项目交付物。

**边界**：DDR4 ≠ HBM2e。路径 B 验证的是控制器/DFI 方法学，**不改变**
HBM 的带宽/TOPS 结论，也不产出 HBM PHY。

### 10.3 路径 C：真实 HBM2 表征（规划，不实现代码）

**依据**：DRAM-Bender（MIT，Alveo U50 上的可编程 HBM2 测试平台）。

**目标**：在真实 HBM2 器件上采集命令级时序与带宽，反标路径 A 的时序参数，
并与 ramulator2 交叉校准。

**工作包（仅规划）**：

| 编号 | 内容 | 退出准则 |
|------|------|----------|
| C1 | 在 Alveo U50 上复现 DRAM-Bender 的 HBM2 读写基准 | 基准可跑，日志归档 |
| C2 | 采集 ACT/RD/WR/PRE 组合下的延迟/带宽曲线 | 形成 3 组以上可复现曲线 |
| C3 | 反标 `tpu_hbm_dfi_phy_cycle` 参数并与 ramulator2 对表 | 三方（实测/本模型/ramulator2）趋势一致 |

**边界**：DRAM-Bender 绑定特定板卡与 Vivado 版本，属表征平台，**不是**
通用控制器，也不能替代 HBM2e PHY 硬 IP；不参与 RTL 集成。

### 10.4 三路径关系与结论

- **路径 A 是主线**：纯 RTL + C++ 仿真，零外部依赖，可进 CI，直接给出
  行命中/刷新/频率倒挂的性能趋势，是本轮唯一落地的代码增量。
- **路径 B 是标定线**：用真实 DDR4 校核 DFI 命令与调度，为路径 A 的时序
  参数提供实测依据；DDR4 结论不外推到 HBM。
- **路径 C 是表征线**：用真实 HBM2 校核器件行为，闭合「模型—实测」差距。
- 三者都不改变「开源无 HBM2e PHY、V2 为仿真级、TOPS 为设计目标」的口径。
