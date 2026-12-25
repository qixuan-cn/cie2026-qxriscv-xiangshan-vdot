#!/usr/bin/env bash
#=============================================================================
# v15_desc_test.sh -- 描述符生成器 + runtime 提交 API 端到端测试
#
# 构建 tpu_v15_tile_sim_top（真实 tile）+ drv/tpu_lib.c，运行 tb_desc：
# 生成器字布局、形状行步长、tpu_submit_desc 跑 COPY、OP_DMA 双向、
# 参数校验与非法 prec 的 RTL 错误码。
# 用法： scripts/v15_desc_test.sh
#=============================================================================
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
VL=${VERILATOR:-$ROOT/../.tools/verilator/bin/verilator}
if [ ! -x "$VL" ]; then
  echo "找不到 verilator：$VL" >&2
  exit 1
fi

cd "$ROOT"
OBJ=build/obj_v15_desc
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
  sim/v15/tpu_v15_tile_sim_top.sv
)

echo "== verilate tpu_v15_tile_sim_top (desc test)"
"$VL" -Wno-fatal --cc -O2 --x-assign fast \
  --top-module tpu_v15_tile_sim_top \
  --Mdir "$OBJ" -o tb_desc \
  -CFLAGS "-I$ROOT/drv" \
  --exe sim/v15/tb_desc.cpp \
  --exe sim/v15/tpu_sim_backend.cpp \
  --exe drv/tpu_lib.c \
  "${SRCS[@]}"

echo "== build"
make -C "$OBJ" -f Vtpu_v15_tile_sim_top.mk -j"$(nproc 2>/dev/null || echo 4)" >/dev/null

echo "== run"
"$OBJ/tb_desc"
