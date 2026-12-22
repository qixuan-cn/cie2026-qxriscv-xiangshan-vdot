#!/usr/bin/env bash
# VDot 形式化验证：Yosys sat 时间归纳证明（无界）
#   性质见 formal/vdot_formal.v 的 p1..p7
set -uo pipefail
cd "$(dirname "$0")/.."

YOSYS="${YOSYS:-.tools/yosys/usr/bin/yosys}"
HARNESS="formal/vdot_formal.v"
RTL="rtl/verilog/VDot.v"

PROPS="-prove p1 1 -prove p2 1 -prove p3 1 -prove p4 1 -prove p5 1 -prove p6a 1 -prove p6b 1 -prove p7 1"

echo "=== 1) 形式化证明（时间归纳，induction length 自适应）==="
timeout 1800 "$YOSYS" -p "read_verilog -formal -sv $HARNESS $RTL; prep -top vdot_formal -flatten; \
sat -seq 4 -tempinduct -set-init-zero -set-at 1 reset 0 -set-at 2 reset 0 -set-at 3 reset 0 -set-at 4 reset 0 \
    $PROPS" > build/formal_vdot.log 2>&1
rc=$?
grep -E 'SAT proof|SUCCESS|FAIL|Induction step|Time spent' build/formal_vdot.log | tail -6

if ! grep -q 'Induction step proven: SUCCESS' build/formal_vdot.log; then
  echo "FORMAL VDot: FAIL (proof did not succeed)"
  exit 1
fi
echo "FORMAL VDot (induction): PASS"

echo
echo "=== 2) 变异测试（把参考模型改错，证明必须失败）==="
sed "s|(code == 2'b10) ? -{a\\[7\\], a} : 9'sd0;|(code == 2'b10) ? -{a[7], a} : (code == 2'b11) ? {a[7], a} : 9'sd0;|" \
  "$HARNESS" > build/vdot_formal_mut.v
if grep -q "2'b11" build/vdot_formal_mut.v; then
  timeout 600 "$YOSYS" -p "read_verilog -formal -sv build/vdot_formal_mut.v $RTL; prep -top vdot_formal -flatten; \
sat -seq 3 -tempinduct-baseonly -maxsteps 3 -set-init-zero -set-at 1 reset 0 -set-at 2 reset 0 -set-at 3 reset 0 \
    -prove p1 1" > build/formal_vdot_mut.log 2>&1
  if grep -q 'FAIL!' build/formal_vdot_mut.log; then
    echo "MUTATION: PASS（改错参考模型 → 证明失败，harness 非空真）"
  else
    echo "MUTATION: FAIL（改错了却证明通过 → harness 有问题）"
    exit 1
  fi
else
  echo "MUTATION: SKIP（sed 未命中）"
fi
echo
echo "FORMAL VDot: PASS"
