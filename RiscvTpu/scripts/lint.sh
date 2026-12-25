#!/usr/bin/env bash
#=============================================================================
# lint.sh -- RiscvTpu RTL 静态检查（Verilator -Wall，有告警即失败）
#
# 用法： scripts/lint.sh
# 依赖： VERILATOR 环境变量或 ../.tools/verilator/bin/verilator
#=============================================================================
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
VL=${VERILATOR:-$ROOT/../.tools/verilator/bin/verilator}
if [ ! -x "$VL" ]; then
  echo "找不到 verilator：$VL" >&2
  exit 1
fi

# 注意顺序：package 必须在所有 import 它的模块之前
RTL=(
  rtl/tpu_pkg.sv
  rtl/tpu_act.sv
  rtl/tpu_tmem.sv
  rtl/tpu_mxu.sv" "$ROOT/rtl/tpu_mxu_gs.sv" "$ROOT/rtl/tpu_mxu_i8.sv" "$ROOT/rtl/tpu_mxu_i4.sv" "$ROOT/rtl/tpu_mxu_fp.sv
  rtl/tpu_quant.sv
  rtl/tpu_copy.sv
  rtl/tpu_csr.sv
  rtl/tpu_top.sv
)
SIM=(sim/tpu_mem_model.sv sim/tpu_sim_top.sv)

fail=0
lint() {
  local top=$1; shift
  local out
  echo "== lint $top"
  set +e
  out=$("$VL" --lint-only -Wall -Wno-fatal -sv --top-module "$top" "$@" 2>&1)
  set -e
  if echo "$out" | grep -qE '^%(Warning|Error)'; then
    echo "$out" | grep -E '^%(Warning|Error)' | head -20
    echo "  -> 有告警/错误"
    fail=1
  else
    echo "  -> clean"
  fi
}

ARGS=()
for f in "${RTL[@]}"; do ARGS+=("$ROOT/$f"); done
lint tpu_top "${ARGS[@]}"

SIMARGS=("${ARGS[@]}")
for f in "${SIM[@]}"; do SIMARGS+=("$ROOT/$f"); done
lint tpu_sim_top "${SIMARGS[@]}"

# ---------------------------------------------------------------- V1.5 真实 tile
# 该路径复用 V1 全部数据通路模块，因此需要 V1 RTL + V1.5 外壳。
VTILE=(
  "${RTL[@]}"
  rtl/v15/tpu_v15_pkg.sv
  rtl/v15/tpu_v15_csr.sv
  rtl/v15/tpu_cmd_proc.sv
  rtl/v15/tpu_tile_adapter.sv
  rtl/v15/tpu_ecc_secded.sv
  rtl/v15/tpu_l2_smem.sv
  rtl/v15/tpu_l2_window.sv
  rtl/v15/tpu_mem_if.sv
  rtl/v15/tpu_dma_chan.sv
  rtl/v15/tpu_dma_arb.sv
  rtl/v15/tpu_dma_engine.sv
  rtl/v15/tpu_dma_sched.sv
  rtl/v15/tpu_v15_tile_top.sv
)
VTILESIM=(sim/v15/tpu_axi_slave.sv sim/v15/tpu_host_mem.sv sim/v15/tpu_v15_tile_sim_top.sv)

VTARGS=()
for f in "${VTILE[@]}"; do VTARGS+=("$ROOT/$f"); done
lint tpu_v15_tile_top "${VTARGS[@]}"

VTILESIMARGS=("${VTARGS[@]}")
for f in "${VTILESIM[@]}"; do VTILESIMARGS+=("$ROOT/$f"); done
lint tpu_v15_tile_sim_top "${VTILESIMARGS[@]}"

# A27：预取/重叠仿真顶层（tpu_v15_tile_top 以 PREFETCH=1 例化）
VTILEOVL=(sim/v15/tpu_axi_slave.sv sim/v15/tpu_host_mem.sv sim/v15/tpu_v15_overlap_sim_top.sv)
VTILEOVLARGS=("${VTARGS[@]}")
for f in "${VTILEOVL[@]}"; do VTILEOVLARGS+=("$ROOT/$f"); done
lint tpu_v15_overlap_sim_top "${VTILEOVLARGS[@]}"

# ---------------------------------------------------------------- V2 多 tile 阵列骨架
V2=(
  "${RTL[@]}"
  rtl/v15/tpu_ecc_secded.sv
  rtl/v15/tpu_l2_smem.sv
  rtl/v15/tpu_l2_window.sv
  rtl/v15/tpu_tile_adapter.sv
  rtl/v2/tpu_v2_pkg.sv
  rtl/v2/tpu_v2_noc.sv
  rtl/v2/tpu_v2_sched.sv
  rtl/v2/tpu_v2_tile.sv
  rtl/v2/tpu_v2_top.sv
)
V2ARGS=()
for f in "${V2[@]}"; do V2ARGS+=("$ROOT/$f"); done
lint tpu_v2_top "${V2ARGS[@]}"
lint tpu_v2_noc "$ROOT/rtl/v2/tpu_v2_pkg.sv" "$ROOT/rtl/v2/tpu_v2_noc.sv"
lint tpu_hbm2e "$ROOT/rtl/v2/tpu_hbm2e.sv"
lint tpu_l2_cache "$ROOT/rtl/v2/tpu_l2_cache.sv"

# ---------------------------------------------------------------- AXI4-Lite → CSR 桥
AXIL=(
  rtl/v15/tpu_v15_pkg.sv
  rtl/v15/tpu_v15_csr.sv
  rtl/v15/tpu_axil_cfg.sv
)
AXILSIM=(sim/v15/tpu_axil_sim_top.sv)

# 该路径只编译 csr 与桥，pkg 中 cmd_proc 专用的状态/操作码常量会报 UNUSEDPARAM，
# 桥本身不涉及这些常量，按目标屏蔽。
lint_axil() {
  local top=$1; shift
  local out
  echo "== lint $top"
  set +e
  out=$("$VL" --lint-only -Wall -Wno-fatal -Wno-UNUSEDPARAM -sv --top-module "$top" "$@" 2>&1)
  set -e
  if echo "$out" | grep -qE '^%(Warning|Error)'; then
    echo "$out" | grep -E '^%(Warning|Error)' | head -20
    echo "  -> 有告警/错误"
    fail=1
  else
    echo "  -> clean"
  fi
}

AXILARGS=()
for f in "${AXIL[@]}"; do AXILARGS+=("$ROOT/$f"); done
lint_axil tpu_axil_cfg "${AXILARGS[@]}"

AXILSIMARGS=("${AXILARGS[@]}")
for f in "${AXILSIM[@]}"; do AXILSIMARGS+=("$ROOT/$f"); done
lint_axil tpu_axil_sim_top "${AXILSIMARGS[@]}"

# ---------------------------------------------------------------- AXI4-Lite + 真实 tile
AXTILE=("${VTARGS[@]}" "$ROOT/rtl/v15/tpu_axil_cfg.sv" "$ROOT/rtl/v15/tpu_v15_axil_tile_top.sv")
lint tpu_v15_axil_tile_top "${AXTILE[@]}"

AXTILESIM=("${AXTILE[@]}" "$ROOT/sim/v15/tpu_axi_slave.sv" "$ROOT/sim/v15/tpu_host_mem.sv"
           "$ROOT/sim/v15/tpu_v15_axil_sim_top.sv")
lint tpu_v15_axil_sim_top "${AXTILESIM[@]}"

# ---------------------------------------------------------------- PCIe 端点桩 + 顶层
lint tpu_pcie_ep "$ROOT/rtl/v15/tpu_pcie_ep.sv"
PCIE=("${AXTILE[@]}" "$ROOT/rtl/v15/tpu_pcie_ep.sv" "$ROOT/rtl/v15/tpu_pcie_top.sv")
lint tpu_pcie_top "${PCIE[@]}"

PCIESIM=("${PCIE[@]}" "$ROOT/sim/v15/tpu_axi_slave.sv" "$ROOT/sim/v15/tpu_host_mem.sv"
         "$ROOT/sim/v15/tpu_v15_pcie_sim_top.sv")
lint tpu_v15_pcie_sim_top "${PCIESIM[@]}"

# ---------------------------------------------------------------- SECDED ECC / L2 SMEM
lint tpu_ecc_secded "$ROOT/rtl/v15/tpu_ecc_secded.sv"
lint tpu_l2_smem "$ROOT/rtl/v15/tpu_ecc_secded.sv" "$ROOT/rtl/v15/tpu_l2_smem.sv"
lint tpu_l2_window "$ROOT/rtl/v15/tpu_ecc_secded.sv" "$ROOT/rtl/v15/tpu_l2_smem.sv" \
                   "$ROOT/rtl/v15/tpu_l2_window.sv"
lint tpu_mem_if "$ROOT/rtl/v15/tpu_mem_if.sv"
lint tpu_dma_chan "$ROOT/rtl/v15/tpu_dma_chan.sv"
lint tpu_dma_arb "$ROOT/rtl/v15/tpu_dma_arb.sv"
lint tpu_dma_engine "$ROOT/rtl/v15/tpu_mem_if.sv" "$ROOT/rtl/v15/tpu_dma_chan.sv" \
                    "$ROOT/rtl/v15/tpu_dma_engine.sv"
lint tpu_dma_sched "$ROOT/rtl/v15/tpu_mem_if.sv" "$ROOT/rtl/v15/tpu_dma_chan.sv" \
                   "$ROOT/rtl/v15/tpu_dma_arb.sv" "$ROOT/rtl/v15/tpu_dma_sched.sv"

DMA=(
  rtl/v15/tpu_ecc_secded.sv
  rtl/v15/tpu_l2_smem.sv
  rtl/v15/tpu_mem_if.sv
  rtl/v15/tpu_dma_chan.sv
  rtl/v15/tpu_dma_engine.sv
  sim/v15/tpu_axi_slave.sv
  sim/v15/tpu_dma_sim_top.sv
)
DMAARGS=()
for f in "${DMA[@]}"; do DMAARGS+=("$ROOT/$f"); done
lint tpu_axi_slave "${DMAARGS[@]}"
lint tpu_dma_sim_top "${DMAARGS[@]}"

# ---------------------------------------------------------------- 多队列 SG-DMA ×4
DMA4=(
  rtl/v15/tpu_ecc_secded.sv
  rtl/v15/tpu_l2_smem.sv
  rtl/v15/tpu_mem_if.sv
  rtl/v15/tpu_dma_chan.sv
  rtl/v15/tpu_dma_arb.sv
  rtl/v15/tpu_dma_sched.sv
  sim/v15/tpu_axi_slave.sv
  sim/v15/tpu_dma4_sim_top.sv
)
DMA4ARGS=()
for f in "${DMA4[@]}"; do DMA4ARGS+=("$ROOT/$f"); done
lint tpu_dma4_sim_top "${DMA4ARGS[@]}"

# ---------------------------------------------------------------- AXI4 主口（mem_if）
MIF=(
  rtl/v15/tpu_mem_if.sv
  sim/v15/tpu_axi_slave_pl.sv
  sim/v15/tpu_mem_if_sim_top.sv
)
MIFARGS=()
for f in "${MIF[@]}"; do MIFARGS+=("$ROOT/$f"); done
lint tpu_axi_slave_pl "${MIFARGS[@]}"
lint tpu_mem_if_sim_top "${MIFARGS[@]}"

# ---------------------------------------------------------------- 开源集成层
# openCologne TLP AXI-Stream ↔ cfg/BAR0 桥（纯事务层适配）
lint tpu_pcie_tlp_bridge "$ROOT/rtl/integ/tpu_pcie_tlp_bridge.sv"

# TLP 流仿真顶层（桥 + V1.5 PCIe 端点仿真顶层）
PCIEOPEN=("${PCIESIM[@]}" "$ROOT/rtl/integ/tpu_pcie_tlp_bridge.sv"
          "$ROOT/sim/integ/tpu_pcie_tlp_sim_top.sv")
lint tpu_pcie_tlp_sim_top "${PCIEOPEN[@]}"

# 可综合无缝封装（桥 + tpu_pcie_top）
PCIEOW=("${PCIE[@]}" "$ROOT/rtl/integ/tpu_pcie_tlp_bridge.sv"
        "$ROOT/rtl/integ/tpu_pcie_open_wrap.sv")
lint tpu_pcie_open_wrap "${PCIEOW[@]}"

# HBM2e DFI 控制器前端 + 行为 PHY 模型 + 顶层（与 tpu_hbm2e 端口兼容）
lint tpu_hbm_dfi_model "$ROOT/rtl/integ/tpu_hbm_dfi_model.sv"
lint tpu_hbm_dfi_ctrl  "$ROOT/rtl/integ/tpu_hbm_dfi_ctrl.sv"
lint tpu_hbm_dfi_top   "$ROOT/rtl/integ/tpu_hbm_dfi_ctrl.sv" \
                       "$ROOT/rtl/integ/tpu_hbm_dfi_model.sv" \
                       "$ROOT/rtl/integ/tpu_hbm_dfi_top.sv"

# 周期精准 PHY（FAMSE 风格）与对应的 controller+PHY 顶层
lint tpu_hbm_dfi_phy_cycle "$ROOT/rtl/integ/tpu_hbm_dfi_phy_cycle.sv"
lint tpu_hbm_dfi_cycle_top "$ROOT/rtl/integ/tpu_hbm_dfi_ctrl.sv" \
                           "$ROOT/rtl/integ/tpu_hbm_dfi_phy_cycle.sv" \
                           "$ROOT/rtl/integ/tpu_hbm_dfi_cycle_top.sv"

exit $fail
