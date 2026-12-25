#!/usr/bin/env bash
#=============================================================================
# v2_sync_test.sh -- WP5.4 多作业队列 + 跨 cluster 同步原语自检
#
# 构建 tpu_v2_top，运行 tb_sync：
#   队列顺序执行、队列满背压、按 mask 的簇内/簇间 barrier（置事件）。
# 用法： scripts/v2_sync_test.sh
#=============================================================================
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
VL=${VERILATOR:-$ROOT/../.tools/verilator/bin/verilator}
if [ ! -x "$VL" ]; then
  echo "找不到 verilator：$VL" >&2
  exit 1
fi

cd "$ROOT"
OBJ=build/obj_v2_sync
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

echo "== verilate tpu_v2_top (sync)"
"$VL" -Wno-fatal --cc -O2 --x-assign fast \
  --top-module tpu_v2_top \
  --Mdir "$OBJ" -o tb_sync \
  --exe sim/v2/tb_sync.cpp \
  "${SRCS[@]}"

echo "== build"
make -C "$OBJ" -f Vtpu_v2_top.mk -j"$(nproc 2>/dev/null || echo 4)" >/dev/null

echo "== run"
"$OBJ/tb_sync"
