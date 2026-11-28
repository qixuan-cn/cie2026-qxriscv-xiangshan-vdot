#!/usr/bin/env bash
#=============================================================================
# v15_mem_if_test.sh -- WP4 4.1 AXI4 主口（512-bit 突发 + 读 outstanding）验证
#
# 构建 tpu_mem_if_sim_top（mem_if + 带延迟/outstanding 的 AXI 从机）并运行
# tb_mem_if：读 outstanding、按序返回、写突发、错误响应透传。
# 用法： scripts/v15_mem_if_test.sh
#=============================================================================
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
VL=${VERILATOR:-$ROOT/../.tools/verilator/bin/verilator}
if [ ! -x "$VL" ]; then
  echo "找不到 verilator：$VL" >&2
  exit 1
fi

cd "$ROOT"
OBJ=build/obj_v15_mem_if
mkdir -p "$OBJ"

SRCS=(
  rtl/v15/tpu_mem_if.sv
  sim/v15/tpu_axi_slave_pl.sv
  sim/v15/tpu_mem_if_sim_top.sv
)

echo "== verilate tpu_mem_if_sim_top"
"$VL" -Wno-fatal --cc -O2 --x-assign fast \
  --top-module tpu_mem_if_sim_top \
  --Mdir "$OBJ" -o tb_mem_if \
  --exe sim/v15/tb_mem_if.cpp \
  "${SRCS[@]}"

echo "== build"
make -C "$OBJ" -f Vtpu_mem_if_sim_top.mk -j"$(nproc 2>/dev/null || echo 4)" >/dev/null

echo "== run"
"$OBJ/tb_mem_if"
