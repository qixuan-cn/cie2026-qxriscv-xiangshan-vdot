// CIE2026 Xcievdot Clang builtin end-to-end test.
// Linked with tests/llvm/harness.S: harness calls run(), then checks buf_r.
#include <riscv_vector.h>

static const signed char A[16] __attribute__((aligned(16))) =
    {1, 2, 3, 4, 5, 6, 7, 8, 8, 7, 6, 5, 4, 3, 2, 1};
static const signed char B[16] __attribute__((aligned(16))) =
    {8, 7, 6, 5, 4, 3, 2, 1, 1, 2, 3, 4, 5, 6, 7, 8};

// Written by run(), checked by harness.S (0x78 = sum of 8 int8 MACs).
int32_t buf_r[4];

void run(void) {
  size_t vl = __riscv_vsetvl_e8m1(16);
  vint8m1_t a = __riscv_vle8_v_i8m1(A, vl);
  vint8m1_t b = __riscv_vle8_v_i8m1(B, vl);
  vint32m1_t r = __riscv_vdot_vv_i8m1(a, b);
  buf_r[0] = __riscv_vmv_x_s_i32m1_i32(r);
  buf_r[1] = 0;
  buf_r[2] = 0;
  buf_r[3] = 0;
}
