#!/usr/bin/env bash
# RiscvTpu 综合脚本（D15）：sv2v → Yosys
#   用法： scripts/synth.sh [模块名]     默认 tpu_csr
#   依赖： .tools/sv2v/sv2v、.tools/yosys/usr/bin/yosys
#   注意： 含 tpu_mxu 时 Yosys 的 read_verilog/proc 极慢（>5 min），请用长超时或换商业工具
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SV2V=$ROOT/../.tools/sv2v/sv2v
YOSYS=${YOSYS:-$ROOT/../.tools/yosys/usr/bin/yosys}
TOP=${1:-tpu_csr}
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

if [ ! -x "$SV2V" ]; then
  echo "找不到 sv2v：$SV2V（可从 https://github.com/zachjs/sv2v/releases 下载）" >&2
  exit 1
fi

cd "$ROOT"
# 选模块：含 mxu 的全量转换 vs 不含 mxu 的小模块
if [ "$TOP" = "tpu_mxu" ] || [ "$TOP" = "tpu_top" ]; then
  SRCS="rtl/tpu_pkg.sv rtl/tpu_act.sv rtl/tpu_tmem.sv rtl/tpu_mxu.sv" "$ROOT/rtl/tpu_mxu_gs.sv" "$ROOT/rtl/tpu_mxu_i8.sv" "$ROOT/rtl/tpu_mxu_i4.sv" "$ROOT/rtl/tpu_mxu_fp.sv rtl/tpu_quant.sv rtl/tpu_copy.sv rtl/tpu_csr.sv rtl/tpu_top.sv"
else
  SRCS="rtl/tpu_pkg.sv rtl/tpu_act.sv rtl/tpu_tmem.sv rtl/tpu_quant.sv rtl/tpu_copy.sv rtl/tpu_csr.sv rtl/tpu_top.sv"
fi
echo "== sv2v ($TOP) =="
"$SV2V" $SRCS > "$TMP/tpu.v" || { echo "sv2v 失败"; exit 1; }
echo "   $(wc -l < "$TMP/tpu.v") 行 Verilog-2001"

echo "== yosys synth -top $TOP =="
timeout ${SYNTH_TIMEOUT:-300} "$YOSYS" -p "read_verilog $TMP/tpu.v; hierarchy -check -top $TOP; synth -top $TOP; stat" 2>&1 | \
  grep -E 'Number of cells|^ +\$|Printing statistics|ERROR' | tail -30
