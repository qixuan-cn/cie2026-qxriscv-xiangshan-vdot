# third_party —— 选用的开源项目

本目录不包含第三方源码，仅提供 **可复现的拉取脚本** 与许可证说明。执行
`third_party/fetch.sh` 会按固定 commit 拉取到本目录下的子目录（已被
`.gitignore` 忽略）。

## 1. openCologne-PCIE

- 仓库：https://github.com/chili-chips/openCologne-PCIE
- 固定 commit：`970daae6c8896e4fe0148af10ee33fce094c2500`
- 许可证：BSD-3-Clause（RTL）/ CC-BY-SA（文档），全部文件 REUSE 合规
- 角色：PCIe **Gen1 x1 软 EndPoint**（事务层/数据链路/媒体访问 + PIPE 接口
  + `openSERDES_BFM`）。其 SOC 侧暴露两条 64-bit AXI-Stream TLP：
  `m_axis_rx`（主机→EP）与 `s_axis_tx`（EP→主机）。
- 本项目用法：用 [tpu_pcie_tlp_bridge.sv](../rtl/integ/tpu_pcie_tlp_bridge.sv)
  把这两条 TLP 流翻译到 `tpu_pcie_top` 的 `cfg_*` 与 BAR0 AXI4-Lite，
  从而替换其原 `soc_top`，复用本项目的配置空间 / CSR / 命令队列 / MSI-X。

> 边界：openCologne 是 **Gen1 x1、PIO**，不是 Gen4 x16；其 SerDes 由
> GateMate 器件或 `openSERDES_BFM` 在 PIPE 之后承担，不含 16 GT/s 模拟 PHY。

## 2. ramulator2

- 仓库：https://github.com/CMU-SAFARI/ramulator2
- 固定 commit：`7bead6cb7c4b03e095c6d4769ae3181a8e0bf6da`
- 许可证：MIT
- 角色：周期级 DRAM 模型，支持 HBM2/2E，可作为**可选性能后端**（DPI/协仿真）
  校核带宽、行命中率与调度效果。
- 本项目用法：默认用 [tpu_hbm_dfi_model.sv](../rtl/integ/tpu_hbm_dfi_model.sv)
  （行为级 DFI 从设备）完成功能仿真；需要更真实的时序/调度时，可用
  ramulator2 替换该行为模型，DFI 命令序列不变。

> 边界：开源界**不存在**可直接流片的 HBM2e PHY；HBM PHY 是厂商/晶圆厂硬
> IP。本项目提供的是自研 DFI 5.0 子集控制器前端 + 行为模型，功能可用但
> **未做时序签核**。

## 3. litepcie（FPGA 原型路径，非当前仿真流）

- 仓库：https://github.com/enjoy-digital/litepcie
- 固定 commit：`2d7377ad52eac5a0f17871f23d98e08a7cad3faf`
- 许可证：BSD-2-Clause（允许闭源）
- 角色：Migen/LiteX 生成的 PCIe 核，含 TLP、重排序、MSI/MSI-X、Crossbar、
  SG-DMA、MMAP（AXI/Wishbone）与 Linux 驱动；PHY 主要复用 Xilinx/Intel
  **PCIe 硬核**，另有 2026-11 起在 FPGA 收发器上实现的 `SoftPCIEPHY`（WIP，
  Gen1/Gen2 8b/10b，UltraScale+ GTY 可到 Gen3 x8）。
- 本项目定位：**FPGA 原型/上板阶段**的真实端点方案（UltraScale+ 可到
  Gen3 x16 + SG-DMA + 驱动），届时把
  [tpu_pcie_tlp_bridge.sv](../rtl/integ/tpu_pcie_tlp_bridge.sv) 的 TLP 流
  对接其前端。**不纳入**当前 Verilator 仿真流：依赖 LiteX/Migen 与厂商
  原语/工具链，无法直接 `--lint-only` 或与现有 C++ TB 联动。

> 边界：`SoftPCIEPHY` 是 FPGA 收发器软 PHY（WIP），**不是**模拟/ASIC PHY，
> 也不到 Gen4。LitePCIe 的价值在「真实端点 + DMA + 驱动」，不在开放 PHY。

## 4. DRAM-Bender（真机 HBM2/DDR4 表征平台，非 RTL 集成件）

- 仓库：https://github.com/CMU-SAFARI/DRAM-Bender
- 固定 commit：`ee802e6c310a2248c74d341d53d57d5948df6468`
- 许可证：MIT
- 角色：基于 FPGA 的可编程 DRAM 测试基础设施（自带 ISA、GPR、XDMA 驱动），
  支持 DDR4 U/R/SODIMM 与 **HBM2（Alveo U50）**。
- 本项目定位：**真机 HBM2 表征/调试平台**或 HBM 命令/时序参考，**不纳入**
  RTL 集成。它板级/厂商绑定（Alveo U200/U50、Bittware XUSP3S/XUPP3R/
  XUPVVH），依赖 Xilinx DDR4/HBM2 硬控制器 IP 与 Vivado 2018.2–2020.2。

> 边界：DRAM-Bender 面向内存测试研究，不是高带宽 TPU 通用控制器，也不提供
> 开源 HBM PHY；仿真侧仍用 ramulator2 做性能后端。

## 拉取

```bash
# 全部
RiscvTpu/third_party/fetch.sh all
# 仅 PCIe 仿真端点
RiscvTpu/third_party/fetch.sh openCologne
# 仅 HBM 性能后端
RiscvTpu/third_party/fetch.sh ramulator2
# FPGA 原型 PCIe 端点
RiscvTpu/third_party/fetch.sh litepcie
# 真机 HBM2 表征平台
RiscvTpu/third_party/fetch.sh dram-bender
```
