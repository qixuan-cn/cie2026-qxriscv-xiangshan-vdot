#!/usr/bin/env bash
# CIE2026 vdot: Clang RVV builtin (riscv_vector.td) check.
#   1. positive: __riscv_vdot*_vv_i8m1 -> vdot/vdot4x2/vtdot instructions
#   2. negative: without +xcievdot the builtin is rejected by Sema
#   3. e2e:      clang -S -> patched GNU as -> link -> spike (buf_r[0] == 0x78)
set -uo pipefail
cd "$(dirname "$0")/.."

LLVM_BIN=".tools/src/llvm-project/build/bin"
CLANG="$LLVM_BIN/clang"
GAS=".tools/src/binutils-gdb-gh/build/gas/as-new"
SPIKE=".tools/src/riscv-isa-sim/build/spike"
DTC=".tools/src/dtc"
CC=".tools/riscv/bin/riscv-none-elf-gcc"
OUT="build/clang"
mkdir -p "$OUT"

fail=0
say() { printf '%s\n' "$*"; }

if [ ! -x "$CLANG" ]; then
  say "CLANG SKIP: $CLANG not built"
  exit 0
fi

# --- 1. positive ---
if "$CLANG" --target=riscv64 -march=rv64gcv_xcievdot -O2 -fno-addrsig \
     -S tests/llvm/vdot-builtin.c -o "$OUT/vdot_builtin.s" 2>"$OUT/clang_pos.err"; then
  ok=1
  for insn in "vdot.vv" "vdot4x2.vv" "vtdot.vv"; do
    if grep -qE "^[[:space:]]*$insn[[:space:]]" "$OUT/vdot_builtin.s"; then :; else
      say "CLANG positive: MISSING $insn"; ok=0; fail=1
    fi
  done
  [ "$ok" = 1 ] && say "CLANG builtin positive: PASS"
else
  say "CLANG positive: FAIL (compile error)"
  head -5 "$OUT/clang_pos.err"
  fail=1
fi

# --- 2. negative (feature gate) ---
if "$CLANG" --target=riscv64 -march=rv64gcv -O2 -fno-addrsig \
     -S tests/llvm/vdot-builtin.c -o /dev/null 2>"$OUT/clang_neg.err"; then
  say "CLANG negative: FAIL (builtin accepted without xcievdot)"
  fail=1
elif grep -q "requires at least one of the following extensions: xcievdot" "$OUT/clang_neg.err"; then
  say "CLANG negative (feature gate): PASS"
else
  say "CLANG negative: FAIL (unexpected diagnostic)"
  head -5 "$OUT/clang_neg.err"
  fail=1
fi

# --- 3. e2e: clang -S -> gas -> link -> spike ---
if [ -x "$GAS" ] && [ -x "$SPIKE" ] && [ -x "$CC" ]; then
  if "$CLANG" --target=riscv64 -march=rv64gcv_xcievdot -O2 -fno-addrsig \
       -mcmodel=medany -S tests/llvm/vdot_builtin_e2e.c -o "$OUT/clang_e2e.s" 2>"$OUT/clang_e2e.err" &&
     "$GAS" -march=rv64gcv -mabi=lp64d -o "$OUT/clang_e2e.o" "$OUT/clang_e2e.s" 2>>"$OUT/clang_e2e.err" &&
     "$GAS" -march=rv64gcv -mabi=lp64d -o "$OUT/harness.o" tests/llvm/harness.S 2>>"$OUT/clang_e2e.err" &&
     "$CC" -march=rv64gcv -mabi=lp64d -nostdlib -nostartfiles \
       -Wl,-T,"tests/spike/link_spike.ld" -o "$OUT/clang_e2e.elf" \
       "$OUT/clang_e2e.o" "$OUT/harness.o" 2>>"$OUT/clang_e2e.err"; then
    PATH="$DTC:$PATH" timeout 120 "$SPIKE" --isa=rv64gcv "$OUT/clang_e2e.elf" >/dev/null 2>&1
    if [ $? -eq 0 ]; then
      say "CLANG E2E (clang->as->spike): PASS"
    else
      say "CLANG E2E: FAIL (spike run)"
      fail=1
    fi
  else
    say "CLANG E2E: FAIL (build)"
    tail -5 "$OUT/clang_e2e.err"
    fail=1
  fi
else
  say "CLANG E2E: SKIP (as/spike/gcc missing)"
fi

if [ "$fail" = 0 ]; then
  say "CLANG builtin: PASS"
else
  say "CLANG builtin: FAIL"
fi
exit "$fail"
