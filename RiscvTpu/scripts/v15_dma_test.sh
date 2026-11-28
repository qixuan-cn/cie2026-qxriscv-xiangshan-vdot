#!/usr/bin/env bash
#=============================================================================
# v15_dma_test.sh -- DMA 引擎（AXI4 主口）验证
#
# 构建 tpu_dma_sim_top（dma_engine + l2_smem + axi_slave）并运行 tb_dma：
# 主机→L2、L2→主机、跨 256 拍多突发、越界错误、非法长度。
# 用法： scripts/v15_dma_test.sh
#=============================================================================
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
VL=${VERILATOR:-$ROOT/../.tools/verilator/bin/verilator}
if [ ! -x "$VL" ]; then
  echo "找不到 verilator：$VL" >&2
  exit 1
fi

cd "$ROOT"
OBJ=build/obj_v15_dma
mkdir -p "$OBJ"

SRCS=(
  rtl/v15/tpu_ecc_secded.sv
  rtl/v15/tpu_l2_smem.sv
  rtl/v15/tpu_mem_if.sv
  rtl/v15/tpu_dma_chan.sv
  rtl/v15/tpu_dma_engine.sv
  sim/v15/tpu_axi_slave.sv
  sim/v15/tpu_dma_sim_top.sv
)

echo "== verilate tpu_dma_sim_top"
"$VL" -Wno-fatal --cc -O2 --x-assign fast \
  --top-module tpu_dma_sim_top \
  --Mdir "$OBJ" -o tb_dma \
  --exe sim/v15/tb_dma.cpp \
  "${SRCS[@]}"

echo "== build"
make -C "$OBJ" -f Vtpu_dma_sim_top.mk -j"$(nproc 2>/dev/null || echo 4)" >/dev/null

echo "== run"
"$OBJ/tb_dma"
