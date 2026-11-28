#!/usr/bin/env bash
#=============================================================================
# v15_ecc_test.sh -- SECDED ECC 编解码验证
#
# 构建 tpu_ecc_secded 并运行 tb_ecc：无错、39 个单比特纠错、双比特检测。
# 用法： scripts/v15_ecc_test.sh
#=============================================================================
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
VL=${VERILATOR:-$ROOT/../.tools/verilator/bin/verilator}
if [ ! -x "$VL" ]; then
  echo "找不到 verilator：$VL" >&2
  exit 1
fi

cd "$ROOT"
OBJ=build/obj_v15_ecc
mkdir -p "$OBJ"

echo "== verilate tpu_ecc_secded"
"$VL" -Wno-fatal --cc -O2 --x-assign fast \
  --top-module tpu_ecc_secded \
  --Mdir "$OBJ" -o tb_ecc \
  --exe sim/v15/tb_ecc.cpp \
  rtl/v15/tpu_ecc_secded.sv

echo "== build"
make -C "$OBJ" -f Vtpu_ecc_secded.mk -j"$(nproc 2>/dev/null || echo 4)" >/dev/null

echo "== run"
"$OBJ/tb_ecc"
