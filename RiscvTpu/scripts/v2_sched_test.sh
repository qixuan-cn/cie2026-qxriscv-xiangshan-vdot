#!/usr/bin/env bash
#=============================================================================
# v2_sched_test.sh -- V2 tile 调度器测试（GEMM 切分 + 事件 + barrier）
#
# 构建 tpu_v2_top（含 tpu_v2_sched），验证 64×64 work item 切分派发、
# 轮转负载均衡、事件依赖、barrier 与错误上报。
# 用法： scripts/v2_sched_test.sh
#=============================================================================
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
VL=${VERILATOR:-$ROOT/../.tools/verilator/bin/verilator}
if [ ! -x "$VL" ]; then
  echo "找不到 verilator：$VL" >&2
  exit 1
fi

cd "$ROOT"
OBJ=build/obj_v2_sched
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

echo "== verilate tpu_v2_top (sched)"
"$VL" -Wno-fatal --cc -O2 --x-assign fast \
  --top-module tpu_v2_top \
  --Mdir "$OBJ" -o tb_sched \
  --exe sim/v2/tb_sched.cpp \
  "${SRCS[@]}"

echo "== build"
make -C "$OBJ" -f Vtpu_v2_top.mk -j"$(nproc 2>/dev/null || echo 4)" >/dev/null

echo "== run"
"$OBJ/tb_sched"
