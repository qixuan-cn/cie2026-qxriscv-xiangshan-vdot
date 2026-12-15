#!/usr/bin/env bash
# 修复后 emu 全量回归：directed / illegal / dual / 三模式 perf
set -uo pipefail
ROOT=/home/dbqxxs/xsriscv/cieriscv
XS=$ROOT/build/xs-work/XiangShan
EMU=$XS/build/emu
BIN=$ROOT/build/phase2/xs_emu
LOG=$ROOT/docs/phase2/logs
DIFF=$ROOT/.tools/nemu/build/riscv64-nemu-interpreter-so
for name in vdot_directed vdot_illegal vdot_dual_directed perf_empty perf_vdot perf_rvv perf_scalar perf_vdot4x2 perf_vtdot; do
  echo "===== $name ====="
  if [ "$name" = "vdot_illegal" ]; then opt="--no-diff"; else opt="--diff=$DIFF"; fi
  ( cd "$XS" && timeout 1800 "$EMU" -i "$BIN/$name.bin" "$opt" ) > "$LOG/xs_emu_${name}_postfix.log" 2>&1
  echo "EXIT=$?"
  grep -aE 'HIT GOOD TRAP|HIT BAD TRAP|DIRECTED|DUAL|ILLEGAL|PERF result' "$LOG/xs_emu_${name}_postfix.log" | sed 's/\x1b\[[0-9;]*m//g' | tail -3
done
echo ALLDONE
