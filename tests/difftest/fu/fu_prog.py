#!/usr/bin/env python3
"""程序级 FU difftest 的测试程序生成器（连续 vdot 指令流）

与 tests/as/mini_asm.py 的单条用例打印程序不同，这里的程序把 N 条用例串成
一个**连续指令流**：循环体内背靠背发射 chain 条 vdot（chain=1/2/4），只把结果
异或进标量累加器，循环结束后一次性打印累加器的十六进制值。

两个目的：
  1. 指令流连续 —— 静态指令约 30 条，循环执行 N/chain 次。FU 的握手、重放、
     写回顺序、多请求在飞（chain>1 时目标寄存器互不相同）被反复打到，
     而不是每条用例之间夹着几十条打印指令把流水线冲干净；
  2. 结果可判 —— 累加器是确定性压缩值，NEMU 与 emu 各跑一遍比对即可；
     同时 emu 内部 --diff 会逐条比对 vd，两重校验互相独立。

镜像布局与 mini_asm 保持一致（BASE = 0x80000000）：
    [0, DATA_OFF)        程序代码
    [DATA_OFF, +16)      十六进制字符表 "0123456789abcdef"
    [DATA_OFF+16, ...)   用例数组，每条 16B vs1 + 16B vs2

寄存器约定：
    s0 = &hextab, s1 = &cases, s2 = 高 32 位累加器, s3 = &hextab(给 hex_print),
    s4 = 低 32 位累加器, t2 = UART, t5 = 剩余用例数
    chain 组源/目的寄存器两两不重叠，保证是真正独立的在飞请求：
        src1 = V1,  V4,  V7,  V10
        src2 = V2,  V5,  V8,  V11
        dst  = V12, V13, V14, V15
"""
import os
import sys

_HERE = os.path.dirname(os.path.abspath(__file__))
_AS_DIR = os.path.abspath(os.path.join(_HERE, "..", "..", "as"))
if _AS_DIR not in sys.path:
    sys.path.insert(0, _AS_DIR)

import mini_asm as M  # noqa: E402

SRC1 = [M.V1, 4, 7, M.V10]
SRC2 = [M.V2, 5, 8, 11]
DST = [12, 13, 14, 15]
MAX_CHAIN = 4

ACC_LO = M.S4          # 20
ACC_HI = M.S2          # 18
TMP = M.T0
# 每个加载用独立地址寄存器（a2-a7, t3, t4），避免复用同一寄存器造成 WAR 冒险
ADDR = [12, 13, 14, 15, 16, 17, 28, 29]


class FuAsm(M.Asm):
    """在 mini_asm.Asm 之上补两条本程序需要的整数指令（不改动 mini_asm 本体）。"""

    def xor(self, rd, rs1, rs2):
        self._insn(lambda sym, pc, rd=rd, rs1=rs1, rs2=rs2:
                   M.r_type(0x33, rd, 4, rs1, rs2, 0))      # funct3=100, funct7=0000000


def build_fu_program(data_off, ncases, mode=0, chain=1, verdict_reg=M.A0,
                     uart_mmio=M.UART_MMIO, gap=False, pad=0, same_src=False,
                     dup_src=False, inline_acc=False):
    """连续 vdot 指令流。

    mode : 0=vdot.vv(INT8) 1=vdot4x2.vv(INT4) 2=vtdot.vv(三值)
    chain: 循环体内背靠背发射的 vdot 条数（1/2/4）。ncases 必须是 chain 的整数倍。
    """
    assert mode in (0, 1, 2), mode
    assert 1 <= chain <= MAX_CHAIN, chain
    assert ncases % chain == 0, (ncases, chain)

    a = FuAsm()
    banner = {0: "FUVDOT\n", 1: "FUVDOT4X2\n", 2: "FUVTDOT\n"}[mode]

    a.auipc(M.S0, 0)                 # s0 = BASE
    a.addi(M.S0, M.S0, data_off)     # s0 = &hextab
    a.addi(M.S3, M.S0, 0)            # s3 = &hextab（给 hex_print）
    a.addi(M.S1, M.S0, 16)           # s1 = &cases
    a.set_addr(M.T2, uart_mmio)      # t2 = UART 基址（含低 12 位；NEMU/emu 不同）
    a.addi(TMP, M.X0, 0x200)         # mstatus.VS = Initial
    a.csrs(M.CSR_MSTATUS, TMP)
    a.print_str(banner)

    a.addi(ACC_LO, M.X0, 0)
    a.addi(ACC_HI, M.X0, 0)
    a.set_addr(M.T5, ncases)         # t5 = 剩余用例数（大数用 lui+addi）

    a.label("loop")
    a.vsetvli(M.T1, M.X0, 0x00)      # e8, m1, tu, mu（见 mini_asm 中 AGNOSTIC 说明）
    # 注意：vle8.v 的立即数字段是 nf/mew/mop/vm/lumop，不是地址偏移；
    # 地址必须事先算进寄存器。这里为每个加载分配**独立地址寄存器**，
    # 避免复用同一寄存器造成的 WAR 冒险把测试程序缺陷误判成 vdot 问题。
    for i in range(chain):
        if same_src and i > 0:
            continue                 # 复用第一对源寄存器，不重复加载
        idx = 0 if dup_src else i    # dup_src：所有槽位加载同一用例，但用不同寄存器
        a.addi(ADDR[2 * i], M.S1, 32 * idx)
        a.addi(ADDR[2 * i + 1], M.S1, 32 * idx + 16)
    for i in range(chain):
        if same_src and i > 0:
            continue
        a.vle8_v(SRC1[i], ADDR[2 * i], 0)
        a.vle8_v(SRC2[i], ADDR[2 * i + 1], 0)

    for i in range(chain):           # 背靠背发射，目的寄存器互不相同
        s1 = SRC1[0] if same_src else SRC1[i]
        s2 = SRC2[0] if same_src else SRC2[i]
        if mode == 1:
            a.vdot4x2_vv(DST[i], s1, s2)
        elif mode == 2:
            a.vtdot_vv(DST[i], s1, s2)
        else:
            a.vdot_vv(DST[i], s1, s2)
        if gap and i != chain - 1:
            a.vsetvli(M.T1, M.X0, 0x00)   # 打断背靠背：插一条 vsetvli
        if inline_acc:
            # 立即读回并累加：强制本条第 vdot 完成后再发下一条，
            # 保证任意时刻只有 1 条 vdot 在飞
            if mode == 0:
                a.vsetvli(M.T1, M.X0, 0x10)
            else:
                a.vsetvli(M.T1, M.X0, 0x18)
            a.vmv_x_s(TMP, DST[i])
            a.xor(ACC_LO, ACC_LO, TMP)
            if mode != 0:
                a.srli(TMP, TMP, 32)
                a.xor(ACC_HI, ACC_HI, TMP)
            if i != chain - 1:
                a.vsetvli(M.T1, M.X0, 0x00)   # 恢复 e8 供后续 vdot

    if not inline_acc:
        if mode == 0:
            a.vsetvli(M.T1, M.X0, 0x10)  # e32, m1 -> 元素 0 = vd[31:0]
        else:
            a.vsetvli(M.T1, M.X0, 0x18)  # e64, m1 -> 元素 0 = {r1, r0}
        for _ in range(pad):             # 在读回前插入空操作，拉长 RAW 距离
            a.addi(M.X0, M.X0, 0)
        for i in range(chain):
            a.vmv_x_s(TMP, DST[i])
            a.xor(ACC_LO, ACC_LO, TMP)
            if mode != 0:
                a.srli(TMP, TMP, 32)
                a.xor(ACC_HI, ACC_HI, TMP)

    a.addi(M.S1, M.S1, 32 * chain)
    a.addi(M.T5, M.T5, -chain)
    a.bne(M.T5, M.X0, "loop")

    a.hex_print(ACC_LO)
    a.print_str("\n")
    if mode != 0:
        a.hex_print(ACC_HI)
        a.print_str("\n")
    a.addi(verdict_reg, M.X0, 0)     # a0 = 0 -> nemu_trap 正常退出
    a.nemu_trap()
    return a


def build_fu_image(cases, mode=0, chain=1, uart_mmio=M.UART_MMIO, gap=False, pad=0,
                   same_src=False, dup_src=False, inline_acc=False):
    """cases: [(vs1_bytes16, vs2_bytes16)] -> (image, sym, code_bytes)

    uart_mmio 按目标平台选择：NEMU 用 M.UART_MMIO，香山 emu 用 M.UART_MMIO_EMU。
    """
    return M.build_image(cases, program=lambda off, n:
                         build_fu_program(off, n, mode, chain, uart_mmio=uart_mmio,
                                          gap=gap, pad=pad, same_src=same_src,
                                          dup_src=dup_src, inline_acc=inline_acc))


def _demo():
    img, sym, off = build_fu_image([(bytes(range(16)), bytes(range(16, 32)))] * 4, mode=1, chain=4)
    print(f"image={len(img)} bytes, data_off={off}, loop_pc=0x{sym['loop']:08x}")


if __name__ == "__main__":
    _demo()
