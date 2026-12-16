#!/usr/bin/env bash
# 运行 LLVM 风格的 vdot 回归测试（MC + CodeGen，FileCheck 校验，含负例门控）
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
B="${B:-$ROOT/.tools/src/llvm-project/build/bin}"
T="$ROOT/tests/llvm"
TMP="$(mktemp -d)"; fails=0

# 1) MC 正例（三条指令编码）
if $B/llvm-mc -triple=riscv64 -mattr=+v,+xcievdot -show-encoding "$T/vdot-mc.s" | $B/FileCheck "$T/vdot-mc.s"; then
  echo 'MC positive: PASS'
else echo 'MC positive: FAIL'; fails=$((fails+1)); fi

# 2) MC 负例（未启用 Xcievdot 应报 requires）
$B/llvm-mc -triple=riscv64 -mattr=+v -show-encoding "$T/vdot-mc.s" > "$TMP/mc_noext.txt" 2>&1
if $B/FileCheck "$T/vdot-mc.s" --check-prefix=CHECK-NOEXT < "$TMP/mc_noext.txt"; then
  echo 'MC negative (feature gate): PASS'
else echo 'MC negative: FAIL'; fails=$((fails+1)); fi

# 3) CodeGen 正例（三条 intrinsic 选成三条指令）
if $B/llc -mtriple=riscv64 -mattr=+v,+xcievdot < "$T/vdot-intrinsic.ll" | $B/FileCheck "$T/vdot-intrinsic.ll"; then
  echo 'CodeGen positive: PASS'
else echo 'CodeGen positive: FAIL'; fails=$((fails+1)); fi

# 4) CodeGen 负例（未启用 Xcievdot 应 Cannot select）
{ $B/llc -mtriple=riscv64 -mattr=+v < "$T/vdot-intrinsic.ll" > "$TMP/cg_noext.txt" 2>&1; } 2>/dev/null
if $B/FileCheck "$T/vdot-intrinsic.ll" --check-prefix=CHECK-NOEXT < "$TMP/cg_noext.txt"; then
  echo 'CodeGen negative (feature gate): PASS'
else echo 'CodeGen negative: FAIL'; fails=$((fails+1)); fi

rm -rf "$TMP"
[ $fails -eq 0 ] && echo 'LLVM lit-style: PASS' || { echo "LLVM lit-style: FAIL ($fails)"; exit 1; }
