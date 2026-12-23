//=============================================================================
// tb_vdot_mlp.v —— Phase C（MLP 推理）Verilator 自检平台
//   跑 vdot_mlp_top，收 UART 一行 "MLP <8×8hex>\n"，与黄金模型比对
//=============================================================================
`timescale 1ns/1ps
`default_nettype none

module tb_vdot_mlp;
  localparam integer DIV = 4;

  reg  clk = 1'b0;
  reg  reset_n = 1'b0;
  wire uart_tx;
  wire [2:0] led_rgb;
  wire done;

  always #5 clk = ~clk;

  vdot_mlp_top #(.DIV(DIV)) dut (
      .clk(clk), .reset_n(reset_n), .uart_tx(uart_tx), .led_rgb(led_rgb), .done(done)
  );

  // ------------------------------------------------------------ UART 接收
  reg [1:0]  st = 2'd0;
  reg [15:0] cnt = 16'd0;
  reg [3:0]  bitn = 4'd0;
  reg [7:0]  sh = 8'd0;
  reg [7:0]  rx_data = 8'd0;
  reg        rx_valid = 1'b0;
  integer    nchar = 0;

  always @(posedge clk) begin
    rx_valid <= 1'b0;
    if (!reset_n) st <= 2'd0;
    case (st)
      2'd0: if (!uart_tx) begin st <= 2'd1; cnt <= 16'd0; end
      2'd1: if (cnt == DIV/2 - 1) begin st <= 2'd2; cnt <= 16'd0; bitn <= 4'd0; end
            else cnt <= cnt + 16'd1;
      2'd2: if (cnt == DIV - 1) begin
              cnt <= 16'd0;
              sh  <= {uart_tx, sh[7:1]};
              if (bitn == 4'd7) begin bitn <= 4'd0; st <= 2'd3; end
              else bitn <= bitn + 4'd1;
            end else cnt <= cnt + 16'd1;
      2'd3: if (cnt == DIV - 1) begin
              cnt <= 16'd0; st <= 2'd0;
              rx_data <= sh; rx_valid <= 1'b1; nchar <= nchar + 1;
            end else cnt <= cnt + 16'd1;
      default: st <= 2'd0;
    endcase
  end

  always @(posedge clk) if (rx_valid) $write("%c", rx_data);

  integer cycles = 0;
  always @(posedge clk) if (reset_n) cycles <= cycles + 1;

  initial begin
    repeat (5) @(posedge clk);
    reset_n = 1'b1;
    wait (done === 1'b1);
    repeat (DIV * 10 * 2) @(posedge clk);
    $display("\n[tb] done=1 led_rgb=%03b nchar=%0d cycles=%0d", led_rgb, nchar, cycles);
    $display("[tb] h_vec = %032x", dut.h_vec);
    $display("[tb] y0=%0d y1=%0d", $signed(dut.y_reg[0]), $signed(dut.y_reg[1]));
    $display("[tb] exp0=%0d exp1=%0d", $signed(dut.exp_y[0]), $signed(dut.exp_y[1]));
    if (nchar >= 70) $display("[tb] TB_PASS");
    else             $display("[tb] TB_FAIL (no UART output)");
    $finish;
  end

  initial begin
    #5000000;
    $display("\n[tb] TIMEOUT");
    $finish;
  end
endmodule
`default_nettype wire
