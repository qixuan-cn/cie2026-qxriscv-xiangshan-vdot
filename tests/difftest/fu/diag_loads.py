#!/usr/bin/env python3
"""诊断：只做 4 条 vle8.v（不同向量寄存器、不同地址），打印 v1/v2/v4/v5 的内容。

若 v4/v5 的内容等于 v1/v2，说明 4 条背靠背向量加载在 emu 上落错了寄存器，
与 vdot 无关。期望（小端 32 位）：v1=04030201 v2=05060708 v4=01010101 v5=02020202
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
    # 4 个独立地址寄存器
    a.addi(12, M.S1, 0)
    a.addi(13, M.S1, 16)
    a.addi(14, M.S1, 32)
    a.addi(15, M.S1, 48)
    a.vle8_v(M.V1, 12, 0)
    a.vle8_v(M.V2, 13, 0)
    a.vle8_v(4, 14, 0)
    a.vle8_v(5, 15, 0)
    a.vsetvli(M.T1, M.X0, 0x10)   # e32
    for v in (M.V1, M.V2, 4, 5):
        a.vmv_x_s(M.T0, v)
        a.hex_print(M.T0)
        a.print_str(' ')
    a.print_str('\n')
    a.addi(M.A0, M.X0, 0)
    a.nemu_trap()
    return a

if __name__ == '__main__':
    c0 = (bytes(range(1, 17)), bytes(range(8, 0, -1)) + bytes(8))
    c1 = (bytes([1]*8 + [0]*8), bytes([2]*8 + [0]*8))
    uart = M.UART_MMIO_EMU if '--emu' in sys.argv else M.UART_MMIO
    img, sym, off = M.build_image([c0, c1], program=lambda o, n: build(o, n, uart))
    out = os.path.join(_ROOT, 'build', 'difftest_fu', 'diag_loads.bin')
    os.makedirs(os.path.dirname(out), exist_ok=True)
    open(out, 'wb').write(img)
    print(f'image={out} len={len(img)} data_off={off}')
    print('expect: v1=04030201 v2=05060708 v4=01010101 v5=02020202')
