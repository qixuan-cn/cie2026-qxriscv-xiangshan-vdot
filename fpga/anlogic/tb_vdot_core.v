//=============================================================================
// tb_vdot_core.v —— Phase B（迷你 RISC-V 核执行 vdot 程序）Verilator 自检
//                   可视化升级版：逐条指令 trace + 最终结果块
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

  vdot_soc_top #(.DIV(DIV), .PACE_MS(0)) dut (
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
  reg [7:0]  mem [0:32767];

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
              cnt <= 16'd0; st <= 2'd0; rx_data <= sh; rx_valid <= 1'b1;
              mem[nchar] <= sh;          // 用自增前的 nchar 作下标（避免 NBA 竞争偏移）
              nchar <= nchar + 1;
            end else cnt <= cnt + 16'd1;
      default: st <= 2'd0;
    endcase
  end

  // 结束后校验
  always @(posedge clk) if (rx_valid) $write("%c", rx_data);

  // 期望的最终结果块（31 字节，与旧版输出一致）
  reg [8*31-1:0] exp_tail;
  integer k, nline, nfail;
  reg tail_ok, has_vdot, has_halt, has_vle, has_vse;
  initial begin
    exp_tail = "00000198 FFFFFFEC 00000003 \nOK\n";
    repeat (5) @(posedge clk);
    reset_n = 1'b1;
    wait (done === 1'b1);
    repeat (500) @(posedge clk);

    // 1) 最终 31 字节逐位一致
    tail_ok = (nchar >= 31);
    for (k = 0; k < 31; k = k + 1)
      if (mem[nchar-31+k] !== exp_tail[8*(30-k) +: 8]) tail_ok = 0;

    // 2) trace 行数（以 '#' 开头的行）与关键助记符
    nline = 0; has_vdot = 0; has_halt = 0; has_vle = 0; has_vse = 0;
    for (k = 0; k < nchar; k = k + 1) begin
      if (mem[k] == "#" && (k == 0 || mem[k-1] == 8'h0A)) nline = nline + 1;
      if (k + 4 < nchar && mem[k] == "V" && mem[k+1] == "D" &&
          mem[k+2] == "O" && mem[k+3] == "T") has_vdot = 1;
      if (k + 4 < nchar && mem[k] == "H" && mem[k+1] == "A" &&
          mem[k+2] == "L" && mem[k+3] == "T") has_halt = 1;
      if (k + 4 < nchar && mem[k] == "V" && mem[k+1] == "L" &&
          mem[k+2] == "E" && mem[k+3] == "8") has_vle = 1;
      if (k + 4 < nchar && mem[k] == "V" && mem[k+1] == "S" &&
          mem[k+2] == "E" && mem[k+3] == "8") has_vse = 1;
    end

    nfail = 0;
    if (!tail_ok)                       begin nfail = nfail + 1; $display("[tb] FAIL: tail mismatch"); end
    if (nline < 200)                    begin nfail = nfail + 1; $display("[tb] FAIL: trace lines=%0d (<200)", nline); end
    if (!has_vdot || !has_halt || !has_vle || !has_vse)
                                        begin nfail = nfail + 1; $display("[tb] FAIL: missing tags"); end
    if (led_rgb !== 3'b000)             begin nfail = nfail + 1; $display("[tb] FAIL: led=%03b", led_rgb); end

    $display("\n[tb] done=1 led_rgb=%03b nchar=%0d trace_lines=%0d", led_rgb, nchar, nline);
    if (nfail == 0) $display("TB_PASS");
    else            $display("TB_FAIL (%0d)", nfail);
    $finish;
  end

  initial begin
    #50000000;
    $display("\n[tb] TIMEOUT pc=%h", dut.u_core.pc);
    $finish;
  end
endmodule
`default_nettype wire