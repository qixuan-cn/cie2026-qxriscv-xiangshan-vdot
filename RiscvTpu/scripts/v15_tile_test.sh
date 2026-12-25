#!/usr/bin/env bash
#=============================================================================
# v15_tile_test.sh -- V1.5 → V1 真实 tile 路径端到端测试
#
# 构建 tpu_v15_tile_sim_top（含 tpu_tile_adapter + 真实 tpu_top + L2 窗口），
# 由驱动库提交 V1.5 队列命令，验证 COPY 数据搬移、V1 错误上报、NOP。
# 用法： scripts/v15_tile_test.sh
#=============================================================================
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
VL=${VERILATOR:-$ROOT/../.tools/verilator/bin/verilator}
if [ ! -x "$VL" ]; then
  echo "找不到 verilator：$VL" >&2
  exit 1
fi

cd "$ROOT"
OBJ=build/obj_v15_tile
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
  sim/v15/tpu_host_mem.sv
  sim/v15/tpu_v15_tile_sim_top.sv
)

echo "== verilate tpu_v15_tile_sim_top"
"$VL" -Wno-fatal --cc -O2 --x-assign fast \
  --top-module tpu_v15_tile_sim_top \
  --Mdir "$OBJ" -o tb_tile \
  -CFLAGS "-I$ROOT/drv" \
  --exe sim/v15/tb_tile.cpp \
  --exe sim/v15/tpu_sim_backend.cpp \
  --exe drv/tpu_lib.c \
  "${SRCS[@]}"

echo "== build"
make -C "$OBJ" -f Vtpu_v15_tile_sim_top.mk -j"$(nproc 2>/dev/null || echo 4)" >/dev/null

echo "== run"
"$OBJ/tb_tile"
