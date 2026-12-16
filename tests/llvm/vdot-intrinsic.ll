; RUN: llc -mtriple=riscv64 -mattr=+v,+xcievdot < %s | FileCheck %s
; RUN: not llc -mtriple=riscv64 -mattr=+v < %s 2>&1 | FileCheck %s --check-prefix=CHECK-NOEXT
;
; CIE2026 Xcievdot LLVM IR intrinsics -> vdot instructions
; NOTE: vint8m1_t = nxv8i8 in LLVM (vscale = VLEN/64).

define <vscale x 8 x i8> @vdot(<vscale x 8 x i8> %a, <vscale x 8 x i8> %b) {
; CHECK-LABEL: vdot:
; CHECK:       vdot.vv v8, v8, v9
  %r = call <vscale x 8 x i8> @llvm.riscv.vdot.vv.nxv8i8(<vscale x 8 x i8> %a, <vscale x 8 x i8> %b)
  ret <vscale x 8 x i8> %r
}

define <vscale x 8 x i8> @vdot4x2(<vscale x 8 x i8> %a, <vscale x 8 x i8> %b) {
; CHECK-LABEL: vdot4x2:
; CHECK:       vdot4x2.vv v8, v8, v9
  %r = call <vscale x 8 x i8> @llvm.riscv.vdot4x2.vv.nxv8i8(<vscale x 8 x i8> %a, <vscale x 8 x i8> %b)
  ret <vscale x 8 x i8> %r
}

define <vscale x 8 x i8> @vtdot(<vscale x 8 x i8> %a, <vscale x 8 x i8> %b) {
; CHECK-LABEL: vtdot:
; CHECK:       vtdot.vv v8, v8, v9
  %r = call <vscale x 8 x i8> @llvm.riscv.vtdot.vv.nxv8i8(<vscale x 8 x i8> %a, <vscale x 8 x i8> %b)
  ret <vscale x 8 x i8> %r
}

; CHECK-NOEXT: Cannot select: intrinsic %llvm.riscv.vdot.vv

declare <vscale x 8 x i8> @llvm.riscv.vdot.vv.nxv8i8(<vscale x 8 x i8>, <vscale x 8 x i8>)
declare <vscale x 8 x i8> @llvm.riscv.vdot4x2.vv.nxv8i8(<vscale x 8 x i8>, <vscale x 8 x i8>)
declare <vscale x 8 x i8> @llvm.riscv.vtdot.vv.nxv8i8(<vscale x 8 x i8>, <vscale x 8 x i8>)
