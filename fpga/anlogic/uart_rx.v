//=============================================================================
// uart_rx.v —— 极简 UART 接收器（8N1），安路 FPGA 调试控制台用
//   DIV = CLK_HZ / BAUD（10MHz / 115200 = 87）
//=============================================================================
`default_nettype none

module uart_rx #(
    parameter integer DIV = 87
) (
    input  wire       clk,
    input  wire       reset,
    input  wire       rx,
    output reg  [7:0] data,
    output reg        valid
);
  localparam [1:0] S_IDLE = 2'd0, S_START = 2'd1, S_DATA = 2'd2, S_STOP = 2'd3;

  reg [1:0]  st;
  reg [15:0] cnt;
  reg [2:0]  bitn;
  reg [7:0]  sh;

  always @(posedge clk) begin
    if (reset) begin
      st    <= S_IDLE;
      cnt   <= 16'd0;
      bitn  <= 3'd0;
      sh    <= 8'd0;
      data  <= 8'd0;
      valid <= 1'b0;
    end else begin
      valid <= 1'b0;
      case (st)
        S_IDLE: begin
          if (!rx) begin st <= S_START; cnt <= 16'd0; end
        end
        S_START: begin
          if (cnt == DIV/2 - 1) begin st <= S_DATA; cnt <= 16'd0; bitn <= 3'd0; end
          else cnt <= cnt + 16'd1;
        end
        S_DATA: begin
          if (cnt == DIV - 1) begin
            cnt  <= 16'd0;
            sh   <= {rx, sh[7:1]};
            if (bitn == 3'd7) begin bitn <= 3'd0; st <= S_STOP; end
            else bitn <= bitn + 3'd1;
          end else cnt <= cnt + 16'd1;
        end
        S_STOP: begin
          if (cnt == DIV - 1) begin
            cnt <= 16'd0;
            st  <= S_IDLE;
            data  <= sh;
            valid <= 1'b1;
          end else cnt <= cnt + 16'd1;
        end
        default: st <= S_IDLE;
      endcase
    end
  end
endmodule
`default_nettype wire
