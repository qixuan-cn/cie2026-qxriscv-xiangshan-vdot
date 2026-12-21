"""vdotlang.kernels.gemv —— 三模式 GEMV（INT8 / INT4 / 三值）。

这三个 kernel 直接对应三条 vdot 指令：

    gemv_i8       -> vdot.vv       （8 个 int8 MAC，单结果）
    gemv_i4       -> vdot4x2.vv    （16 个 int4 MAC，双结果 r0/r1）
    gemv_ternary  -> vtdot.vv      （16 个三值 MAC，双结果 r0/r1）

约定：
* x / w 都是 int8 buffer（打包格式由 host 侧准备，见 vdotlang.kernels.pack）。
* out 是 int32 buffer。
"""
from .. import language as ol


@ol.jit
def gemv_i8(x, w, out):
    """out[j] = sum_k x[k] * w[j*K + k]，K 为 8 的倍数。"""
    K = int(x.shape[0])
    N = int(out.shape[0])
    for j in ol.static_range(N):
        acc = 0
        for k in ol.static_range(K // 8):
            a = ol.load(x, k * 8)
            b = ol.load(w, j * K + k * 8)
            acc = acc + ol.vdot(a, b)
        ol.store(out, acc, j)


@ol.jit
def gemv_i4(xp, wp, out):
    """INT4 打包 GEMV：xp/wp 每个字节 2 个 nibble，out 长度 2*N（r0/r1 交替）。

    一条 vdot4x2.vv 处理 16 个 nibble（8 字节），产出两个 32-bit 部分和。
    """
    nb = int(xp.shape[0])          # x 打包后的字节数（K/2）
    n = int(out.shape[0]) // 2
    for j in ol.static_range(n):
        r0 = 0
        r1 = 0
        for k in ol.static_range(nb // 8):
            a = ol.load(xp, k * 8)
            b = ol.load(wp, j * nb + k * 8)
            lo, hi = ol.vdot4x2(a, b)
            r0 = r0 + lo
            r1 = r1 + hi
        ol.store(out, r0, 2 * j)
        ol.store(out, r1, 2 * j + 1)


@ol.jit
def gemv_ternary(x, wp, out):
    """三值（BitNet 1.58）GEMV：x 是 16 个 int8 激活，wp 是每 4 字节 16 个 2-bit 码。

    out 长度 2*N（r0/r1 交替）。一条 vtdot.vv 处理 16 个三值 MAC。
    """
    K = int(x.shape[0])            # 激活个数（16 的倍数）
    n = int(out.shape[0]) // 2
    wstride = K // 4               # 每行打包字节数（K 个 2-bit 码）
    for j in ol.static_range(n):
        r0 = 0
        r1 = 0
        for k in ol.static_range(K // 16):
            a = ol.load(x, k * 16)
            b = ol.load(wp, j * wstride + k * 4)
            lo, hi = ol.vtdot(a, b)
            r0 = r0 + lo
            r1 = r1 + hi
        ol.store(out, r0, 2 * j)
        ol.store(out, r1, 2 * j + 1)
