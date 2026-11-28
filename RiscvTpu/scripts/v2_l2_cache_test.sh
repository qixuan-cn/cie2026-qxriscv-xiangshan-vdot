#!/usr/bin/env bash
#=============================================================================
# v2_l2_cache_test.sh -- WP4.4 L2 缓存层（分区/预取/写回）自检
#
# 构建 tpu_l2_cache 并运行 tb_l2_cache：
#   分区映射、命中/未命中、dirty 淘汰写回、flush、顺序/步长预取。
# 用法： scripts/v2_l2_cache_test.sh
#=============================================================================
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
VL=${VERILATOR:-$ROOT/../.tools/verilator/bin/verilator}
if [ ! -x "$VL" ]; then
  echo "找不到 verilator：$VL" >&2
  exit 1
fi

cd "$ROOT"
OBJ=build/obj_v2_l2_cache
mkdir -p "$OBJ"

echo "== verilate tpu_l2_cache"
"$VL" -Wno-fatal --cc -O2 --x-assign fast \
  --top-module tpu_l2_cache \
  --Mdir "$OBJ" -o tb_l2_cache \
  --exe sim/v2/tb_l2_cache.cpp \
  rtl/v2/tpu_l2_cache.sv

echo "== build"
make -C "$OBJ" -f Vtpu_l2_cache.mk -j"$(nproc 2>/dev/null || echo 4)" >/dev/null

echo "== run"
"$OBJ/tb_l2_cache"
