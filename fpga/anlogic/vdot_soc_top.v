//=============================================================================
// vdot_soc_top.v —— Phase B 顶层：迷你 RISC-V 核 + vdot + UART + LED
//
// 板卡：PotatoPie V4.3（EG4S20NG88），clk 10 MHz（P11），uart_tx P3，RGB 共阳。
// 程序：vdot_prog_rom.v（由 vdot_core_prog.S 汇编而来，62 字）
//=============================================================================
`default_nettype none

module vdot_soc_top #(
    parameter integer DIV = 87            // CLK_HZ / BAUD
) (
    input  wire       clk,
    input  wire       reset_n,            // KEY1(P83)，低有效
    output wire       uart_tx,
    output wire [2:0] led_rgb,
    output wire       done
);

  // 上电自动复位
  reg [7:0] por_cnt = 8'd0;
  reg       por_rst = 1'b1;
  always @(posedge clk) begin
    if (por_cnt != 8'hFF) begin
      por_cnt <= por_cnt + 8'd1;
      por_rst <= 1'b1;
    end else begin
      por_rst <= 1'b0;
    end
  end
  wire rst = ~reset_n | por_rst;

  // UART
  wire       uart_start, uart_busy;
  wire [7:0] uart_data;

  uart_tx #(.DIV(DIV)) u_tx (
      .clk(clk), .reset(rst), .data(uart_data), .start(uart_start),
      .tx(uart_tx), .busy(uart_busy)
  );

  // 核
  wire        halted;
  wire [31:0] dbg_pc;

  vdot_core u_core (
      .clk(clk), .reset(rst),
      .uart_start(uart_start), .uart_data(uart_data), .uart_busy(uart_busy),
      .halted(halted), .dbg_pc(dbg_pc)
  );

  assign done = halted;
  wire [2:0] led_on = halted ? 3'b111 : 3'b001;
  assign led_rgb = ~led_on;             // 共阳，低电平点亮
endmodule
`default_nettype wire
