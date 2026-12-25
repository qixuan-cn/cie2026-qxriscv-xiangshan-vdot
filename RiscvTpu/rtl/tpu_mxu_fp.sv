//=============================================================================
// tpu_mxu_fp.sv -- fp8 / bf16 顺序累加子模块（组合，Yosys 友好）
//
// 块内按元素升序做 fp32 顺序累加：acc = f_add(acc, f_mul(a, w))。
// 从 tpu_mxu.sv 的 fp8_dot / bf16_dot 函数抽出。
//=============================================================================
module tpu_mxu_fp
  import tpu_pkg::*;
(
  input  logic [31:0]  init,    // 初始累加值
  input  logic [511:0] ab,
  input  logic [511:0] wb,
  input  logic [1:0]   fmt,     // 00=E4M3 01=E5M2 10=bf16
  input  logic [6:0]   cnt,     // 有效元素数
  output logic [31:0]  res
);
  always_comb begin
    logic [31:0] s;
    s = init;
    if (fmt == 2'd2) begin
      for (int e = 0; e < D/2; e++) begin
        if (e < int'(cnt))
          s = f_add(s, f_mul(f_bf16tof32(ab[e*16 +: 16]),
                             f_bf16tof32(wb[e*16 +: 16])));
      end
    end else begin
      for (int e = 0; e < D; e++) begin
        if (e < int'(cnt))
          s = f_add(s, f_mul(f_p8tof32(ab[e*8 +: 8], (fmt == 2'd1)),
                             f_p8tof32(wb[e*8 +: 8], (fmt == 2'd1))));
      end
    end
    res = s;
  end
endmodule
