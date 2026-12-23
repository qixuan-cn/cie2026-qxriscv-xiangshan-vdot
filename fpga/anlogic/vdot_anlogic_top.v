//=============================================================================
// vdot_anlogic_top.v —— 安路低端 FPGA 实物验证顶层（VDot 指令自检）
//
// 流程：
//   1. 从 vdot_rom 读出 24 条测试向量（三条指令 + 边界）
//   2. 逐条驱动 VDot（in_valid 一拍），等 3 拍取 out_vd
//   3. 与 ROM 中的期望值比较，统计通过数
//   4. 通过 UART 输出一行 "VDOT 24/24 OK\n"（失败则 "NG"）
//   5. LED[3:0] = 通过数低 4 位，done 拉高
//
// 板级：clk 接板载晶振（50 MHz），DIV = CLK_HZ/BAUD。
//=============================================================================
`default_nettype none

module vdot_anlogic_top #(
    parameter integer DIV   = 87,    // CLK_HZ / BAUD（10MHz->87, 24MHz->208, 50MHz->434, 100MHz->868）
    parameter integer N_VEC = 24
) (
    input  wire       clk,
    input  wire       reset_n,      // 板载 KEY1(P83)：低有效（按下=0）；不接可悬空（上拉=1）
    output wire       uart_tx,
    output wire [2:0] led_rgb,   // RGB 状态灯：蓝=运行，白=通过，红=失败
    output wire       done
);

  // ------------------------------------------------------ 上电自动复位
  // 板子上没有复位按键也能跑：上电/配置完成后计数器保持内部复位 256 拍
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
  // 注意：板载 KEY1 是低有效（SW1→GND + 上拉），这里取反；内部还有上电自动复位
  wire rst = ~reset_n | por_rst;

  // ------------------------------------------------------------ 测试向量 ROM
  reg  [4:0]   rom_addr;
  wire [127:0] rom_vs1, rom_vs2, rom_exp;
  wire [1:0]   rom_mode;

  vdot_rom u_rom (
      .addr(rom_addr), .vs1(rom_vs1), .vs2(rom_vs2),
      .mode(rom_mode), .exp_vd(rom_exp)
  );

  // ------------------------------------------------------------------- DUT
  reg          in_valid;
  reg  [127:0] in_vs1, in_vs2;
  reg  [1:0]   in_mode;
  wire [127:0] out_vd;
  wire         out_valid, out_illegal, out_dirty;

  VDot u_dut (
      .clk(clk), .reset(rst),
      .in_valid(in_valid), .in_vs1(in_vs1), .in_vs2(in_vs2),
      .in_vl_zero(1'b0), .in_vm(1'b1), .in_sew(3'd0), .in_lmul(3'd0),
      .in_mode(in_mode),
      .out_vd(out_vd), .out_valid(out_valid),
      .out_illegal(out_illegal), .out_dirty(out_dirty)
  );

  // ------------------------------------------------------------------- FSM
  localparam [2:0] S_IDLE  = 3'd0,
                   S_ISSUE = 3'd1,
                   S_WAIT  = 3'd2,
                   S_MSG   = 3'd3,
                   S_DONE  = 3'd4;

  reg [2:0]  state;
  reg [4:0]  idx;
  reg [2:0]  wait_cnt;
  reg [7:0]  pass_cnt;
  reg [7:0]  msg_idx;
  reg        msg_busy;

  // 消息缓冲区： "VDOT d1 d0 / t1 t0  X X \n" （14 字节）
  reg [7:0]  msg [0:13];
  wire [7:0] pass_tens = (pass_cnt >= 8'd20) ? 8'd2 :
                         (pass_cnt >= 8'd10) ? 8'd1 : 8'd0;
  wire [7:0] pass_ones = pass_cnt - pass_tens * 8'd10;
  localparam [7:0] TENS   = N_VEC / 10;
  localparam [7:0] ONES   = N_VEC % 10;
  localparam [7:0] N_VEC8 = N_VEC;
  localparam [4:0] N_VEC5 = N_VEC;
  wire       all_ok = (pass_cnt == N_VEC8);

  // ------------------------------------------------------------------ UART
  wire tx_busy;
  reg  [7:0] tx_data;
  reg        tx_start;

  uart_tx #(.DIV(DIV)) u_uart (
      .clk(clk), .reset(rst), .data(tx_data), .start(tx_start),
      .tx(uart_tx), .busy(tx_busy)
  );

  assign done = (state == S_DONE);
  // RGB 状态灯：运行中=蓝(001)，通过=白(111)，失败=红(100)
  // RGB 灯共阳（3V3→LED→电阻→管脚）：**低电平点亮**，所以这里取反
  wire [2:0] led_on = (state == S_DONE) ? (all_ok ? 3'b111 : 3'b100) : 3'b001;
  assign led_rgb = ~led_on;

  integer k;
  always @(posedge clk) begin
    if (rst) begin
      state    <= S_IDLE;
      idx      <= 5'd0;
      wait_cnt <= 3'd0;
      pass_cnt <= 8'd0;
      msg_idx  <= 8'd0;
      msg_busy <= 1'b0;
      in_valid <= 1'b0;
      in_vs1   <= 128'd0;
      in_vs2   <= 128'd0;
      in_mode  <= 2'd0;
      rom_addr <= 5'd0;
      tx_start <= 1'b0;
      tx_data  <= 8'd0;
    end else begin
      tx_start <= 1'b0;
      case (state)
        // -------------------------------------------------------------
        S_IDLE: begin
          idx      <= 5'd0;
          pass_cnt <= 8'd0;
          rom_addr <= 5'd0;
          state    <= S_ISSUE;
        end
        // 发一条向量（一拍）
        S_ISSUE: begin
          in_valid <= 1'b1;
          in_vs1   <= rom_vs1;
          in_vs2   <= rom_vs2;
          in_mode  <= rom_mode;
          wait_cnt <= 3'd0;
          state    <= S_WAIT;
        end
        // 等 3 拍取结果（EX1 -> EX2 -> WB）
        S_WAIT: begin
          in_valid <= 1'b0;
          if (wait_cnt == 3'd3) begin
            if (out_valid && (out_vd == rom_exp)) begin
              pass_cnt <= pass_cnt + 8'd1;
            end
            if (idx + 5'd1 == N_VEC5) begin
              state <= S_MSG;
            end else begin
              idx      <= idx + 5'd1;
              rom_addr <= idx + 5'd1;
              state    <= S_ISSUE;
            end
          end else begin
            wait_cnt <= wait_cnt + 3'd1;
          end
        end
        // 组装并发送一行结果
        S_MSG: begin
          if (!msg_busy) begin
            msg[0]  <= "V"; msg[1] <= "D"; msg[2] <= "O"; msg[3] <= "T";
            msg[4]  <= " ";
            msg[5]  <= 8'd48 + pass_tens;
            msg[6]  <= 8'd48 + pass_ones;
            msg[7]  <= "/";
            msg[8]  <= 8'd48 + TENS;
            msg[9]  <= 8'd48 + ONES;
            msg[10] <= " ";
            msg[11] <= all_ok ? "O" : "N";
            msg[12] <= all_ok ? "K" : "G";
            msg[13] <= 8'h0A;
            msg_busy <= 1'b1;
            msg_idx  <= 8'd0;
          end else if (!tx_busy && !tx_start) begin
            if (msg_idx == 8'd14) begin
              state <= S_DONE;
            end else begin
              tx_data  <= msg[msg_idx[3:0]];
              tx_start <= 1'b1;
              msg_idx  <= msg_idx + 8'd1;
            end
          end
        end
        S_DONE: begin
          state <= S_DONE;
        end
        default: state <= S_IDLE;
      endcase
    end
  end
endmodule
`default_nettype wire
