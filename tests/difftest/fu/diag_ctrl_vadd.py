#!/usr/bin/env python3
"""对照实验：用原生 vadd.vv 复现「两条背靠背向量指令 + 分别读回」的模式。

v1=1..16, v2=10,20,...  -> v12 = v1+v2, 元素0 = 11
v4=5.., v5=7..          -> v13 = v4+v5, 元素0 = 12
若 emu 输出 0000000b 0000000c 则通用路径正常，问题在 vdot；
若两个都是 0000000c 则问题与 vdot 无关。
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
    a.vmul_vv(12, M.V1, M.V2)      # 原生 RVV 乘法，元素0 = 1*10 = 10
    a.vmul_vv(13, 4, 5)            # 元素0 = 5*7 = 35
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
    c0 = (bytes(range(1, 17)), bytes(range(10, 170, 10)))
    c1 = (bytes([5]*16), bytes([7]*16))
    uart = M.UART_MMIO_EMU if '--emu' in sys.argv else M.UART_MMIO
    img, sym, off = M.build_image([c0, c1], program=lambda o, n: build(o, n, uart))
    out = os.path.join(_ROOT, 'build', 'difftest_fu', 'diag_ctrl.bin')
    os.makedirs(os.path.dirname(out), exist_ok=True)
    open(out, 'wb').write(img)
    print(f'image={out} len={len(img)} data_off={off}  expect: 0000000a 00000023')
