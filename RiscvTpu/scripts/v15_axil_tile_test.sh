#!/usr/bin/env bash
#=============================================================================
# v15_axil_tile_test.sh -- 经 AXI4-Lite BAR0 驱动真实 tile 的端到端测试
#
# 构建 tpu_v15_axil_sim_top（axil_cfg + 真实 tile + 片上 L2 + DMA）并运行
# tb_axil_tile：BAR0 配置 q0 → 门铃 → NOP 完成 → 非法 op 错误 → 清错。
# 用法： scripts/v15_axil_tile_test.sh
#=============================================================================
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
VL=${VERILATOR:-$ROOT/../.tools/verilator/bin/verilator}
if [ ! -x "$VL" ]; then
  echo "找不到 verilator：$VL" >&2
  exit 1
fi

cd "$ROOT"
OBJ=build/obj_v15_axil_tile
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
  sim/v15/tpu_host_mem.sv
  sim/v15/tpu_v15_axil_sim_top.sv
)

echo "== verilate tpu_v15_axil_sim_top"
"$VL" -Wno-fatal --cc -O2 --x-assign fast \
  --top-module tpu_v15_axil_sim_top \
  --Mdir "$OBJ" -o tb_axil_tile \
  -CFLAGS "-I$ROOT/drv" \
  --exe sim/v15/tb_axil_tile.cpp \
  "${SRCS[@]}"

echo "== build"
make -C "$OBJ" -f Vtpu_v15_axil_sim_top.mk -j"$(nproc 2>/dev/null || echo 4)" >/dev/null

echo "== run"
"$OBJ/tb_axil_tile"
