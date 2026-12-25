#!/usr/bin/env bash
#=============================================================================
# v15_system_test.sh -- L5 系统级集成验证（G6 桩级）
#
# 在 tpu_v15_pcie_sim_top 上串联：配置空间枚举 → BAR0 → 4 队列 → 每队列
# NOP/MSI-X 向量 → OP_DMA 主机↔L2 → COPY → 错误向量 4 与清错 → 越界 SLVERR。
# 用法： scripts/v15_system_test.sh
#=============================================================================
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
VL=${VERILATOR:-$ROOT/../.tools/verilator/bin/verilator}
if [ ! -x "$VL" ]; then
  echo "找不到 verilator：$VL" >&2
  exit 1
fi

cd "$ROOT"
OBJ=build/obj_v15_system
mkdir -p "$OBJ"

SRCS=(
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
)

echo "== verilate tpu_v15_pcie_sim_top (system test)"
"$VL" -Wno-fatal --cc -O2 --x-assign fast \
  --top-module tpu_v15_pcie_sim_top \
  --Mdir "$OBJ" -o tb_system \
  -CFLAGS "-I$ROOT/drv" \
  --exe sim/v15/tb_system.cpp \
  "${SRCS[@]}"

echo "== build"
make -C "$OBJ" -f Vtpu_v15_pcie_sim_top.mk -j"$(nproc 2>/dev/null || echo 4)" >/dev/null

echo "== run"
"$OBJ/tb_system"
