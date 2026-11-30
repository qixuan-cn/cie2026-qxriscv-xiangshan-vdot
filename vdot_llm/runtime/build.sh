#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
CC="${RISCV_CC:-$ROOT/.tools/riscv/bin/riscv-none-elf-gcc}"
OBJCOPY="${RISCV_OBJCOPY:-$ROOT/.tools/riscv/bin/riscv-none-elf-objcopy}"
OUT="$HERE/build"
mkdir -p "$OUT"

"$CC" -march=rv64gcv -mabi=lp64d -mcmodel=medany -O2 -ffreestanding -fno-builtin \
  -nostdlib -nostartfiles -Wl,-T,"$HERE/link.ld" -Wl,--gc-sections \
  "$HERE/start.S" "$HERE/vdot.S" "$HERE/vdot_matvec.c" -o "$OUT/vdot_matvec.elf"
"$OBJCOPY" -O binary "$OUT/vdot_matvec.elf" "$OUT/vdot_matvec.bin"
SIZE=$(stat -c%s "$OUT/vdot_matvec.bin")
if [ "$SIZE" -ge 65536 ]; then
  echo "kernel image too large: $SIZE >= 65536" >&2
  exit 1
fi
echo "built $OUT/vdot_matvec.bin ($SIZE bytes)"
