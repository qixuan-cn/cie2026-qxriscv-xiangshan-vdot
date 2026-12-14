#!/usr/bin/env python3
"""刻画：3 条背靠背 vdot，分别打印，判断错位形态。

期望 v12=78, v13=10, v14=60（三条用例的 dot）。
若输出 10 60 60 -> 整体平移 1 条；若 60 60 60 -> 全部落到首个 pdest。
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
    for k, r in enumerate((12, 13, 14, 15, 16, 17)):
        a.addi(r, M.S1, 32 * (k // 2) + (0 if k % 2 == 0 else 16))
    a.vle8_v(M.V1, 12, 0)
    a.vle8_v(M.V2, 13, 0)
    a.vle8_v(4, 14, 0)
    a.vle8_v(5, 15, 0)
    a.vle8_v(6, 16, 0)
    a.vle8_v(7, 17, 0)
    a.vdot_vv(20, M.V1, M.V2)   # 期望 0x78
    a.vdot_vv(21, 4, 5)         # 期望 0x10
    a.vdot_vv(22, 6, 7)         # 期望 0x60
    a.vsetvli(M.T1, M.X0, 0x10)
    for v in (20, 21, 22):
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
    c2 = (bytes([3]*8 + [0]*8), bytes([4]*8 + [0]*8))
    uart = M.UART_MMIO_EMU if '--emu' in sys.argv else M.UART_MMIO
    img, sym, off = M.build_image([c0, c1, c2], program=lambda o, n: build(o, n, uart))
    out = os.path.join(_ROOT, 'build', 'difftest_fu', 'diag_vdot3.bin')
    os.makedirs(os.path.dirname(out), exist_ok=True)
    open(out, 'wb').write(img)
    print(f'image={out} len={len(img)} data_off={off}  expect: 00000078 00000010 00000060')
