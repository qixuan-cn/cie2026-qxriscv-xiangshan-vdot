#!/usr/bin/env python3
"""诊断：两条背靠背 vdot，分别打印各自结果（不做异或）。

数据已确认 4 条 vle8.v 正确装入 v1/v2/v4/v5。
期望：v12 = dot(c0a,c0b) = 00000078，v13 = dot(c1a,c1b) = 00000010。
若两者相等，说明第二条 vdot 读到了第一条的源寄存器。
"""
import sys, os
_HERE = os.path.dirname(os.path.abspath(__file__))
_ROOT = os.path.abspath(os.path.join(_HERE, '..', '..', '..'))
sys.path.insert(0, os.path.join(_ROOT, 'tests', 'as'))
import mini_asm as M

def build(data_off, ncases, uart_mmio=M.UART_MMIO):
    a = M.Asm()
    a.auipc(M.S0, 0)
    a.addi(M.S0, M.S0, data_off)
    a.addi(M.S3, M.S0, 0)
    a.addi(M.S1, M.S0, 16)
    a.set_addr(M.T2, uart_mmio)
    a.addi(M.T0, M.X0, 0x200)
    a.csrs(M.CSR_MSTATUS, M.T0)
    a.vsetvli(M.T1, M.X0, 0x00)
    a.addi(12, M.S1, 0)
    a.addi(13, M.S1, 16)
    a.addi(14, M.S1, 32)
    a.addi(15, M.S1, 48)
    a.vle8_v(M.V1, 12, 0)
    a.vle8_v(M.V2, 13, 0)
    a.vle8_v(4, 14, 0)
    a.vle8_v(5, 15, 0)
    a.vdot_vv(12, M.V1, M.V2)      # 期望 0x78
    a.vdot_vv(13, 4, 5)            # 期望 0x10
    a.vsetvli(M.T1, M.X0, 0x10)
    a.vmv_x_s(M.T0, 12)
    a.hex_print(M.T0)
    a.print_str(' ')
    a.vmv_x_s(M.T0, 13)
    a.hex_print(M.T0)
    a.print_str('\n')
    a.addi(M.A0, M.X0, 0)
    a.nemu_trap()
    return a

if __name__ == '__main__':
    c0 = (bytes(range(1, 17)), bytes(range(8, 0, -1)) + bytes(8))
    c1 = (bytes([1]*8 + [0]*8), bytes([2]*8 + [0]*8))
    uart = M.UART_MMIO_EMU if '--emu' in sys.argv else M.UART_MMIO
    img, sym, off = M.build_image([c0, c1], program=lambda o, n: build(o, n, uart))
    out = os.path.join(_ROOT, 'build', 'difftest_fu', 'diag_vdot2.bin')
    os.makedirs(os.path.dirname(out), exist_ok=True)
    open(out, 'wb').write(img)
    print(f'image={out} len={len(img)} data_off={off}  expect: 00000078 00000010')
