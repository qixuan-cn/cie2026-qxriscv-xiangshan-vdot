#!/usr/bin/env bash
#=============================================================================
# v15_overlap_test.sh -- A27 描述符级并发预取 / DMA-计算重叠测试
#
# 构建 tpu_v15_overlap_sim_top（tpu_v15_tile_top 以 PREFETCH=1 例化），
# 提交一条长 GEMM + 同队列紧随的 OP_DMA，验证预取 DMA 与计算重叠、
# 两条 CQ 按序完成、SQ_HEAD/ICOUNT 前进 2、OVERLAP_CYC>0。
# 用法： scripts/v15_overlap_test.sh
#=============================================================================
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
VL=${VERILATOR:-$ROOT/../.tools/verilator/bin/verilator}
if [ ! -x "$VL" ]; then
  echo "找不到 verilator：$VL" >&2
  exit 1
fi

cd "$ROOT"
OBJ=build/obj_v15_overlap
mkdir -p "$OBJ"

# 注意顺序：tpu_mem_if 必须在 dma_engine 之前；chan/arb/sched 在 sched/engine 之前。
SRCS=(
  rtl/tpu_pkg.sv
  rtl/tpu_act.sv
  rtl/tpu_tmem.sv
  rtl/tpu_mxu.sv" "$ROOT/rtl/tpu_mxu_gs.sv" "$ROOT/rtl/tpu_mxu_i8.sv" "$ROOT/rtl/tpu_mxu_i4.sv" "$ROOT/rtl/tpu_mxu_fp.sv
  rtl/tpu_quant.sv
  rtl/tpu_copy.sv
  rtl/tpu_csr.sv
  rtl/tpu_top.sv
  rtl/v15/tpu_v15_pkg.sv
  rtl/v15/tpu_v15_csr.sv
  rtl/v15/tpu_cmd_proc.sv
  rtl/v15/tpu_tile_adapter.sv
  rtl/v15/tpu_v15_tile_top.sv
  rtl/v15/tpu_ecc_secded.sv
  rtl/v15/tpu_l2_smem.sv
  rtl/v15/tpu_l2_window.sv
  rtl/v15/tpu_mem_if.sv
  rtl/v15/tpu_dma_chan.sv
  rtl/v15/tpu_dma_arb.sv
  rtl/v15/tpu_dma_sched.sv
  rtl/v15/tpu_dma_engine.sv
  sim/v15/tpu_axi_slave.sv
  sim/v15/tpu_host_mem.sv
  sim/v15/tpu_v15_overlap_sim_top.sv
)

echo "== verilate tpu_v15_overlap_sim_top"
"$VL" -Wno-fatal --cc -O2 --x-assign fast \
  --top-module tpu_v15_overlap_sim_top \
  --Mdir "$OBJ" -o tb_overlap \
  -CFLAGS "-I$ROOT/drv" \
  --exe sim/v15/tb_overlap.cpp \
  "${SRCS[@]}"

echo "== build"
make -C "$OBJ" -f Vtpu_v15_overlap_sim_top.mk -j"$(nproc 2>/dev/null || echo 4)" >/dev/null

echo "== run"
"$OBJ/tb_overlap"
