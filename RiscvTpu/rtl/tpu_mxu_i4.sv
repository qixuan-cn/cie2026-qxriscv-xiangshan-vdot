//=============================================================================
// tpu_mxu_i4.sv -- int4 / tern / 稀疏 单块路径的组贡献（组合，Yosys 友好）
//
// 每个 group 的 24-bit 精确和 × mul_g 后按 sh_g 移位相加。
// 从 tpu_mxu.sv 主 always_ff 的 for(g) 循环抽出。
//=============================================================================
module tpu_mxu_i4
  import tpu_pkg::*;
(
  input  logic signed [23:0] gs [NGROUP],
  input  logic [1:0]   prec,
  input  logic [31:0]  sc_word,   // scale 字（int4：含 mul 字段）
  input  logic [63:0]  ascl,      // 激活 scale（每组 1 字节）
  input  logic [7:0]   dw,        // 权重 scale
  output logic signed [63:0] contrib
);
  always_comb begin
    logic signed [63:0] s;
    logic signed [35:0] mg_prod;
    logic signed [23:0] g;
    logic [5:0]         mul_g;
    int                 sh_g;
    s = 64'sd0;
    for (int i = 0; i < NGROUP; i++) begin
      sh_g  = w_shift(prec) - int'(dw) - int'(ascl[(4+i)*8 +: 8]);
      mul_g = (prec == 2'd0) ? 6'd1 : 6'(sc_word[8 + 6*i +: 6]);
      g     = gs[i];
      mg_prod = $signed({{6{g[23]}}, g}) * $signed({2'b00, mul_g});
      if (sh_g >= 0) s = s + ({{28{mg_prod[35]}}, mg_prod} <<< sh_g);
    end
    contrib = s;
  end
endmodule
