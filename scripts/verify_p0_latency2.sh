#!/bin/bash
# P0 验收：latency=2 是否修复多条 vdot 在飞写回缺陷
# 判据：diag_vdot2.py 在 emu 上输出 v12=00000078, v13=00000010
set -uo pipefail
ROOT=/home/dbqxxs/xsriscv/cieriscv
LOG=$ROOT/docs/phase2/logs/12_emu_rebuild_latency2.log
echo "[p0] waiting for emu rebuild..."
while ! grep -q '^EXIT=' "$LOG" 2>/dev/null; do sleep 30; done
rc=$(grep '^EXIT=' "$LOG" | tail -1 | cut -d= -f2)
echo "[p0] rebuild EXIT=$rc"
[ "$rc" = "0" ] || { echo '[p0] BUILD FAILED'; exit 1; }
cd "$ROOT"
echo "[p0] verifying RTL pipe depth"
grep -o 'ctrlPipe_[0-9]' build/xs-work/XiangShan/build/rtl/VDotUnit.sv | sort -u
echo "[p0] building diag_vdot2 emu image"
python3 tests/difftest/fu/diag_vdot2.py --emu > /tmp/p0_diag_build.log 2>&1
echo "[p0] running diag_vdot2 on emu"
cd build/xs-work/XiangShan
timeout 900 ./build/emu -i $ROOT/build/difftest_fu/diag_vdot2.bin --no-diff \
  > $ROOT/docs/phase2/logs/13_p0_verify_latency2.log 2>&1
echo "[p0] emu exit=$?"
echo '[p0] result:'
grep -aoE '[0-9a-f]{8} [0-9a-f]{8}' $ROOT/docs/phase2/logs/13_p0_verify_latency2.log | head -1
echo '[p0] expect: 00000078 00000010'
