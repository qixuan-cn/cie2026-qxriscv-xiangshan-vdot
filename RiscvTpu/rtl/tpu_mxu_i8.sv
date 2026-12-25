//=============================================================================
// tpu_mxu_i8.sv -- int8 单个权重块的精确贡献（组合，Yosys 友好）
//
// 4 个 group 的精确整数和按组移位后相加（mul=1，块内与块间均精确）。
// 从 tpu_mxu.sv 的 i8_block 函数抽出，内部实例化 tpu_mxu_gs。
//=============================================================================
module tpu_mxu_i8
  import tpu_pkg::*;
(
  input  logic [511:0] ab,     // 激活块
  input  logic [511:0] wb,     // 权重块
  input  logic [63:0]  ascl,   // 激活 scale（每组 1 字节）
  input  logic [7:0]   dw,     // 权重 scale
  input  logic [6:0]   cnt,    // 有效元素数
  output logic signed [63:0] contrib
);
  logic signed [23:0] gs [NGROUP];

  tpu_mxu_gs u_gs (
    .ab   (ab),
    .wb   (wb),
    .prec (2'd0),
    .cnt  (cnt),
    .gs   (gs)
  );

  always_comb begin
    logic signed [63:0] s;
    int                 sh;
    s = 64'sd0;
    for (int g = 0; g < NGROUP; g++) begin
      sh = w_shift(2'd0) - int'(dw) - int'(ascl[(4+g)*8 +: 8]);
      if (sh >= 0) s = s + ({{40{gs[g][23]}}, gs[g]} <<< sh);
    end
    contrib = s;
  end
endmodule
