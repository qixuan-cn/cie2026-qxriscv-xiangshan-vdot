; RUN: llc -mtriple=riscv64 -mattr=+v,+xcievdot < %s | FileCheck %s
; RUN: not llc -mtriple=riscv64 -mattr=+v < %s 2>&1 | FileCheck %s --check-prefix=CHECK-NOEXT
;
; CIE2026 Xcievdot LLVM IR intrinsics -> vdot instructions
; NOTE: vint8m1_t = nxv8i8, vint32m1_t = nxv2i32 in LLVM (vscale = VLEN/64).
;       Result type is vint32m1 (32-bit results in vd[31:0] / [63:32]).

define <vscale x 2 x i32> @vdot(<vscale x 8 x i8> %a, <vscale x 8 x i8> %b) {
; CHECK-LABEL: vdot:
; CHECK:       vdot.vv v8, v8, v9
  %r = call <vscale x 2 x i32> @llvm.riscv.vdot.vv.nxv2i32.nxv8i8.nxv8i8(<vscale x 8 x i8> %a, <vscale x 8 x i8> %b)
  ret <vscale x 2 x i32> %r
}

define <vscale x 2 x i32> @vdot4x2(<vscale x 8 x i8> %a, <vscale x 8 x i8> %b) {
; CHECK-LABEL: vdot4x2:
; CHECK:       vdot4x2.vv v8, v8, v9
  %r = call <vscale x 2 x i32> @llvm.riscv.vdot4x2.vv.nxv2i32.nxv8i8.nxv8i8(<vscale x 8 x i8> %a, <vscale x 8 x i8> %b)
  ret <vscale x 2 x i32> %r
}

define <vscale x 2 x i32> @vtdot(<vscale x 8 x i8> %a, <vscale x 8 x i8> %b) {
; CHECK-LABEL: vtdot:
; CHECK:       vtdot.vv v8, v8, v9
  %r = call <vscale x 2 x i32> @llvm.riscv.vtdot.vv.nxv2i32.nxv8i8.nxv8i8(<vscale x 8 x i8> %a, <vscale x 8 x i8> %b)
  ret <vscale x 2 x i32> %r
}

; CHECK-NOEXT: Cannot select: intrinsic %llvm.riscv.vdot.vv

declare <vscale x 2 x i32> @llvm.riscv.vdot.vv.nxv2i32.nxv8i8.nxv8i8(<vscale x 8 x i8>, <vscale x 8 x i8>)
declare <vscale x 2 x i32> @llvm.riscv.vdot4x2.vv.nxv2i32.nxv8i8.nxv8i8(<vscale x 8 x i8>, <vscale x 8 x i8>)
declare <vscale x 2 x i32> @llvm.riscv.vtdot.vv.nxv2i32.nxv8i8.nxv8i8(<vscale x 8 x i8>, <vscale x 8 x i8>)
