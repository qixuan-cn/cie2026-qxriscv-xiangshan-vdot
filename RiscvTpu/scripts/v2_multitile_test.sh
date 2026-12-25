#!/usr/bin/env bash
#=============================================================================
# v2_multitile_test.sh -- V2 多 tile 阵列骨架测试（4 tile 并发）
#
# 构建 tpu_v2_top（4 × tpu_v2_tile，每 tile 私有 1 MiB L2 分片），
# 验证并发 GEMM/COPY、跨 tile 隔离与 V2 CSR（TILE_NUM/STATUS/PERF/DONE）。
# 用法： scripts/v2_multitile_test.sh
#=============================================================================
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
VL=${VERILATOR:-$ROOT/../.tools/verilator/bin/verilator}
if [ ! -x "$VL" ]; then
  echo "找不到 verilator：$VL" >&2
  exit 1
fi

cd "$ROOT"
OBJ=build/obj_v2_multitile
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

echo "== verilate tpu_v2_top"
"$VL" -Wno-fatal --cc -O2 --x-assign fast \
  --top-module tpu_v2_top \
  --Mdir "$OBJ" -o tb_multitile \
  --exe sim/v2/tb_multitile.cpp \
  "${SRCS[@]}"

echo "== build"
make -C "$OBJ" -f Vtpu_v2_top.mk -j"$(nproc 2>/dev/null || echo 4)" >/dev/null

echo "== run"
"$OBJ/tb_multitile"
