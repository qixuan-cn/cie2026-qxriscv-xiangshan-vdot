#!/usr/bin/env bash
#=============================================================================
# v15_l2_test.sh -- L2 SMEM（qid 分区 + SECDED ECC）验证
#
# 构建 tpu_l2_smem 并运行 tb_l2：分区读写、隔离、单比特纠错、双比特检出、
# 越界读写、ECC 计数。
# 用法： scripts/v15_l2_test.sh
#=============================================================================
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
VL=${VERILATOR:-$ROOT/../.tools/verilator/bin/verilator}
if [ ! -x "$VL" ]; then
  echo "找不到 verilator：$VL" >&2
  exit 1
fi

cd "$ROOT"
OBJ=build/obj_v15_l2
mkdir -p "$OBJ"

SRCS=(
  rtl/v15/tpu_ecc_secded.sv
  rtl/v15/tpu_l2_smem.sv
)

echo "== verilate tpu_l2_smem"
"$VL" -Wno-fatal --cc -O2 --x-assign fast \
  --top-module tpu_l2_smem \
  --Mdir "$OBJ" -o tb_l2 \
  --exe sim/v15/tb_l2.cpp \
  "${SRCS[@]}"

echo "== build"
make -C "$OBJ" -f Vtpu_l2_smem.mk -j"$(nproc 2>/dev/null || echo 4)" >/dev/null

echo "== run"
"$OBJ/tb_l2"
