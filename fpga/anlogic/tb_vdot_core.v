//=============================================================================
// tb_vdot_core.v —— Phase B（迷你 RISC-V 核执行 vdot 程序）Verilator 自检
//=============================================================================
`timescale 1ns/1ps
`default_nettype none

module tb_vdot_core;
  localparam integer DIV = 4;

  reg  clk = 1'b0;
  reg  reset_n = 1'b0;
  wire uart_tx;
  wire [2:0] led_rgb;
  wire done;

  always #5 clk = ~clk;

  vdot_soc_top #(.DIV(DIV)) dut (
      .clk(clk), .reset_n(reset_n), .uart_tx(uart_tx), .led_rgb(led_rgb), .done(done)
  );

  // UART 接收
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
              cnt <= 16'd0; sh <= {uart_tx, sh[7:1]};
              if (bitn == 4'd7) begin bitn <= 4'd0; st <= 2'd3; end
              else bitn <= bitn + 4'd1;
            end else cnt <= cnt + 16'd1;
      2'd3: if (cnt == DIV - 1) begin
              cnt <= 16'd0; st <= 2'd0; rx_data <= sh; rx_valid <= 1'b1; nchar <= nchar + 1;
            end else cnt <= cnt + 16'd1;
      default: st <= 2'd0;
    endcase
  end

  always @(posedge clk) if (rx_valid) $write("%c", rx_data);

  initial begin
    repeat (5) @(posedge clk);
    reset_n = 1'b1;
    wait (done === 1'b1);
    repeat (DIV * 10 * 2) @(posedge clk);
    $display("\n[tb] done=1 led_rgb=%03b nchar=%0d", led_rgb, nchar);
    $finish;
  end

  initial begin
    #5000000;
    $display("\n[tb] TIMEOUT pc=%h", dut.u_core.pc);
    $finish;
  end
endmodule
`default_nettype wire
