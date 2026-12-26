#!/usr/bin/env bash
#=============================================================================
# demo_sim.sh -- VDOT-LLM 模拟环境体验（无需硬件、无需上板）
#
#   1) 宿主侧 NumPy 生成（int8 量化，少量 token）
#   2) NEMU 逐位验证（vdot.vv / vdot4x2.vv / vtdot.vv 三模式）
#
# 用法：
#   bash vdot_llm/tests/demo_sim.sh            # 完整（约 3~5 分钟）
#   bash vdot_llm/tests/demo_sim.sh --fast     # 只跑验证（跳过生成）
#
# 需要：python 带 numpy + tokenizers（本机用 build/pdfenv/bin/python）
#=============================================================================
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
PY=${PY:-$ROOT/build/pdfenv/bin/python}
[ -x "$PY" ] || PY=python3
MODE=${1:-}

echo "== [1/2] 宿主侧生成（int8 量化） =="
if [ "$MODE" != "--fast" ]; then
  "$PY" "$ROOT/vdot_llm/host/generate.py" --max-new-tokens 8 2>&1 | tail -12
else
  echo "  （--fast：跳过）"
fi

echo
echo "== [2/2] NEMU 逐位验证（三模式） =="
"$PY" "$ROOT/vdot_llm/tests/verify_nemu.py" 2>&1 | grep -E '===|PASS|FAIL|RESULT'

echo
echo "== 完成 =="
