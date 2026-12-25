#!/usr/bin/env bash
#=============================================================================
# mem_perf.sh -- T4：bank 冲突 / 双通道 DRAM 监视器（不改变数据通路）
#
#   用带 NBANK 参数的 Verilator 构建跑 GEMM 用例，打印每次 64B 读的
#   请求数 / 冲突数 / 累计等待拍数 / 总周期 → 带宽与利用率结论。
#
# 用法： scripts/mem_perf.sh [NBANK] [BANK_BYTES] [CHANNELS] [T_RC]
#   默认： NBANK=8 BANK_BYTES=4096 CHANNELS=1 T_RC=8
#=============================================================================
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
VL=${VERILATOR:-$ROOT/../.tools/verilator/bin/verilator}
NBANK=${1:-8}
BANK_BYTES=${2:-4096}
CHANNELS=${3:-1}
T_RC=${4:-8}
OBJ="$ROOT/build/obj_memperf"
CASES="$ROOT/build/cases"

echo "[1/2] 构建 mem_perf 仿真（NBANK=$NBANK BANK_BYTES=$BANK_BYTES CHANNELS=$CHANNELS T_RC=$T_RC）"
"$VL" -Wno-fatal --cc -O2 --x-assign fast --x-initial fast -sv \
      --top-module tpu_sim_top --Mdir "$OBJ" --exe sim/tb_tpu.cpp -o tb_memperf \
      -GNBANK="$NBANK" -GBANK_BYTES="$BANK_BYTES" -GCHANNELS="$CHANNELS" -GT_RC="$T_RC" \
      rtl/tpu_pkg.sv rtl/tpu_act.sv rtl/tpu_tmem.sv rtl/tpu_mxu.sv" "$ROOT/rtl/tpu_mxu_gs.sv" "$ROOT/rtl/tpu_mxu_i8.sv" "$ROOT/rtl/tpu_mxu_i4.sv" "$ROOT/rtl/tpu_mxu_fp.sv rtl/tpu_quant.sv \
      rtl/tpu_copy.sv rtl/tpu_csr.sv rtl/tpu_top.sv sim/tpu_mem_model.sv sim/tpu_sim_top.sv \
      > "$ROOT/build/mem_perf_build.log" 2>&1
make -C "$OBJ" -f Vtpu_sim_top.mk -j8 >> "$ROOT/build/mem_perf_build.log" 2>&1

echo "[2/2] 跑用例并收集 MEMPERF"
for c in "$CASES"/chain_nop_gemm.case "$CASES"/quant_then_gemm.case "$CASES"/wpb2_i8_8x8_k128.case "$CASES"/wpb2_i8_64x8_k256.case "$CASES"/wpb2_util_i8_64x8_k2048.case "$CASES"/tern_8x8_k192.case "$CASES"/copy_d2d_3x64_ldb128.case; do
  [ -f "$c" ] || continue
  tmp=$(mktemp)
  cp "$c" "$tmp"
  echo "E_MEMPERF" >> "$tmp"
  out=$("$OBJ/tb_memperf" "$tmp" 2>/dev/null | grep -E 'MEMPERF|SUMMARY' || true)
  rm -f "$tmp"
  echo "== $(basename "$c")"
  echo "$out"
done
