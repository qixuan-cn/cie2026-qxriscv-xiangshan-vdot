#!/usr/bin/env python3
"""对照：两条背靠背 vfadd.vv（latency=3，与 vdot 同延迟）。

结果无需参考模型：v1=1.0f v2=10.0f -> v12 应为 41300000；
v4=5.0f v5=7.0f -> v13 应为 41400000。
"""
import sys, os, struct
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
    a.set_addr(M.T0, 0x2200)     # VS + FS 都要开，否则浮点/向量指令非法
    a.csrs(M.CSR_MSTATUS, M.T0)
    a.vsetvli(M.T1, M.X0, 0x10)   # e32 m1
    a.addi(12, M.S1, 0)
    a.addi(13, M.S1, 16)
    a.addi(14, M.S1, 32)
    a.addi(15, M.S1, 48)
    a.vle_v(M.V1, 12, 4, 0)
    a.vle_v(M.V2, 13, 4, 0)
    a.vle_v(4, 14, 4, 0)
    a.vle_v(5, 15, 4, 0)
    a.vop_mvv(0x00, 12, M.V1, M.V2, 1)   # vfadd.vv v12,v1,v2
    a.vop_mvv(0x00, 13, 4, 5, 1)         # vfadd.vv v13,v4,v5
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
    f = lambda x: struct.pack('<f', x) * 4
    c0 = (f(1.0), f(10.0))
    c1 = (f(5.0), f(7.0))
    uart = M.UART_MMIO_EMU if '--emu' in sys.argv else M.UART_MMIO
    img, sym, off = M.build_image([c0, c1], program=lambda o, n: build(o, n, uart))
    out = os.path.join(_ROOT, 'build', 'difftest_fu', 'diag_vfadd.bin')
    os.makedirs(os.path.dirname(out), exist_ok=True)
    open(out, 'wb').write(img)
    print(f'image={out} len={len(img)} data_off={off}  expect: 41300000 41400000')
