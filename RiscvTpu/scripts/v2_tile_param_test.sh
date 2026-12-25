#!/usr/bin/env bash
#=============================================================================
# v2_tile_param_test.sh -- WP2.4 tile 阵列参数化测试（32×64 / 64×64）
#
# 同一份 RTL 以四种编译期参数构建并验证：
#   L4: TILE_M=64 TILE_N=64 TILE_NUM=4（默认，多 tile）
#   S4: TILE_M=32 TILE_N=64 TILE_NUM=4（入门卡，多 tile）
#   L1: TILE_M=64 TILE_N=64 TILE_NUM=1（单 tile）
#   S1: TILE_M=32 TILE_N=64 TILE_NUM=1（单 tile）
# 每条配置跑一条 GEMM(64×128×64)，校验 work item 数、TMEM 逐位结果、
# TILE_PERF；两两结果与同一软件参考一致 → "单 tile/多 tile 一致"。
#
# 用法： scripts/v2_tile_param_test.sh
#=============================================================================
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
VL=${VERILATOR:-$ROOT/../.tools/verilator/bin/verilator}
if [ ! -x "$VL" ]; then
  echo "找不到 verilator：$VL" >&2
  exit 1
fi

cd "$ROOT"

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

rc=0

run_cfg() {
  local name=$1 tm=$2 tn=$3 tiles=$4
  shift 4
  local obj="build/obj_v2_param_$name"
  mkdir -p "$obj"
  echo "== [$name] verilate (TILE_M=$tm TILE_N=$tn TILE_NUM=$tiles)"
  "$VL" -Wno-fatal --cc -O2 --x-assign fast --x-initial fast \
    --top-module tpu_v2_top \
    --Mdir "$obj" -o tb_tile_param \
    --exe sim/v2/tb_tile_param.cpp \
    "$@" "${SRCS[@]}"
  make -C "$obj" -f Vtpu_v2_top.mk -j"$(nproc 2>/dev/null || echo 4)" >/dev/null
  echo "== [$name] run"
  if ! "$obj/tb_tile_param" "+tm=$tm" "+tn=$tn" "+tiles=$tiles"; then
    rc=1
  fi
}

run_cfg L4 64 64 4
run_cfg S4 32 64 4 -GTILE_M=32
run_cfg L1 64 64 1 -GTILE_NUM=1
run_cfg S1 32 64 1 -GTILE_M=32 -GTILE_NUM=1

if [ "$rc" -eq 0 ]; then
  echo "== v2_tile_param: ALL PASS"
else
  echo "== v2_tile_param: FAIL" >&2
fi
exit "$rc"
