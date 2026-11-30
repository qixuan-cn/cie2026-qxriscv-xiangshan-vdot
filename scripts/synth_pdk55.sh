#!/bin/bash
# icsprout55（浙江创新 55nm）标准单元映射综合：vdot 三模式功能单元面积
#
# 用法: scripts/synth_pdk55.sh [liberty路径]
#
# liberty 来源（Release 资产，非 git 树内文件）：
#   https://github.com/openecos-projects/icsprout55-pdk/releases/download/v2-2026.10.28/ICsprout55_SC9T_BASIC_SVT_liberty_nldm.tar.bz2
#   解包得到 liberty/ICsprout55_9TSVT_tt_v1p2_25c_basic_nldm.lib
#   SHA256: 3b1f37c3a9f2a51bb88e9d89414605d3a52a7b0aec69971b57715cc404a4c08a
# 默认放置于 build/pdk/liberty/（build/ 为本地生成目录，不入库）。
#
# 说明：该库只有异步复位/无复位触发器，RTL 的同步复位经 dfflegalize 展开为
#       DFF + 复位 MUX（面积口径偏保守）；组合逻辑由 ABC 按 liberty 面积映射。
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
YOSYS="$ROOT/.tools/yosys/usr/bin/yosys"
LIB="${1:-$ROOT/build/pdk/liberty/ICsprout55_9TSVT_tt_v1p2_25c_basic_nldm.lib}"
OUT="$ROOT/build/synth/vdot_pdk55"
LOG="$ROOT/docs/phase4/07_yosys_synth_pdk55.log"

if [ ! -f "$LIB" ]; then
  echo "[错误] 未找到 liberty: $LIB" >&2
  echo "请先下载并解包 ICsprout55_SC9T_BASIC_SVT_liberty_nldm.tar.bz2（见脚本头部注释）" >&2
  exit 1
fi

mkdir -p "$OUT"
cd "$ROOT"
"$YOSYS" -l "$LOG" -p "
  read_liberty -lib $LIB
  read_verilog -sv rtl/verilog/VDot.v
  hierarchy -top VDot
  proc
  opt
  memory
  opt
  fsm
  opt
  techmap
  opt
  dfflegalize -cell \$_DFF_?_ 0 -cell \$_DFF_?N?_ 0
  dfflibmap -liberty $LIB
  abc -liberty $LIB
  opt -fast
  clean -purge
  tee -o $OUT/stat.txt stat -liberty $LIB
  write_verilog -noexpr -noattr $OUT/VDot_pdk55_mapped.v
"
grep -E "Chip area|Number of cells|Number of public wires" "$OUT/stat.txt" || true
echo "[完成] 面积明细: $OUT/stat.txt；综合日志: $LOG"
