#!/usr/bin/env bash
#=============================================================================
# v15_axil_test.sh -- AXI4-Lite → CSR 桥验证
#
# 构建 tpu_axil_sim_top（tpu_axil_cfg + tpu_v15_csr）并运行 tb_axil：
#   BAR0 读身份、CSR 读写回、队列基址/门铃、越界与非整字写 SLVERR。
# 用法： scripts/v15_axil_test.sh
#=============================================================================
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
VL=${VERILATOR:-$ROOT/../.tools/verilator/bin/verilator}
if [ ! -x "$VL" ]; then
  echo "找不到 verilator：$VL" >&2
  exit 1
fi

cd "$ROOT"
OBJ=build/obj_v15_axil
mkdir -p "$OBJ"

SRCS=(
  rtl/v15/tpu_v15_pkg.sv
  rtl/v15/tpu_v15_csr.sv
  rtl/v15/tpu_axil_cfg.sv
  sim/v15/tpu_axil_sim_top.sv
)

echo "== verilate tpu_axil_sim_top"
"$VL" -Wno-fatal --cc -O2 --x-assign fast \
  --top-module tpu_axil_sim_top \
  --Mdir "$OBJ" -o tb_axil \
  -CFLAGS "-I$ROOT/drv" \
  --exe sim/v15/tb_axil.cpp \
  "${SRCS[@]}"

echo "== build"
make -C "$OBJ" -f Vtpu_axil_sim_top.mk -j"$(nproc 2>/dev/null || echo 4)" >/dev/null

echo "== run"
"$OBJ/tb_axil"
