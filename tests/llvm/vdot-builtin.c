// RUN: %clang --target=riscv64 -march=rv64gcv_xcievdot -O2 -S %s -o - | FileCheck %s
// RUN: not %clang --target=riscv64 -march=rv64gcv -O2 -S %s -o /dev/null 2>&1 \
// RUN:   | FileCheck %s --check-prefix=CHECK-NOEXT
//
// CIE2026 Xcievdot Clang builtin tests.
// No mask / no vl operand: SEW=8 and LMUL=1 are fixed by the instruction.

#include <riscv_vector.h>

// CHECK-LABEL: vdot_vv:
// CHECK:       vdot.vv v8, v8, v9
vint32m1_t vdot_vv(vint8m1_t a, vint8m1_t b) {
  return __riscv_vdot_vv_i8m1(a, b);
}

// CHECK-LABEL: vdot4x2_vv:
// CHECK:       vdot4x2.vv v8, v8, v9
vint32m1_t vdot4x2_vv(vint8m1_t a, vint8m1_t b) {
  return __riscv_vdot4x2_vv_i8m1(a, b);
}

// CHECK-LABEL: vtdot_vv:
// CHECK:       vtdot.vv v8, v8, v9
vint32m1_t vtdot_vv(vint8m1_t a, vint8m1_t b) {
  return __riscv_vtdot_vv_i8m1(a, b);
}

// CHECK-NOEXT: error: builtin requires at least one of the following extensions: xcievdot
