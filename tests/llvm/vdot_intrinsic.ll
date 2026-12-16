; CIE2026 vdot intrinsic end-to-end test (llc -> gas -> spike)
target triple = "riscv64-unknown-elf"

@buf_a = global [16 x i8] c"\01\02\03\04\05\06\07\08\08\07\06\05\04\03\02\01", align 16
@buf_b = global [16 x i8] c"\08\07\06\05\04\03\02\01\01\02\03\04\05\06\07\08", align 16
@buf_r = global [16 x i8] zeroinitializer, align 16

define void @run() {
entry:
  %a = load <vscale x 8 x i8>, ptr @buf_a, align 1
  %b = load <vscale x 8 x i8>, ptr @buf_b, align 1
  %r = call <vscale x 2 x i32> @llvm.riscv.vdot.vv.nxv2i32.nxv8i8.nxv8i8(<vscale x 8 x i8> %a, <vscale x 8 x i8> %b)
  store <vscale x 2 x i32> %r, ptr @buf_r, align 1
  ret void
}

declare <vscale x 2 x i32> @llvm.riscv.vdot.vv.nxv2i32.nxv8i8.nxv8i8(<vscale x 8 x i8>, <vscale x 8 x i8>)
