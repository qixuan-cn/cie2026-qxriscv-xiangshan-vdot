#!/usr/bin/env bash
# 端到端：LLVM IR -> llc -> GNU as -> ld -> spike（用 LLVM intrinsic 选出的 vdot.vv 实际执行）
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LLC="${LLC:-$ROOT/.tools/src/llvm-project/build/bin/llc}"
GAS="${GAS:-$ROOT/.tools/src/binutils-gdb-gh/build/gas/as-new}"
SPIKE="${SPIKE:-$ROOT/.tools/src/riscv-isa-sim/build/spike}"
DTC="${DTC:-$ROOT/.tools/src/dtc}"
CC="$ROOT/.tools/riscv/bin/riscv-none-elf-gcc"
OUT="$ROOT/build/llvm"; mkdir -p "$OUT"
set -e
$LLC -mtriple=riscv64 -mattr=+v,+xcievdot -code-model=medium -o "$OUT/vdot_intrinsic.s" "$ROOT/tests/llvm/vdot_intrinsic.ll"
$GAS -march=rv64gcv -mabi=lp64d -o "$OUT/vdot_intrinsic.o" "$OUT/vdot_intrinsic.s"
$GAS -march=rv64gcv -mabi=lp64d -o "$OUT/harness.o" "$ROOT/tests/llvm/harness.S"
$CC -march=rv64gcv -mabi=lp64d -nostdlib -nostartfiles -Wl,-T,"$ROOT/tests/spike/link_spike.ld" \
  -o "$OUT/llvm_vdot_e2e.elf" "$OUT/vdot_intrinsic.o" "$OUT/harness.o"
set +e
PATH="$DTC:$PATH" "$SPIKE" --isa=rv64gcv "$OUT/llvm_vdot_e2e.elf"
rc=$?
[ $rc -eq 0 ] && echo 'LLVM E2E (llc->as->spike): PASS' || { echo "LLVM E2E: FAIL (rc=$rc)"; exit 1; }
