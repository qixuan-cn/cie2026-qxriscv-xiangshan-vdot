#!/usr/bin/env bash
# OpenSTA 综合级 STA：ICSprout55 liberty + Yosys 映射网表（pre-layout，无线负载）
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STA="${STA:-$ROOT/.tools/src/OpenSTA/build/sta}"
LIB="${LIB:-$ROOT/build/pdk/liberty/liberty/ICsprout55_9TSVT_tt_v1p2_25c_basic_nldm.lib}"
NET="${NET:-$ROOT/build/synth/vdot_pdk55/VDot_pdk55_mapped.v}"
TMP=$(mktemp)
cat > "$TMP" <<TCL
read_liberty $LIB
read_verilog $NET
link_design VDot
create_clock -name clk -period 10 [get_ports clk]
report_checks
TCL
"$STA" -exit "$TMP"
