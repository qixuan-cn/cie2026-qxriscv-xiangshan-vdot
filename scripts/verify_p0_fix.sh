#!/bin/bash
# P0 修复验收：VDotUnit 源操作数流水化后，2 条背靠背 vdot 应正确
set -uo pipefail
ROOT=/home/dbqxxs/xsriscv/cieriscv
LOG=$ROOT/docs/phase2/logs/18_emu_rebuild_p0fix.log
echo "[p0] waiting for rebuild..."
while ! grep -q '^EXIT=' "$LOG" 2>/dev/null; do sleep 30; done
rc=$(grep '^EXIT=' "$LOG" | tail -1 | cut -d= -f2)
echo "[p0] rebuild EXIT=$rc"
[ "$rc" = "0" ] || { echo '[p0] BUILD FAILED'; exit 1; }
cd "$ROOT"
echo "[p0] building diag_vdot2 emu image"
python3 tests/difftest/fu/diag_vdot2.py --emu > /tmp/p0fix_diag.log 2>&1
echo "[p0] running diag_vdot2 on emu"
cd build/xs-work/XiangShan
timeout 900 ./build/emu -i $ROOT/build/difftest_fu/diag_vdot2.bin --no-diff \
  > $ROOT/docs/phase2/logs/19_p0_verify_fix.log 2>&1
echo "[p0] emu exit=$?"
echo '[p0] result:'
grep -aoE '[0-9a-f]{8} [0-9a-f]{8}' $ROOT/docs/phase2/logs/19_p0_verify_fix.log | head -1
echo '[p0] expect: 00000078 00000010'
