"""vdotlang.kernels.mlp —— 仿 openTPU 风格的 MLP kernel（向量级）。

openTPU 的 kernel 长这样（tile 级、S 个 slice 的 SPMD）：

    @ol.jit
    def mlp(h, gamma, w_gate, w_up, w_down, out, eps):
        x = ol.load(h)
        xs = ol.quantize(rmsnorm(x, ol.load(gamma), eps))
        g = ol.dot(xs, w_gate)
        u = ol.dot(xs, w_up)
        a = ol.all_gather(silu(g) * u)
        y = ol.all_gather(ol.dot(a, w_down))
        if ol.program_id() == 0:
            ol.store(out, x + y)

本项目的对应写法（向量级、8-lane、纯整数）：

    @ol.jit
    def mlp(x, gamma, w_gate, w_up, w_down, out):
        xs = ol.load(x)                     # Vec：8 个 int8
        g  = ol.vdot(xs, ol.load(w_gate))   # vdot.vv -> 标量
        u  = ol.vdot(xs, ol.load(w_up))
        a  = ol.relu(g) * u                 # gated linear unit（标量）
        y  = ol.load(w_down) * a            # 标量广播乘向量（vmul.vv）
        if ol.program_id() == 0:            # 单 program，恒为真
            ol.store(out, xs + y)           # 残差（vadd.vv + vse8.v）

浮点的 RMSNorm / 量化在 host 侧做（见 vdotlang.kernels.lib），
因为 vdot 指令只做整数 MAC。
"""
from .. import language as ol


@ol.jit
def mlp(x, gamma, w_gate, w_up, w_down, out):
    """out = x + (relu(x·w_gate) * (x·w_up)) * w_down （8-lane int8，向量级）。"""
    xs = ol.load(x)
    g = ol.vdot(xs, ol.load(w_gate))
    u = ol.vdot(xs, ol.load(w_up))
    a = ol.relu(g) * u
    y = ol.load(w_down) * a
    if ol.program_id() == 0:
        ol.store(out, xs + y)


@ol.jit
def mlp_gamma(x, gamma, w_gate, w_up, w_down, out):
    """带 gamma 缩放的变体：xs = x * gamma（vmax/vmul 逐 lane）。"""
    xs = ol.load(x) * ol.load(gamma)
    g = ol.vdot(xs, ol.load(w_gate))
    u = ol.vdot(xs, ol.load(w_up))
    a = ol.relu(g) * u
    y = ol.load(w_down) * a
    ol.store(out, xs + y)
