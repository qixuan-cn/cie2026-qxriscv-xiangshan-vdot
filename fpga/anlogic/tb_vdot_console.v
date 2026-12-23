//=============================================================================
// tb_vdot_console.v —— 调试控制台 Verilator 自检平台
//   发一条 "V 0 <vs1> <vs2>" 命令，收 "R <vd> OK"，与黄金模型比对
//=============================================================================
`timescale 1ns/1ps
`default_nettype none

module tb_vdot_console;
  localparam integer DIV = 4;

  reg  clk = 1'b0;
  reg  reset_n = 1'b0;
  reg  uart_rx = 1'b1;
  wire uart_tx;
  wire [2:0] led_rgb;
  wire done;

  always #5 clk = ~clk;

  vdot_console_top #(.DIV(DIV)) dut (
      .clk(clk), .reset_n(reset_n), .uart_rx(uart_rx),
      .uart_tx(uart_tx), .led_rgb(led_rgb), .done(done)
  );

  // ------------------------------------------------------------ 发一个字节
  task automatic send_byte(input [7:0] b);
    integer i;
    begin
      uart_rx = 1'b0;                    // start
      repeat (DIV) @(posedge clk);
      for (i = 0; i < 8; i = i + 1) begin
        uart_rx = b[i];
        repeat (DIV) @(posedge clk);
      end
      uart_rx = 1'b1;                    // stop
      repeat (DIV) @(posedge clk);
    end
  endtask

  task automatic send_str(input [8*80-1:0] s, input integer n);
    integer i;
    begin
      for (i = 0; i < n; i = i + 1)
        send_byte(s[8*(n-1-i) +: 8]);
    end
  endtask

  // ------------------------------------------------------------ 收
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
    repeat (300) @(posedge clk);   // 等上电自动复位（256 拍）结束
    // vdot.vv: x=1..8 (lane0..7) -> vs1 low 64b = 0807060504030201
    //          w=8..1            -> vs2 low 64b = 0102030405060708
    // 期望 out_vd = 0x78
    send_str("V 0 00000000000000000807060504030201 00000000000000000102030405060708\n", 70);
    repeat (DIV * 10 * 45) @(posedge clk);
    send_str("V 1 77777777777777777777777777777777 77777777777777777777777777777777\n", 70);
    repeat (DIV * 10 * 45) @(posedge clk);
    send_str("V 2 01010101010101010101010101010101 00000000000000000000000055555555\n", 70);
    repeat (DIV * 10 * 45) @(posedge clk);
    send_str("H\n", 2);
    repeat (DIV * 10 * 45) @(posedge clk);
    $display("\n[tb] nchar=%0d led_rgb=%03b", nchar, led_rgb);
    $finish;
  end

  initial begin
    #20000000;
    $display("\n[tb] TIMEOUT");
    $finish;
  end
endmodule
`default_nettype wire
