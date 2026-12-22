//=============================================================================
// uart_tx.v —— 极简 UART 发送器（8N1），安路 FPGA 验证工程用
//   DIV = CLK_HZ / BAUD（例如 50MHz / 115200 = 434）
//=============================================================================
`default_nettype none

module uart_tx #(
    parameter integer DIV = 434
) (
    input  wire       clk,
    input  wire       reset,
    input  wire [7:0] data,
    input  wire       start,
    output reg        tx,
    output reg        busy
);
  reg [9:0]  sh;
  reg [15:0] cnt;
  reg [3:0]  bit_i;

  always @(posedge clk) begin
    if (reset) begin
      tx    <= 1'b1;
      busy  <= 1'b0;
      cnt   <= 16'd0;
      bit_i <= 4'd0;
      sh    <= 10'h3FF;
    end else if (!busy) begin
      if (start) begin
        sh    <= {1'b1, data, 1'b0};   // {stop, data[7:0], start}
        busy  <= 1'b1;
        cnt   <= 16'd0;
        bit_i <= 4'd0;
        tx    <= 1'b0;
      end
    end else if (cnt == DIV - 1) begin
      cnt <= 16'd0;
      if (bit_i == 4'd9) begin
        busy <= 1'b0;
        tx   <= 1'b1;
      end else begin
        bit_i <= bit_i + 4'd1;
        tx    <= sh[bit_i + 4'd1];
      end
    end else begin
      cnt <= cnt + 16'd1;
    end
  end
endmodule
`default_nettype wire
