//=============================================================================
// tb_vdot_anlogic.v —— 安路 FPGA 顶层的 Verilator 自检平台
//   把 vdot_anlogic_top 跑起来，收 UART 全部输出（横幅 + 逐条结果 + 统计），
//   校验最后 14 字节恰为 "VDOT 24/24 OK\n" 即通过
//   （DIV=4、PACE_MS=0 只用于仿真加速；板上用 DIV=CLK_HZ/BAUD、PACE_MS=200）
//=============================================================================
`timescale 1ns/1ps
`default_nettype none

module tb_vdot_anlogic;
  localparam integer DIV = 4;

  reg  clk   = 1'b0;
  reg  reset_n = 1'b0;   // 低有效：先拉低复位
  wire uart_tx;
  wire [2:0] led_rgb;
  wire done;

  always #5 clk = ~clk;          // 100 MHz 仿真时钟（时间单位仅用于仿真）

  vdot_anlogic_top #(.DIV(DIV), .N_VEC(24), .PACE_MS(0)) dut (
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
  reg [111:0] hist = 112'd0;   // 最近 14 字节（校验最终行内容）

  always @(posedge clk) begin
    rx_valid <= 1'b0;
    if (!reset_n) st <= 2'd0;
    case (st)
      2'd0: begin
        if (!uart_tx) begin st <= 2'd1; cnt <= 16'd0; end
      end
      2'd1: begin                       // 起始位中点
        if (cnt == DIV/2 - 1) begin st <= 2'd2; cnt <= 16'd0; bitn <= 4'd0; end
        else cnt <= cnt + 16'd1;
      end
      2'd2: begin                       // 8 个数据位
        if (cnt == DIV - 1) begin
          cnt <= 16'd0;
          if (bitn == 4'd7) begin
            sh   <= {uart_tx, sh[7:1]};
            bitn <= 4'd0;
            st   <= 2'd3;
          end else begin
            sh   <= {uart_tx, sh[7:1]};
            bitn <= bitn + 4'd1;
          end
        end else cnt <= cnt + 16'd1;
      end
      2'd3: begin                       // 停止位
        if (cnt == DIV - 1) begin
          cnt <= 16'd0;
          st <= 2'd0;
          rx_data  <= sh;
          rx_valid <= 1'b1;
          nchar    <= nchar + 1;
        end else cnt <= cnt + 16'd1;
      end
      default: st <= 2'd0;
    endcase
  end

  always @(posedge clk) begin
    if (rx_valid) begin
      $write("%c", rx_data);
      hist <= {hist[103:0], rx_data};
    end
  end

  // ------------------------------------------------------------- 主流程
  integer cycles = 0;
  always @(posedge clk) if (reset_n) cycles <= cycles + 1;

  initial begin
    repeat (5) @(posedge clk);
    reset_n = 1'b1;
    wait (done === 1'b1);
    repeat (DIV * 10 * 2) @(posedge clk);   // 等最后一个字符发完
    $display("\n[tb] done=1  led_rgb=%03b  nchar=%0d  cycles=%0d", led_rgb, nchar, cycles);
    if ((nchar >= 14) && (hist == {"VDOT 24/24 OK", 8'h0A})) begin
      $display("[tb] TB_PASS");
    end else begin
      $display("[tb] TB_FAIL (UART output missing or final line mismatch)");
    end
    $finish;
  end

  initial begin
    #2000000;
    $display("\n[tb] TIMEOUT");
    $finish;
  end
endmodule
`default_nettype wire
