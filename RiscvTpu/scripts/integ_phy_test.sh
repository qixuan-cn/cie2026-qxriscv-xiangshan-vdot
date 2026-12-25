#!/usr/bin/env bash
#=============================================================================
# integ_phy_test.sh -- 开源 PCIe 栈与 HBM DFI 集成仿真
#
# 构建并运行：
#   1) tb_pcie_tlp：openCologne 风格 64-bit AXI-Stream TLP
#      → tpu_pcie_tlp_bridge → cfg_*/BAR0 → tpu_pcie_top → tile → MSI-X；
#   2) tb_hbm_dfi：tpu_hbm_dfi_ctrl（DFI 5.0 子集）+ tpu_hbm_dfi_model，
#      对外接口与 tpu_hbm2e 相同；
#   3) tb_hbm_dfi_cycle：同一控制器 + tpu_hbm_dfi_phy_cycle（FAMSE 风格周期
#      精准 PHY：行缓冲/时序代价/刷新/频率倒挂），并做性能后端采样。
# 用法： scripts/integ_phy_test.sh
# 说明：openCologne 源码不随仓库分发；PHY/MAC 的获取见 third_party/fetch.sh。
#=============================================================================
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
VL=${VERILATOR:-$ROOT/../.tools/verilator/bin/verilator}
if [ ! -x "$VL" ]; then
  echo "找不到 verilator：$VL" >&2
  exit 1
fi

cd "$ROOT"

# ---------------------------------------------------------------- V1.5 公共 RTL
V15=(
  rtl/tpu_pkg.sv
  rtl/tpu_act.sv
  rtl/tpu_tmem.sv
  rtl/tpu_mxu.sv" "$ROOT/rtl/tpu_mxu_gs.sv" "$ROOT/rtl/tpu_mxu_i8.sv" "$ROOT/rtl/tpu_mxu_i4.sv" "$ROOT/rtl/tpu_mxu_fp.sv
  rtl/tpu_quant.sv
  rtl/tpu_copy.sv
  rtl/tpu_csr.sv
  rtl/tpu_top.sv
  rtl/v15/tpu_v15_pkg.sv
  rtl/v15/tpu_v15_csr.sv
  rtl/v15/tpu_axil_cfg.sv
  rtl/v15/tpu_cmd_proc.sv
  rtl/v15/tpu_tile_adapter.sv
  rtl/v15/tpu_v15_tile_top.sv
  rtl/v15/tpu_ecc_secded.sv
  rtl/v15/tpu_l2_smem.sv
  rtl/v15/tpu_l2_window.sv
  rtl/v15/tpu_mem_if.sv
  rtl/v15/tpu_dma_chan.sv
  rtl/v15/tpu_dma_arb.sv
  rtl/v15/tpu_dma_sched.sv
  rtl/v15/tpu_dma_engine.sv
  sim/v15/tpu_axi_slave.sv
  rtl/v15/tpu_v15_axil_tile_top.sv
  rtl/v15/tpu_pcie_ep.sv
  rtl/v15/tpu_pcie_top.sv
  sim/v15/tpu_host_mem.sv
  sim/v15/tpu_v15_pcie_sim_top.sv
  rtl/integ/tpu_pcie_tlp_bridge.sv
  sim/integ/tpu_pcie_tlp_sim_top.sv
)

# ---------------------------------------------------------------- 1) PCIe TLP 桥
OBJ=build/obj_integ_pcie
mkdir -p "$OBJ"
echo "== verilate tpu_pcie_tlp_sim_top"
"$VL" -Wno-fatal --cc -O2 --x-assign fast \
  --top-module tpu_pcie_tlp_sim_top \
  --Mdir "$OBJ" -o tb_pcie_tlp \
  -CFLAGS "-I$ROOT/drv" \
  --exe sim/integ/tb_pcie_tlp.cpp \
  "${V15[@]}"

echo "== build tb_pcie_tlp"
make -C "$OBJ" -f Vtpu_pcie_tlp_sim_top.mk -j"$(nproc 2>/dev/null || echo 4)" >/dev/null
echo "== run tb_pcie_tlp"
"$OBJ/tb_pcie_tlp"

# ---------------------------------------------------------------- 2) HBM DFI
OBJ2=build/obj_integ_hbm
mkdir -p "$OBJ2"
echo "== verilate tpu_hbm_dfi_top"
"$VL" -Wno-fatal --cc -O2 --x-assign fast \
  --top-module tpu_hbm_dfi_top \
  --Mdir "$OBJ2" -o tb_hbm_dfi \
  --exe sim/integ/tb_hbm_dfi.cpp \
  rtl/integ/tpu_hbm_dfi_ctrl.sv \
  rtl/integ/tpu_hbm_dfi_model.sv \
  rtl/integ/tpu_hbm_dfi_top.sv

echo "== build tb_hbm_dfi"
make -C "$OBJ2" -f Vtpu_hbm_dfi_top.mk -j"$(nproc 2>/dev/null || echo 4)" >/dev/null
echo "== run tb_hbm_dfi"
"$OBJ2/tb_hbm_dfi"

# ---------------------------------------------------------------- 3) HBM 周期精准 PHY
OBJ3=build/obj_integ_hbm_cycle
mkdir -p "$OBJ3"
echo "== verilate tpu_hbm_dfi_cycle_top"
"$VL" -Wno-fatal --cc -O2 --x-assign fast \
  --top-module tpu_hbm_dfi_cycle_top \
  --Mdir "$OBJ3" -o tb_hbm_dfi_cycle \
  -CFLAGS "-I$ROOT/sim/integ" \
  --exe sim/integ/tb_hbm_dfi_cycle.cpp \
  rtl/integ/tpu_hbm_dfi_ctrl.sv \
  rtl/integ/tpu_hbm_dfi_phy_cycle.sv \
  rtl/integ/tpu_hbm_dfi_cycle_top.sv

echo "== build tb_hbm_dfi_cycle"
make -C "$OBJ3" -f Vtpu_hbm_dfi_cycle_top.mk -j"$(nproc 2>/dev/null || echo 4)" >/dev/null
echo "== run tb_hbm_dfi_cycle"
"$OBJ3/tb_hbm_dfi_cycle"

echo "== integ phy: ALL PASS"
