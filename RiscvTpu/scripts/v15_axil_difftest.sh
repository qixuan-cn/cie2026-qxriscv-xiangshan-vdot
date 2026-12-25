#!/usr/bin/env bash
#=============================================================================
# v15_axil_difftest.sh -- T3b-lite：V1.5 AXI-Lite 外壳 + 真实 tile vs C 参考模型
#
#   经 BAR0 配置 q0（SQ/CQ）→ 放 COPY(D2D) 描述符 → 门铃 → 等 CQ
#   → 比对 RTL 的 HOST_DST 与源，以及 RTL 与 tpu_ref_model 逐字节一致
# 用法： scripts/v15_axil_difftest.sh
#=============================================================================
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
VL=${VERILATOR:-$ROOT/../.tools/verilator/bin/verilator}
OBJ=$ROOT/build/obj_v15_axil_difftest
mkdir -p "$OBJ"

SRCS=(
  rtl/tpu_pkg.sv rtl/tpu_act.sv rtl/tpu_tmem.sv rtl/tpu_mxu.sv" "$ROOT/rtl/tpu_mxu_gs.sv" "$ROOT/rtl/tpu_mxu_i8.sv" "$ROOT/rtl/tpu_mxu_i4.sv" "$ROOT/rtl/tpu_mxu_fp.sv rtl/tpu_quant.sv
  rtl/tpu_copy.sv rtl/tpu_csr.sv rtl/tpu_top.sv
  rtl/v15/tpu_v15_pkg.sv rtl/v15/tpu_v15_csr.sv rtl/v15/tpu_axil_cfg.sv
  rtl/v15/tpu_cmd_proc.sv rtl/v15/tpu_tile_adapter.sv rtl/v15/tpu_v15_tile_top.sv
  rtl/v15/tpu_ecc_secded.sv rtl/v15/tpu_l2_smem.sv rtl/v15/tpu_l2_window.sv
  rtl/v15/tpu_mem_if.sv rtl/v15/tpu_dma_chan.sv rtl/v15/tpu_dma_arb.sv
  rtl/v15/tpu_dma_sched.sv rtl/v15/tpu_dma_engine.sv
  sim/v15/tpu_axi_slave.sv rtl/v15/tpu_v15_axil_tile_top.sv
  sim/v15/tpu_host_mem.sv sim/v15/tpu_v15_axil_sim_top.sv
  sim/difftest/tpu_ref_model.c
)

cd "$ROOT"
"$VL" -Wno-fatal --cc -O2 --x-assign fast \
  --top-module tpu_v15_axil_sim_top \
  --Mdir "$OBJ" -o tb_axil_difftest \
  -CFLAGS "-I$ROOT/drv -I$ROOT/sim/difftest" \
  --exe sim/v15/tb_axil_difftest.cpp \
  "${SRCS[@]}"

make -C "$OBJ" -f Vtpu_v15_axil_sim_top.mk -j"$(nproc 2>/dev/null || echo 4)" >/dev/null
"$OBJ/tb_axil_difftest"
