#!/usr/bin/env bash
# 构建 examples/vdot_demo：用 riscv_vdot.h intrinsic 的裸机程序
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
CC="${RISCV_CC:-$ROOT/.tools/riscv/bin/riscv-none-elf-gcc}"
OBJCOPY="${RISCV_OBJCOPY:-$ROOT/.tools/riscv/bin/riscv-none-elf-objcopy}"
OUT="$HERE/build"
UART="${UART_BASE:-0x310b0000}"
mkdir -p "$OUT"

"$CC" -march=rv64gcv -mabi=lp64d -mcmodel=medany -O2 -ffreestanding -fno-builtin \
  -nostdlib -nostartfiles -Wl,-T,"$HERE/link.ld" -Wl,--gc-sections \
  -I"$ROOT/include" -DUART_BASE="$UART" \
  "$HERE/start.S" "$HERE/vdot_demo.c" -o "$OUT/vdot_demo.elf"
"$OBJCOPY" -O binary "$OUT/vdot_demo.elf" "$OUT/vdot_demo.bin"
echo "built $OUT/vdot_demo.bin ($(stat -c%s "$OUT/vdot_demo.bin") bytes)"
