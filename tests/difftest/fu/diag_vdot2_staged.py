#!/usr/bin/env python3
"""决定性诊断：分阶段打印 v12/v13，定位 v12 变成 v13 的值发生在哪一步。"""
import sys, os
_HERE = os.path.dirname(os.path.abspath(__file__))
_ROOT = os.path.abspath(os.path.join(_HERE, '..', '..', '..'))
sys.path.insert(0, os.path.join(_ROOT, 'tests', 'as'))
import mini_asm as M

def enc(f6, vd, vs1, vs2):
    return ((f6 << 26) | (1 << 25) | ((vs2 & 0x1F) << 20) |
            ((vs1 & 0x1F) << 15) | ((vd & 0x1F) << 7) | 0x57)

def show(a, reg):
    a.vmv_x_s(M.T0, reg)
    a.hex_print(M.T0)
    a.print_str(' ')

def build(data_off, ncases, uart_mmio=M.UART_MMIO):
    a = M.Asm()
    a.auipc(M.S0, 0)
    a.addi(M.S0, M.S0, data_off)
    a.addi(M.S3, M.S0, 0)
    a.addi(M.S1, M.S0, 16)
    a.set_addr(M.T2, uart_mmio)
    a.set_addr(M.T0, 0x2200)
    a.csrs(M.CSR_MSTATUS, M.T0)
    a.vsetvli(M.T1, M.X0, 0x00)
    for r, off in ((12, 0), (13, 16), (14, 32), (15, 48)):
        a.addi(r, M.S1, off)
    a.vle8_v(M.V1, 12, 0)
    a.vle8_v(M.V2, 13, 0)
    a.vle8_v(4, 14, 0)
    a.vle8_v(5, 15, 0)
    # stage1: only first vdot, read back v12
    a._insn(lambda sym, pc: enc(0x3F, 12, 1, 2))
    a.vsetvli(M.T1, M.X0, 0x10)
    show(a, 12)
    a.print_str('|')
    # stage2: second vdot, read back v12 and v13
    a.vsetvli(M.T1, M.X0, 0x00)
    a._insn(lambda sym, pc: enc(0x3F, 13, 4, 5))
    a.vsetvli(M.T1, M.X0, 0x10)
    show(a, 12)
    show(a, 13)
    a.print_str('\n')
    a.addi(M.A0, M.X0, 0)
    a.nemu_trap()
    return a

if __name__ == '__main__':
    c0 = (bytes(range(1, 17)), bytes(range(8, 0, -1)) + bytes(8))
    c1 = (bytes([1]*8 + [0]*8), bytes([2]*8 + [0]*8))
    uart = M.UART_MMIO_EMU if '--emu' in sys.argv else M.UART_MMIO
    img, sym, off = M.build_image([c0, c1], program=lambda o, n: build(o, n, uart))
    out = os.path.join(_ROOT, 'build', 'difftest_fu', 'diag_staged.bin')
    os.makedirs(os.path.dirname(out), exist_ok=True)
    open(out, 'wb').write(img)
    print(f'image={out} len={len(img)} data_off={off}')
    print('format: v12_after_1st | v12_after_2nd v13_after_2nd')
    print('expect: 00000078 | 00000078 00000010')
