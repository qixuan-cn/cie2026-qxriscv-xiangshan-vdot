//=============================================================================
// vdot_formal.v —— VDot 形式化验证平台（Yosys sat）
//
// 结构：
//   * 实例化 rtl/verilog/VDot.v
//   * 写一份**组合参考模型**（三条指令的语义，逐位对应 tests/ref_vdot.py）
//   * 把参考结果延迟 3 拍（与 DUT 的 EX1→EX2→WB 流水对齐）
//   * 用 assert 表达性质，交给 yosys sat -seq N -prove-asserts 证明
//
// 性质：
//   P1 写回正确性   : out_valid 时 out_vd == 参考结果（三模式）
//   P2 valid 对齐   : out_valid == 延迟后的「合法且非 vl=0 且 in_valid」
//   P3 非法指令     : out_illegal == 延迟后的「in_valid && !legal」
//   P4 不写回       : out_valid 与 out_illegal 互斥；vl=0 不写回
//   P5 dirty        : out_dirty == out_valid
//   P6 高位清零     : INT8 模式 vd[127:32]=0；双结果模式 vd[127:64]=0
//=============================================================================
`default_nettype none

module vdot_formal (
    input  wire        clk,
    input  wire        reset,
    input  wire        in_valid,
    input  wire [127:0] in_vs1,
    input  wire [127:0] in_vs2,
    input  wire        in_vl_zero,
    input  wire        in_vm,
    input  wire [2:0]  in_sew,
    input  wire [2:0]  in_lmul,
    input  wire [1:0]  in_mode,
    // 性质输出（sat -prove 用；没有输出 yosys 会把逻辑优化掉）
    output wire        p1, p2, p3, p4, p5, p6a, p6b, p7
);

  // ---------------------------------------------------------------- DUT
  wire [127:0] out_vd;
  wire         out_valid, out_illegal, out_dirty;

  VDot dut (
      .clk(clk), .reset(reset),
      .in_valid(in_valid), .in_vs1(in_vs1), .in_vs2(in_vs2),
      .in_vl_zero(in_vl_zero), .in_vm(in_vm), .in_sew(in_sew),
      .in_lmul(in_lmul), .in_mode(in_mode),
      .out_vd(out_vd), .out_valid(out_valid), .out_illegal(out_illegal),
      .out_dirty(out_dirty)
  );

  // ------------------------------------------------------ 组合参考模型
  function automatic signed [31:0] ref_int8(input [127:0] vs1, input [127:0] vs2);
    integer i;
    reg signed [31:0] acc;
    reg signed [7:0] a, b;
    reg signed [15:0] p;                 // 8x8 -> 16，避免 32 位乘法
    begin
      acc = 32'sd0;
      for (i = 0; i < 8; i = i + 1) begin
        a = vs1[8*i +: 8];
        b = vs2[8*i +: 8];
        p = a * b;
        acc = acc + {{16{p[15]}}, p};
      end
      ref_int8 = acc;
    end
  endfunction

  function automatic signed [31:0] ref_int4(input [127:0] vs1, input [127:0] vs2,
                                             input integer hi);
    integer i, n;
    reg signed [31:0] acc;
    reg signed [3:0] a, b;
    reg signed [7:0] p;                  // 4x4 -> 8
    begin
      acc = 32'sd0;
      for (i = 0; i < 8; i = i + 1) begin
        n = hi * 8 + i;
        a = vs1[4*n +: 4];
        b = vs2[4*n +: 4];
        p = a * b;
        acc = acc + {{24{p[7]}}, p};
      end
      ref_int4 = acc;
    end
  endfunction

  function automatic signed [31:0] ref_tern(input [127:0] vs1, input [127:0] vs2,
                                             input integer hi);
    integer i, n;
    reg signed [31:0] acc;
    reg signed [7:0] a;
    reg signed [8:0] v;                  // ±a 需 9 bit（a=-128 取反 = +128）
    reg [1:0] code;
    begin
      acc = 32'sd0;
      for (i = 0; i < 8; i = i + 1) begin
        n = hi * 8 + i;
        a = vs1[8*n +: 8];
        code = vs2[2*n +: 2];
        v = (code == 2'b01) ? {a[7], a} :
            (code == 2'b10) ? -{a[7], a} : 9'sd0;
        acc = acc + {{23{v[8]}}, v};
      end
      ref_tern = acc;
    end
  endfunction

  wire signed [31:0] r8  = ref_int8(in_vs1, in_vs2);
  wire signed [31:0] r40 = ref_int4(in_vs1, in_vs2, 0);
  wire signed [31:0] r41 = ref_int4(in_vs1, in_vs2, 1);
  wire signed [31:0] t0  = ref_tern(in_vs1, in_vs2, 0);
  wire signed [31:0] t1  = ref_tern(in_vs1, in_vs2, 1);

  wire [127:0] ref_vd_c = (in_mode == 2'd0) ? {96'd0, r8[31:0]} :
                          (in_mode == 2'd1) ? {64'd0, r41[31:0], r40[31:0]} :
                          (in_mode == 2'd2) ? {64'd0, t1[31:0], t0[31:0]} :
                                              128'd0;

  wire legal_c  = in_vm && (in_sew == 3'd0) && (in_lmul == 3'd0) && (in_mode != 2'd3);
  wire ref_valid_c   = in_valid && legal_c && !in_vl_zero;
  wire ref_illegal_c = in_valid && !legal_c;

  // ------------------------------------------------- 3 拍延迟（对齐流水）
  reg [127:0] d_vd    [1:3];
  reg         d_valid [1:3];
  reg         d_illegal [1:3];
  reg [1:0]   d_mode  [1:3];

  integer k;
  always @(posedge clk) begin
    if (reset) begin
      for (k = 1; k <= 3; k = k + 1) begin
        d_vd[k]      <= 128'd0;
        d_valid[k]   <= 1'b0;
        d_illegal[k] <= 1'b0;
        d_mode[k]    <= 2'd0;
      end
    end else begin
      d_vd[1]      <= ref_vd_c;
      d_valid[1]   <= ref_valid_c;
      d_illegal[1] <= ref_illegal_c;
      d_mode[1]    <= in_mode;
      for (k = 2; k <= 3; k = k + 1) begin
        d_vd[k]      <= d_vd[k-1];
        d_valid[k]   <= d_valid[k-1];
        d_illegal[k] <= d_illegal[k-1];
        d_mode[k]    <= d_mode[k-1];
      end
    end
  end

  wire [127:0] exp_vd      = d_vd[3];
  wire         exp_valid   = d_valid[3];
  wire         exp_illegal = d_illegal[3];
  wire [1:0]   exp_mode    = d_mode[3];

  // ------------------------------------------------------------- 性质
  // P1 写回正确性
  assign p1 = !out_valid || (out_vd == exp_vd);
  // P2 valid 对齐
  assign p2 = (out_valid == exp_valid);
  // P3 非法指令对齐
  assign p3 = (out_illegal == exp_illegal);
  // P4 互斥
  assign p4 = !(out_valid && out_illegal);
  // P5 dirty
  assign p5 = (out_dirty == out_valid);
  // P6 高位清零
  assign p6a = !(out_valid && exp_mode == 2'd0 && out_vd[127:32] != 96'd0);
  assign p6b = !(out_valid && exp_mode != 2'd0 && out_vd[127:64] != 64'd0);
  // P7 vl=0 不写回（独立于参考模型：看 DUT 自己的输入延迟）
  //   由 P2 + 参考模型覆盖，这里再直接表达一条：vl=0 时下一拍不应产生写回
  //   （用 3 拍延迟的 vl_zero 寄存器）
  reg vlz_d1, vlz_d2, vlz_d3;
  reg vld_d1, vld_d2, vld_d3;
  always @(posedge clk) begin
    if (reset) begin
      vlz_d1 <= 1'b0; vlz_d2 <= 1'b0; vlz_d3 <= 1'b0;
      vld_d1 <= 1'b0; vld_d2 <= 1'b0; vld_d3 <= 1'b0;
    end else begin
      vlz_d1 <= in_vl_zero; vlz_d2 <= vlz_d1; vlz_d3 <= vlz_d2;
      vld_d1 <= in_valid;   vld_d2 <= vld_d1; vld_d3 <= vld_d2;
    end
  end
  assign p7 = !(out_valid && vlz_d3);

  // 性质以 p1..p7 暴露，由 yosys sat -prove <sig> 1 证明
  // （yices/smtbmc 风格写成 assert 也行，但 yosys sat 的 $check 不支持，故用 -prove）

endmodule
`default_nettype wire
