#!/usr/bin/env bash
#=============================================================================
# v2_hbm_test.sh -- WP4.3 HBM2e 简化接口自检
#
# 构建 tpu_hbm2e（4 通道 / 64 B flit）并运行 tb_hbm：
#   地址交织、数据回环、带宽计数、反压、读优先。
# 用法： scripts/v2_hbm_test.sh
#=============================================================================
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
VL=${VERILATOR:-$ROOT/../.tools/verilator/bin/verilator}
if [ ! -x "$VL" ]; then
  echo "找不到 verilator：$VL" >&2
  exit 1
fi

cd "$ROOT"
OBJ=build/obj_v2_hbm
mkdir -p "$OBJ"

echo "== verilate tpu_hbm2e"
"$VL" -Wno-fatal --cc -O2 --x-assign fast \
  --top-module tpu_hbm2e \
  --Mdir "$OBJ" -o tb_hbm \
  --exe sim/v2/tb_hbm.cpp \
  rtl/v2/tpu_hbm2e.sv

echo "== build"
make -C "$OBJ" -f Vtpu_hbm2e.mk -j"$(nproc 2>/dev/null || echo 4)" >/dev/null

echo "== run"
"$OBJ/tb_hbm"
