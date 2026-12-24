#!/usr/bin/env bash
# build_fpga_rtl.sh —— RiscvTpu FPGA 变体：sv2v 转 Verilog-2001
#   FPGA 包：MCOLS 8->2、ACT_BLOCKS 32->8、TMEM_WORDS 16384->4096
#   用法： scripts 或直接 bash fpga/anlogic/riscvtpu/build_fpga_rtl.sh
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SV2V=${SV2V:-$ROOT/.tools/sv2v/sv2v}
OUT=${1:-$ROOT/build/riscvtpu_fpga_rtl.v}
cd "$ROOT/RiscvTpu"
"$SV2V" ../fpga/anlogic/riscvtpu/tpu_pkg_fpga.sv \
        rtl/tpu_act.sv rtl/tpu_tmem.sv rtl/tpu_mxu.sv rtl/tpu_quant.sv \
        rtl/tpu_copy.sv rtl/tpu_csr.sv rtl/tpu_top.sv > "$OUT"
echo "wrote $OUT ($(wc -l < "$OUT") lines)"
