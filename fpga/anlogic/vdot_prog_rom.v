// 由 build_core_prog.py 从 vdot_core_prog.S 生成，请勿手改
`default_nettype none

module vdot_prog_rom (
    input  wire [7:0]  addr,
    output reg  [31:0] data
);
  always @(*) begin
    case (addr)
      8'd0: data = 32'h00000097;
      8'd1: data = 32'h0d008093;
      8'd2: data = 32'h02008087;
      8'd3: data = 32'h01008093;
      8'd4: data = 32'h02008107;
      8'd5: data = 32'hfe2081d7;
      8'd6: data = 32'hfa208257;
      8'd7: data = 32'hf62082d7;
      8'd8: data = 32'h00001137;
      8'd9: data = 32'h020101a7;
      8'd10: data = 32'h00012183;
      8'd11: data = 32'h0600056f;
      8'd12: data = 32'h00001137;
      8'd13: data = 32'h01010113;
      8'd14: data = 32'h02010227;
      8'd15: data = 32'h00012183;
      8'd16: data = 32'h04c0056f;
      8'd17: data = 32'h00001137;
      8'd18: data = 32'h02010113;
      8'd19: data = 32'h020102a7;
      8'd20: data = 32'h00012183;
      8'd21: data = 32'h0380056f;
      8'd22: data = 32'h100003b7;
      8'd23: data = 32'h00a00413;
      8'd24: data = 32'h00838023;
      8'd25: data = 32'h04f00413;
      8'd26: data = 32'h00838023;
      8'd27: data = 32'h04b00413;
      8'd28: data = 32'h00838023;
      8'd29: data = 32'h00a00413;
      8'd30: data = 32'h00838023;
      8'd31: data = 32'h10000137;
      8'd32: data = 32'h00410113;
      8'd33: data = 32'h00012023;
      8'd34: data = 32'h0000006f;
      8'd35: data = 32'h00800313;
      8'd36: data = 32'h100003b7;
      8'd37: data = 32'h01c1d413;
      8'd38: data = 32'h00f47413;
      8'd39: data = 32'h00a00493;
      8'd40: data = 32'h00944663;
      8'd41: data = 32'h03740413;
      8'd42: data = 32'h0080006f;
      8'd43: data = 32'h03040413;
      8'd44: data = 32'h00838023;
      8'd45: data = 32'h00419193;
      8'd46: data = 32'hfff30313;
      8'd47: data = 32'hfc031ce3;
      8'd48: data = 32'h02000413;
      8'd49: data = 32'h00838023;
      8'd50: data = 32'h00050067;
      8'd51: data = 32'h00000013;
      8'd52: data = 32'h04030201;
      8'd53: data = 32'h08070605;
      8'd54: data = 32'h0c0b0a09;
      8'd55: data = 32'h100f0e0d;
      8'd56: data = 32'h0d0e0f10;
      8'd57: data = 32'h090a0b0c;
      8'd58: data = 32'h05060708;
      8'd59: data = 32'h01020304;
      8'd60: data = 32'h00000013;
      8'd61: data = 32'h00000013;
      default: data = 32'h00000013;   // NOP (addi x0,x0,0)
    endcase
  end
endmodule
`default_nettype wire
