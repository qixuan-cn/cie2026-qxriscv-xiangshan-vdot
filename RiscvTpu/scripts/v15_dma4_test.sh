#!/usr/bin/env bash
#=============================================================================
# v15_dma4_test.sh -- WP3 3.3 多队列 SG-DMA（4 通道）验证
#
# 构建 tpu_dma4_sim_top（4×chan + arb + mem_if + 4 分区 L2 + AXI 从机）并运行
# tb_dma4：4 通道并发 H2L/L2H、按 qid 分区、错误隔离、跨 256 拍多突发。
# 用法： scripts/v15_dma4_test.sh
#=============================================================================
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
VL=${VERILATOR:-$ROOT/../.tools/verilator/bin/verilator}
if [ ! -x "$VL" ]; then
  echo "找不到 verilator：$VL" >&2
  exit 1
fi

cd "$ROOT"
OBJ=build/obj_v15_dma4
mkdir -p "$OBJ"

SRCS=(
  rtl/v15/tpu_ecc_secded.sv
  rtl/v15/tpu_l2_smem.sv
  rtl/v15/tpu_mem_if.sv
  rtl/v15/tpu_dma_chan.sv
  rtl/v15/tpu_dma_arb.sv
  rtl/v15/tpu_dma_sched.sv
  sim/v15/tpu_axi_slave.sv
  sim/v15/tpu_dma4_sim_top.sv
)

echo "== verilate tpu_dma4_sim_top"
"$VL" -Wno-fatal --cc -O2 --x-assign fast \
  --top-module tpu_dma4_sim_top \
  --Mdir "$OBJ" -o tb_dma4 \
  --exe sim/v15/tb_dma4.cpp \
  "${SRCS[@]}"

echo "== build"
make -C "$OBJ" -f Vtpu_dma4_sim_top.mk -j"$(nproc 2>/dev/null || echo 4)" >/dev/null

echo "== run"
"$OBJ/tb_dma4"
