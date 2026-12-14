#!/usr/bin/env bash
# 构建 lib/ 的算子库自检程序
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
CC="${RISCV_CC:-$ROOT/.tools/riscv/bin/riscv-none-elf-gcc}"
OBJCOPY="${RISCV_OBJCOPY:-$ROOT/.tools/riscv/bin/riscv-none-elf-objcopy}"
OUT="$HERE/build"
UART="${UART_BASE:-0x310b0000}"
mkdir -p "$OUT"

"$CC" -march=rv64gcv -mabi=lp64d -mcmodel=medany -O2 -ffreestanding -fno-builtin \
  -nostdlib -nostartfiles -Wl,-T,"$ROOT/examples/link.ld" -Wl,--gc-sections \
  -I"$ROOT/include" -I"$HERE" -DUART_BASE="$UART" \
  "$ROOT/examples/start.S" "$HERE/vdot_lib.c" "$HERE/test_vdot_lib.c" \
  -o "$OUT/test_vdot_lib.elf"
"$OBJCOPY" -O binary "$OUT/test_vdot_lib.elf" "$OUT/test_vdot_lib.bin"
echo "built $OUT/test_vdot_lib.bin ($(stat -c%s "$OUT/test_vdot_lib.bin") bytes)"
