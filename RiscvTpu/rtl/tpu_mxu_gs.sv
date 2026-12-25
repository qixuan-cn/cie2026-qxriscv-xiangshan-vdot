//=============================================================================
// tpu_mxu_gs.sv -- MXU 组求和子模块（纯组合，Yosys 友好）
//
// 把一个 512-bit 权重块按 GROUP 分成 NGROUP 组，每组做 GROUP 个元素的
// 精确整数点积（int8 / int4 / tern 三种精度）。
// 从 tpu_mxu.sv 的 grp_sum 函数抽出：模块级 always_comb + generate，
// 每列每组只实例化一次（原先是函数，按调用点重复内联导致 Yosys proc_mux 爆炸）。
//=============================================================================
module tpu_mxu_gs
  import tpu_pkg::*;
(
  input  logic [511:0] ab,     // 激活块（int8）
  input  logic [511:0] wb,     // 权重块（int8 / int4 / tern 打包）
  input  logic [1:0]   prec,   // 0=int8 1=int4 2=tern
  input  logic [6:0]   cnt,    // 有效元素数
  output logic signed [23:0] gs [NGROUP]
);

  for (genvar g = 0; g < NGROUP; g++) begin : g_grp
    logic signed [23:0] s;
    always_comb begin
      logic signed [15:0] a, w;
      logic [7:0]         byt;
      logic [3:0]         nib;
      logic [1:0]         code;
      logic               en;
      int                 e;
      s = 24'sd0;
      for (int i = 0; i < GROUP; i++) begin
        e = g * GROUP + i;
        en = (e < int'(cnt));
        a = $signed({{8{ab[e*8 + 7]}}, ab[e*8 +: 8]});
        byt = wb[(e/2)*8 +: 8];
        nib = 4'((byt >> (4 * (e % 2))) & 8'h0F);
        byt = wb[(e/4)*8 +: 8];
        code = 2'(byt >> (2 * (e % 4)));
        w = (prec == 2'd0) ? $signed({{8{wb[e*8 + 7]}}, wb[e*8 +: 8]}) :
            (prec == 2'd1) ? $signed({{12{nib[3]}}, nib}) :
            (code == 2'd1) ? 16'sd1 : (code == 2'd2) ? -16'sd1 : 16'sd0;
        s = s + (en ? 24'(a * w) : 24'sd0);
      end
    end
    assign gs[g] = s;
  end
endmodule
