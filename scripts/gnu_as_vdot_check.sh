#!/usr/bin/env bash
# 验证 binutils 补丁：GNU as / objdump 能否直接识别 vdot 三条指令
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GAS="${GAS:-$ROOT/.tools/src/binutils-gdb-gh/build/gas/as-new}"
OD="${OD:-$ROOT/.tools/src/binutils-gdb-gh/build/binutils/objdump}"
TMP=$(mktemp -d)
cat > "$TMP/t.s" <<'EOF'
    .text
    vdot.vv v3, v1, v2
    vdot4x2.vv v12, v4, v5
    vtdot.vv v13, v10, v11
EOF
"$GAS" -march=rv64gcv -mabi=lp64d -o "$TMP/t.o" "$TMP/t.s" || exit 1
"$OD" -d "$TMP/t.o" | grep -E 'vdot|vtdot' || exit 1
"$OD" -d "$TMP/t.o" | grep -q 'fe2081d7.*vdot.vv' || { echo 'BAD vdot encoding'; exit 1; }
"$OD" -d "$TMP/t.o" | grep -q 'fa520657.*vdot4x2.vv' || { echo 'BAD vdot4x2 encoding'; exit 1; }
"$OD" -d "$TMP/t.o" | grep -q 'f6b506d7.*vtdot.vv' || { echo 'BAD vtdot encoding'; exit 1; }
echo 'GNU as / objdump: PASS'
