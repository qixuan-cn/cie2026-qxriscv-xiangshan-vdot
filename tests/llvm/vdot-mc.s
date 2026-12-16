# RUN: llvm-mc -triple=riscv64 -mattr=+v,+xcievdot -show-encoding %s | FileCheck %s
# RUN: not llvm-mc -triple=riscv64 -mattr=+v -show-encoding %s 2>&1 | FileCheck %s --check-prefix=CHECK-NOEXT
#
# CIE2026 custom vector dot product instructions (Xcievdot)
# NOTE: llvm-mc prints the encoding on the same line as the instruction.

# CHECK:      vdot.vv v3, v1, v2
# CHECK-SAME: # encoding: [0xd7,0x81,0x20,0xfe]
vdot.vv v3, v1, v2

# CHECK:      vdot4x2.vv v12, v4, v5
# CHECK-SAME: # encoding: [0x57,0x06,0x52,0xfa]
vdot4x2.vv v12, v4, v5

# CHECK:      vtdot.vv v13, v10, v11
# CHECK-SAME: # encoding: [0xd7,0x06,0xb5,0xf6]
vtdot.vv v13, v10, v11

# CHECK-NOEXT: instruction requires the following: 'Xcievdot'
