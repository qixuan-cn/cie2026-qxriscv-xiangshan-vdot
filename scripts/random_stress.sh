#!/usr/bin/env bash
# 大规模随机压力：gen_vectors 生成 N 条/模式随机向量 -> FU difftest（ref+NEMU 自检）
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
N="${1:-350000}"
SEED="${2:-20261217}"
OUT="$ROOT/build/stress"
mkdir -p "$OUT"
python3 "$ROOT/tests/gen_vectors.py" -o "$OUT/vdot_vectors_big.txt" \
  --random "$N" --corner 1000 --int4-random "$N" --int4-corner 1000 \
  --tern-random "$N" --tern-corner 1000 --seed "$SEED"
python3 "$ROOT/tests/difftest/fu/run_fu_difftest.py" \
  --vectors "$OUT/vdot_vectors_big.txt" --no-emu \
  --configs int8:1,int4x2:1,vtdot:1 --cases "$N" --max-instr 200000000 \
  --out "$OUT/stress.log"
