#!/usr/bin/env bash
# 验证：GNU as 新指令定义 + spike 自定义指令（需先构建 binutils / spike 补丁）
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GAS="${GAS:-$ROOT/.tools/src/binutils-gdb-gh/build/gas/as-new}"
SPIKE="${SPIKE:-$ROOT/.tools/src/riscv-isa-sim/build/spike}"
DTC="${DTC:-$ROOT/.tools/src/dtc}"
CC="$ROOT/.tools/riscv/bin/riscv-none-elf-gcc"
test -x "$GAS" || { echo "missing GAS: $GAS"; exit 1; }
test -x "$SPIKE" || { echo "missing SPIKE: $SPIKE"; exit 1; }
cd "$ROOT/tests/spike"
"$GAS" -march=rv64gcv -mabi=lp64d -o spike_vdot_test.o spike_vdot_test.S || exit 1
"$CC" -march=rv64gcv -mabi=lp64d -nostdlib -nostartfiles -Wl,-T,link_spike.ld \
  -o spike_vdot_test.elf spike_vdot_test.o || exit 1
PATH="$DTC:$PATH" "$SPIKE" --isa=rv64gcv spike_vdot_test.elf && echo "SPIKE: PASS" || echo "SPIKE: FAIL"
