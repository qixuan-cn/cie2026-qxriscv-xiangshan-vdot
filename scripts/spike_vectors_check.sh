#!/usr/bin/env bash
# spike 全量向量自检：tests/vectors/vdot_vectors.txt 的 3032 条可运行用例
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GAS="${GAS:-$ROOT/.tools/src/binutils-gdb-gh/build/gas/as-new}"
SPIKE="${SPIKE:-$ROOT/.tools/src/riscv-isa-sim/build/spike}"
DTC="${DTC:-$ROOT/.tools/src/dtc}"
CC="$ROOT/.tools/riscv/bin/riscv-none-elf-gcc"
python3 "$ROOT/tests/spike/gen_spike_vectors.py"
"$GAS" -march=rv64gcv -mabi=lp64d -o "$ROOT/build/spike/spike_vectors.o" "$ROOT/build/spike/spike_vectors.S"
"$CC" -march=rv64gcv -mabi=lp64d -nostdlib -nostartfiles -Wl,-T,"$ROOT/tests/spike/link_spike.ld" \
  -o "$ROOT/build/spike/spike_vectors.elf" "$ROOT/build/spike/spike_vectors.o"
PATH="$DTC:$PATH" "$SPIKE" --isa=rv64gcv "$ROOT/build/spike/spike_vectors.elf" && echo "SPIKE vectors: PASS (3032)" || { echo "SPIKE vectors: FAIL"; exit 1; }
