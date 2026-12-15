#!/usr/bin/env bash
# 构建 bench/bench_vdot.c（三模式 GEMV 指令数/周期对比）
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
CC="${RISCV_CC:-$ROOT/.tools/riscv/bin/riscv-none-elf-gcc}"
OBJCOPY="${RISCV_OBJCOPY:-$ROOT/.tools/riscv/bin/riscv-none-elf-objcopy}"
OUT="$HERE/build"
UART="${UART_BASE:-0x310b0000}"
TARGET="${1:-nemu}"
mkdir -p "$OUT"
"$CC" -march=rv64gcv -mabi=lp64d -mcmodel=medany -O2 -ffreestanding -fno-builtin \
  -nostdlib -nostartfiles -Wl,-T,"$ROOT/examples/link.ld" -Wl,--gc-sections \
  -I"$ROOT/include" -I"$ROOT/lib" -DUART_BASE="$UART" \
  "$ROOT/examples/start.S" "$ROOT/lib/vdot_lib.c" "$HERE/bench_vdot.c" \
  -o "$OUT/bench_$TARGET.elf"
"$OBJCOPY" -O binary "$OUT/bench_$TARGET.elf" "$OUT/bench_$TARGET.bin"
echo "built $OUT/bench_$TARGET.bin"
