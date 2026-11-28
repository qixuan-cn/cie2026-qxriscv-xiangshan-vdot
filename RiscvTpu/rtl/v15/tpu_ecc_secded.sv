//=============================================================================
// tpu_ecc_secded.sv -- 32-bit 数据 SECDED ECC 编解码
//
// 码字 39 bit：位置 1..38 为 Hamming(38,32)（6 个校验位在 1/2/4/8/16/32），
// 位置 39 为总校验位。可纠正任意单比特错误，检测（不可纠正）任意双比特错误。
//
// 端口：enc_* 为编码，dec_* 为解码；解码输出 corrected/double 标志。
//=============================================================================
module tpu_ecc_secded (
  input  logic [31:0] enc_data,
  output logic [6:0]  enc_code,
  input  logic [31:0] dec_data,
  input  logic [6:0]  dec_code,
  output logic [31:0] dec_data_out,
  output logic        dec_corrected,
  output logic        dec_double
);

  // 第 idx 个数据位所在的码字位置（1..38，跳过 2 的幂）
  function automatic int data_pos(input int idx);
    int c;
    c = 0;
    for (int p = 1; p <= 38; p++) begin
      if ((p & (p - 1)) != 0) begin
        if (c == idx) return p;
        c++;
      end
    end
    return 0;
  endfunction

  // 组装 39-bit 码字向量（bit0 = 位置 1）
  function automatic logic [38:0] encode_vec(input logic [31:0] d);
    logic [38:0] c;
    logic        par;
    c = 39'd0;
    for (int i = 0; i < 32; i++) c[data_pos(i) - 1] = d[i];
    for (int b = 0; b < 6; b++) begin
      par = 1'b0;
      for (int p = 1; p <= 38; p++)
        if (((p >> b) & 1) != 0) par ^= c[p - 1];
      c[(1 << b) - 1] = par;
    end
    c[38] = ^c[37:0];
    return c;
  endfunction

  function automatic logic [31:0] decode_vec(input logic [38:0] c);
    logic [31:0] d;
    d = 32'd0;
    for (int i = 0; i < 32; i++) d[i] = c[data_pos(i) - 1];
    return d;
  endfunction

  // ---------------------------------------------------------------- 编码输出
  always_comb begin
    logic [38:0] c;
    c = encode_vec(enc_data);
    for (int b = 0; b < 6; b++) enc_code[b] = c[(1 << b) - 1];
    enc_code[6] = c[38];
  end

  // ---------------------------------------------------------------- 解码
  always_comb begin
    logic [38:0] c, cf;
    logic [5:0]  s;
    logic        p;
    c = 39'd0;
    for (int i = 0; i < 32; i++) c[data_pos(i) - 1] = dec_data[i];
    for (int b = 0; b < 6; b++) c[(1 << b) - 1] = dec_code[b];
    c[38] = dec_code[6];

    s = 6'd0;
    for (int b = 0; b < 6; b++)
      for (int q = 1; q <= 38; q++)
        if (((q >> b) & 1) != 0) s[b] ^= c[q - 1];

    p  = ^c;
    cf = c;
    dec_corrected = 1'b0;
    dec_double    = 1'b0;

    if (!p && (s == 6'd0)) begin
      // 无错
    end else if (p && (s != 6'd0) && (s <= 6'd38)) begin
      cf[int'(s) - 1] = ~cf[int'(s) - 1];       // 单比特错，按 syndrome 翻转
      dec_corrected = 1'b1;
    end else if (p && (s == 6'd0)) begin
      cf[38] = ~cf[38];                         // 总校验位本身错
      dec_corrected = 1'b1;
    end else begin
      dec_double = 1'b1;                        // 双比特错（不可纠正）
    end

    dec_data_out = decode_vec(cf);
  end

endmodule
