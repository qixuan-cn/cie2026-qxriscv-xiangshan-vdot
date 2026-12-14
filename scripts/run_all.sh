#!/usr/bin/env bash
# 全量一键回归：单元级 -> 严格 lint -> Chisel 等价性 -> NEMU 自测 -> RTL↔NEMU 协同仿真 -> 基线
# 用法：bash scripts/run_all.sh
# 输出：逐步 PASS/FAIL 汇总；任一步失败即返回非 0。中间日志写入 build/regress/。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
OUT="build/regress"
mkdir -p "$OUT"

VERILATOR="$(command -v verilator || true)"
[ -x .tools/verilator/bin/verilator ] && VERILATOR=".tools/verilator/bin/verilator"
NEMU=".tools/nemu/build/riscv64-nemu-interpreter"

fails=0
run_step() {
  local name="$1"; shift
  echo "== $name =="
  if "$@" > "$OUT/${name// /_}.log" 2>&1; then
    echo "   PASS"
  else
    echo "   FAIL（日志 $OUT/${name// /_}.log）"
    fails=$((fails + 1))
  fi
}

# 1) 单元级：模型自检 + 向量 + C 模型 + 构建 + 3047 条三模式 RTL 仿真 + 波形
run_step "unit" bash scripts/run_unit_tests.sh

# 2) 严格 lint（-Wall 下任何告警都会以非 0 退出）
if [ -n "$VERILATOR" ]; then
  run_step "lint" "$VERILATOR" --lint-only -Wall -Wno-DECLFILENAME \
    rtl/verilog/VDot.v --top-module VDot
else
  echo "== lint ==  SKIP（未找到 verilator）"
  fails=$((fails + 1))
fi

# 3) Chisel 生成 RTL 与 Verilog 版在同一向量集上的等价性
run_step "chisel" bash scripts/run_chisel_equiv.sh

# 4) NEMU 协同仿真：先跑 NEMU 与金标准比对，再用同一用例顺序驱动 RTL 并 diff
if [ -x "$NEMU" ]; then
  # 补丁一致性：文档引用的 patch 必须能反向应用到当前 NEMU 工作树，防止文档与实现漂移
  if ! git -C .tools/nemu apply --check --reverse "$ROOT/patches/nemu-vdot.patch" > /dev/null 2>&1; then
    echo "   patch  : FAIL（patches/nemu-vdot.patch 与 .tools/nemu 工作树不一致）"
    fails=$((fails + 1))
  fi
  run_step "nemu" python3 tests/run_nemu_cosim.py --out "$OUT/01_nemu.log"
  run_step "rtl_export" ./build/obj_dir/tb_vdot build/nemu/cosim_vectors.txt - "$OUT/rtl_export.txt"
  run_step "cosim" python3 tests/run_nemu_cosim.py \
    --rtl-export "$OUT/rtl_export.txt" --out "$OUT/02_cosim.log"
  # 5) 基线等价性与指令数对比
  run_step "baseline" python3 tests/run_nemu_baseline.py --out "$OUT/03_baseline.log"
  # 6) 程序级 FU difftest：连续 vdot 指令流（ref 模型 + NEMU 双独立对拍）
  #    香山 emu 存在时自动加上 DUT 侧比对；长循环下 NEMU 参考模型的向量寄存器
  #    提交状态有已知滞后，故 DUT 侧用 --emu-no-diff（程序自检）。缺失 emu 则
  #    退化为 ref+NEMU 自检（不算失败）。
  if [ -x "$ROOT/build/xs-work/XiangShan/build/emu" ]; then
    run_step "fu_difftest" python3 tests/difftest/fu/run_fu_difftest.py \
      --emu-no-diff --out "$OUT/06_fu_difftest.log"
  else
    echo "== fu_difftest ==  降级：无 emu，仅 ref+NEMU 自检"
    run_step "fu_difftest" python3 tests/difftest/fu/run_fu_difftest.py --no-emu \
      --out "$OUT/06_fu_difftest.log"
  fi
else
  echo "== nemu ==  SKIP（未构建 $NEMU）"
  fails=$((fails + 1))
fi

echo "---------------------------------------------"
if [ "$fails" -eq 0 ]; then
  echo "ALL : PASS"
  exit 0
fi
echo "ALL : FAIL ($fails step(s))"
exit 1
