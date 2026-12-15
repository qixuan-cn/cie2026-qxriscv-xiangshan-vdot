#!/usr/bin/env bash
# 验证 LLVM MC 的三条 vdot 指令（feature gate + 汇编 + 反汇编）
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MC="${MC:-$ROOT/.tools/src/llvm-project/build/bin/llvm-mc}"
ASM="$MC -triple=riscv64"
fails=0

# 1) 未启用 Xcievdot 时应拒绝
gate=$(printf 'vdot.vv v3, v1, v2\n' | $ASM -mattr=+v -show-encoding 2>&1 || true)
if echo "$gate" | grep -q 'requires the following'; then
  echo 'feature gate: OK (without +xcievdot rejected)'
else
  echo 'feature gate: FAIL (should require Xcievdot)'; fails=$((fails+1))
fi

# 2) 启用后应能汇编出正确编码
out=$(printf 'vdot.vv v3, v1, v2\nvdot4x2.vv v12, v4, v5\nvtdot.vv v13, v10, v11\n' | \
  $ASM -mattr=+v,+xcievdot -show-encoding 2>&1)
echo "$out"
echo "$out" | grep -q '0xfe,0x81,0x20,0xd7\|0xd7,0x81,0x20,0xfe' || { echo 'vdot encoding FAIL'; fails=$((fails+1)); }
echo "$out" | grep -q '0xfa,0x52,0x06,0x57\|0x57,0x06,0x52,0xfa' || { echo 'vdot4x2 encoding FAIL'; fails=$((fails+1)); }
echo "$out" | grep -q '0xf6,0xb5,0x06,0xd7\|0xd7,0x06,0xb5,0xf6' || { echo 'vtdot encoding FAIL'; fails=$((fails+1)); }

# 3) 反汇编
dis=$(printf '0xd7 0x81 0x20 0xfe\n0x57 0x06 0x52 0xfa\n0xd7 0x06 0xb5 0xf6\n' | $ASM -mattr=+v,+xcievdot -disassemble 2>&1)
echo "$dis"
echo "$dis" | grep -q 'vdot.vv' || { echo 'vdot disasm FAIL'; fails=$((fails+1)); }
echo "$dis" | grep -q 'vdot4x2.vv' || { echo 'vdot4x2 disasm FAIL'; fails=$((fails+1)); }
echo "$dis" | grep -q 'vtdot.vv' || { echo 'vtdot disasm FAIL'; fails=$((fails+1)); }

[ $fails -eq 0 ] && echo 'LLVM MC: PASS' || { echo "LLVM MC: FAIL ($fails)"; exit 1; }
