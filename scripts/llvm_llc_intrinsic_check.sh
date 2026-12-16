#!/usr/bin/env bash
# 验证 LLVM IR intrinsic -> 汇编（llc）：三条 vdot 指令 + Xcievdot 门控
# 注意：LLVM 里 vint8m1_t = nxv8i8（vscale = VLEN/64），不是 nxv16i8。
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LLC="${LLC:-$ROOT/.tools/src/llvm-project/build/bin/llc}"
TMP="$(mktemp -d)"
fails=0

cat > "$TMP/vdot.ll" <<'EOF'
define <vscale x 2 x i32> @t_vdot(<vscale x 8 x i8> %a, <vscale x 8 x i8> %b) {
  %r = call <vscale x 2 x i32> @llvm.riscv.vdot.vv.nxv2i32.nxv8i8.nxv8i8(<vscale x 8 x i8> %a, <vscale x 8 x i8> %b)
  ret <vscale x 2 x i32> %r
}
define <vscale x 2 x i32> @t_vdot4x2(<vscale x 8 x i8> %a, <vscale x 8 x i8> %b) {
  %r = call <vscale x 2 x i32> @llvm.riscv.vdot4x2.vv.nxv2i32.nxv8i8.nxv8i8(<vscale x 8 x i8> %a, <vscale x 8 x i8> %b)
  ret <vscale x 2 x i32> %r
}
define <vscale x 2 x i32> @t_vtdot(<vscale x 8 x i8> %a, <vscale x 8 x i8> %b) {
  %r = call <vscale x 2 x i32> @llvm.riscv.vtdot.vv.nxv2i32.nxv8i8.nxv8i8(<vscale x 8 x i8> %a, <vscale x 8 x i8> %b)
  ret <vscale x 2 x i32> %r
}
declare <vscale x 2 x i32> @llvm.riscv.vdot.vv.nxv2i32.nxv8i8.nxv8i8(<vscale x 8 x i8>, <vscale x 8 x i8>)
declare <vscale x 2 x i32> @llvm.riscv.vdot4x2.vv.nxv2i32.nxv8i8.nxv8i8(<vscale x 8 x i8>, <vscale x 8 x i8>)
declare <vscale x 2 x i32> @llvm.riscv.vtdot.vv.nxv2i32.nxv8i8.nxv8i8(<vscale x 8 x i8>, <vscale x 8 x i8>)
EOF

out=$($LLC -mtriple=riscv64 -mattr=+v,+xcievdot -o - "$TMP/vdot.ll" 2>&1)
echo "$out" | grep -q 'vdot\.vv'     || { echo 'vdot.vv FAIL'; fails=$((fails+1)); }
echo "$out" | grep -q 'vdot4x2\.vv'  || { echo 'vdot4x2.vv FAIL'; fails=$((fails+1)); }
echo "$out" | grep -q 'vtdot\.vv'    || { echo 'vtdot.vv FAIL'; fails=$((fails+1)); }
echo "$out" | grep -E '^\s+(vdot|vdot4x2|vtdot)\.vv' 

# 未启用 Xcievdot 时应拒绝
gate=$($LLC -mtriple=riscv64 -mattr=+v -o - "$TMP/vdot.ll" 2>&1 || true)
echo "$gate" | grep -q 'Cannot select' || { echo 'feature gate FAIL'; fails=$((fails+1)); }

rm -rf "$TMP"
[ $fails -eq 0 ] && echo 'LLVM IR->ASM: PASS' || { echo "LLVM IR->ASM: FAIL ($fails)"; exit 1; }
