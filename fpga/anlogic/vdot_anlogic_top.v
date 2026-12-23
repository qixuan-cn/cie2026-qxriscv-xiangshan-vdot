//=============================================================================
// vdot_anlogic_top.v —— 安路低端 FPGA 实物验证顶层（VDot 指令自检，全程可视版）
//
// 流程：
//   1. 上电/复位后先打印横幅
//   2. 从 vdot_rom 逐条读出 24 条测试向量（INT8×8 + INT4×8 + BNET×8）
//   3. 每条驱动 VDot（in_valid 一拍），等 3 拍取 out_vd，与期望值比较
//   4. 每条实时打印一行：#NN MODE exp=<48bit hex> got=<48bit hex> PASS|FAIL
//   5. 全部跑完打印分模式统计 + 一行 "VDOT 24/24 OK\n"（失败则 "NG"）
//   6. RGB LED：测试中蓝色随进度闪烁，通过=白，失败=红；done 拉高
//
// 可视化参数：
//   PACE_MS —— 每条向量之间的停顿（毫秒）。默认 200：整轮约 5 秒，
//              肉眼可看清 LED 逐条闪烁、串口逐行滚动。0 = 全速（仿真用）。
//   显示只取 exp/got 的低 48 位（当前 ROM 期望值均 ≤48 位）；
//   PASS/FAIL 判定仍是完整 128 位比较，不受显示截断影响。
//
// 板级：clk 接板载 10 MHz 晶振（P11），DIV = CLK_HZ/BAUD = 87。
//=============================================================================
`default_nettype none

module vdot_anlogic_top #(
    parameter integer DIV     = 87,           // CLK_HZ / BAUD（10MHz->87, 50MHz->434）
    parameter integer N_VEC   = 24,
    parameter integer CLK_HZ  = 10_000_000,   // 板载晶振频率（用于 PACE 换算）
    parameter integer PACE_MS = 200           // 每条向量间停顿(ms)；0=全速（仿真）
) (
    input  wire       clk,
    input  wire       reset_n,      // 板载 KEY1(P83)：低有效（按下=0）；不接可悬空（上拉=1）
    output wire       uart_tx,
    output wire [2:0] led_rgb,      // RGB 状态灯：蓝闪=运行，白=通过，红=失败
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
  localparam [3:0] S_IDLE    = 4'd0,   // 初始化
                   S_BANNER  = 4'd1,   // 组装横幅
                   S_ISSUE   = 4'd2,   // 发一条向量
                   S_WAIT    = 4'd3,   // 等 3 拍取结果并比较
                   S_LINE    = 4'd4,   // 组装该条结果行
                   S_PACE    = 4'd5,   // 停顿（LED 闪烁），推进到下一条
                   S_SUMMARY = 4'd6,   // 组装分模式统计行
                   S_FINAL   = 4'd7,   // 组装最终结论行
                   S_SEND    = 4'd8,   // 通用发送引擎
                   S_DONE    = 4'd9;

  reg  [3:0]  state;
  reg  [4:0]  idx;
  reg  [2:0]  wait_cnt;
  reg  [7:0]  pass_cnt;
  reg  [23:0] pace_cnt;

  // 比较结果捕获（供结果行显示）
  reg  [47:0] cap_exp, cap_got;
  reg  [1:0]  cap_mode;
  reg         cap_pass;

  // 分模式计数（ issued / passed ）
  reg  [7:0]  iss0, iss1, iss2;
  reg  [7:0]  pas0, pas1, pas2;

  // ------------------------------------------------------ 消息缓冲与发送引擎
  // 最长消息 = 横幅 49 字节；缓冲 64 字节
  reg  [7:0]  msg [0:63];
  reg  [6:0]  msg_len;
  reg  [6:0]  msg_idx;
  reg         msg_busy;
  reg  [3:0]  msg_next;    // 发送完成后跳转的状态

  localparam integer PACE_CYC = PACE_MS * (CLK_HZ / 1000);
  localparam [4:0]   N_VEC5   = N_VEC;
  localparam [7:0]   N_VEC8   = N_VEC;
  localparam [7:0]   TENS     = N_VEC / 10;
  localparam [7:0]   ONES     = N_VEC % 10;
  wire               all_ok   = (pass_cnt == N_VEC8);

  // 最终行 "VDOT d1 d0 / t1 t0  X X \n"
  wire [7:0] pass_tens = (pass_cnt >= 8'd20) ? 8'd2 :
                         (pass_cnt >= 8'd10) ? 8'd1 : 8'd0;
  wire [7:0] pass_ones = pass_cnt - pass_tens * 8'd10;
  // 结果行序号 "#NN"（1 基）
  wire [7:0] vec_num  = {3'd0, idx} + 8'd1;
  wire [7:0] vec_tens = (vec_num >= 8'd20) ? 8'd2 :
                        (vec_num >= 8'd10) ? 8'd1 : 8'd0;
  wire [7:0] vec_ones = vec_num - vec_tens * 8'd10;

  // 4bit -> hex 字符
  function [7:0] hexch(input [3:0] n);
    begin
      hexch = (n < 4'd10) ? (8'd48 + {4'd0, n}) : (8'd87 + {4'd0, n});
    end
  endfunction

  // 模式 -> 4 字符名
  function [31:0] modename(input [1:0] m);
    begin
      case (m)
        2'd0:    modename = "INT8";
        2'd1:    modename = "INT4";
        2'd2:    modename = "BNET";
        default: modename = "RSVD";
      endcase
    end
  endfunction

  wire [31:0] mname = modename(cap_mode);

  // ------------------------------------------------------------------ UART
  wire tx_busy;
  reg  [7:0] tx_data;
  reg        tx_start;

  uart_tx #(.DIV(DIV)) u_uart (
      .clk(clk), .reset(rst), .data(tx_data), .start(tx_start),
      .tx(uart_tx), .busy(tx_busy)
  );

  assign done = (state == S_DONE);

  // RGB 状态灯（共阳，低电平点亮）：
  //   运行中=蓝；PACE 后半段熄灭 → 每条向量一次可见闪烁；通过=白，失败=红
  wire pace_half = (PACE_CYC != 0) && (pace_cnt >= (PACE_CYC / 2));
  wire [2:0] led_on = (state == S_DONE) ? (all_ok ? 3'b111 : 3'b100) :
                      ((state == S_PACE) && pace_half) ? 3'b000 : 3'b001;
  assign led_rgb = ~led_on;

  always @(posedge clk) begin
    if (rst) begin
      state    <= S_IDLE;
      idx      <= 5'd0;
      wait_cnt <= 3'd0;
      pass_cnt <= 8'd0;
      pace_cnt <= 24'd0;
      cap_exp  <= 48'd0;
      cap_got  <= 48'd0;
      cap_mode <= 2'd0;
      cap_pass <= 1'b0;
      iss0 <= 8'd0; iss1 <= 8'd0; iss2 <= 8'd0;
      pas0 <= 8'd0; pas1 <= 8'd0; pas2 <= 8'd0;
      msg_len  <= 7'd0;
      msg_idx  <= 7'd0;
      msg_busy <= 1'b0;
      msg_next <= S_IDLE;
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
          state    <= S_BANNER;
        end
        // 横幅："VDOT FPGA self-test: NN vectors (INT8/INT4/BNET)\n"（49B）
        S_BANNER: begin
          msg[0]  <= "V"; msg[1]  <= "D"; msg[2]  <= "O"; msg[3]  <= "T";
          msg[4]  <= " "; msg[5]  <= "F"; msg[6]  <= "P"; msg[7]  <= "G";
          msg[8]  <= "A"; msg[9]  <= " "; msg[10] <= "s"; msg[11] <= "e";
          msg[12] <= "l"; msg[13] <= "f"; msg[14] <= "-"; msg[15] <= "t";
          msg[16] <= "e"; msg[17] <= "s"; msg[18] <= "t"; msg[19] <= ":";
          msg[20] <= " "; msg[21] <= 8'd48 + TENS; msg[22] <= 8'd48 + ONES;
          msg[23] <= " "; msg[24] <= "v"; msg[25] <= "e"; msg[26] <= "c";
          msg[27] <= "t"; msg[28] <= "o"; msg[29] <= "r"; msg[30] <= "s";
          msg[31] <= " "; msg[32] <= "("; msg[33] <= "I"; msg[34] <= "N";
          msg[35] <= "T"; msg[36] <= "8"; msg[37] <= "/"; msg[38] <= "I";
          msg[39] <= "N"; msg[40] <= "T"; msg[41] <= "4"; msg[42] <= "/";
          msg[43] <= "B"; msg[44] <= "N"; msg[45] <= "E"; msg[46] <= "T";
          msg[47] <= ")"; msg[48] <= 8'h0A;
          msg_len  <= 7'd49;
          msg_next <= S_ISSUE;
          msg_busy <= 1'b1;
          msg_idx  <= 7'd0;
          state    <= S_SEND;
        end
        // 发一条向量（一拍）
        S_ISSUE: begin
          in_valid <= 1'b1;
          in_vs1   <= rom_vs1;
          in_vs2   <= rom_vs2;
          in_mode  <= rom_mode;
          wait_cnt <= 3'd0;
          case (rom_mode)
            2'd0: iss0 <= iss0 + 8'd1;
            2'd1: iss1 <= iss1 + 8'd1;
            2'd2: iss2 <= iss2 + 8'd1;
            default: ;
          endcase
          state <= S_WAIT;
        end
        // 等 3 拍取结果（EX1 -> EX2 -> WB），完整 128 位比较
        S_WAIT: begin
          in_valid <= 1'b0;
          if (wait_cnt == 3'd3) begin
            cap_exp  <= rom_exp[47:0];
            cap_got  <= out_vd[47:0];
            cap_mode <= rom_mode;
            cap_pass <= out_valid && (out_vd == rom_exp);
            if (out_valid && (out_vd == rom_exp)) begin
              pass_cnt <= pass_cnt + 8'd1;
              case (rom_mode)
                2'd0: pas0 <= pas0 + 8'd1;
                2'd1: pas1 <= pas1 + 8'd1;
                2'd2: pas2 <= pas2 + 8'd1;
                default: ;
              endcase
            end
            state <= S_LINE;
          end else begin
            wait_cnt <= wait_cnt + 3'd1;
          end
        end
        // 结果行："#NN MODE exp=<12hex> got=<12hex> PASS|FAIL\n"（48B）
        S_LINE: begin
          msg[0]  <= "#";
          msg[1]  <= 8'd48 + vec_tens;
          msg[2]  <= 8'd48 + vec_ones;
          msg[3]  <= " ";
          msg[4]  <= mname[31:24]; msg[5]  <= mname[23:16];
          msg[6]  <= mname[15:8];  msg[7]  <= mname[7:0];
          msg[8]  <= " "; msg[9]  <= "e"; msg[10] <= "x"; msg[11] <= "p";
          msg[12] <= "=";
          msg[13] <= hexch(cap_exp[47:44]); msg[14] <= hexch(cap_exp[43:40]);
          msg[15] <= hexch(cap_exp[39:36]); msg[16] <= hexch(cap_exp[35:32]);
          msg[17] <= hexch(cap_exp[31:28]); msg[18] <= hexch(cap_exp[27:24]);
          msg[19] <= hexch(cap_exp[23:20]); msg[20] <= hexch(cap_exp[19:16]);
          msg[21] <= hexch(cap_exp[15:12]); msg[22] <= hexch(cap_exp[11:8]);
          msg[23] <= hexch(cap_exp[7:4]);   msg[24] <= hexch(cap_exp[3:0]);
          msg[25] <= " "; msg[26] <= "g"; msg[27] <= "o"; msg[28] <= "t";
          msg[29] <= "=";
          msg[30] <= hexch(cap_got[47:44]); msg[31] <= hexch(cap_got[43:40]);
          msg[32] <= hexch(cap_got[39:36]); msg[33] <= hexch(cap_got[35:32]);
          msg[34] <= hexch(cap_got[31:28]); msg[35] <= hexch(cap_got[27:24]);
          msg[36] <= hexch(cap_got[23:20]); msg[37] <= hexch(cap_got[19:16]);
          msg[38] <= hexch(cap_got[15:12]); msg[39] <= hexch(cap_got[11:8]);
          msg[40] <= hexch(cap_got[7:4]);   msg[41] <= hexch(cap_got[3:0]);
          msg[42] <= " ";
          msg[43] <= cap_pass ? "P" : "F";
          msg[44] <= cap_pass ? "A" : "A";
          msg[45] <= cap_pass ? "S" : "I";
          msg[46] <= cap_pass ? "S" : "L";
          msg[47] <= 8'h0A;
          msg_len  <= 7'd48;
          msg_next <= S_PACE;
          msg_busy <= 1'b1;
          msg_idx  <= 7'd0;
          state    <= S_SEND;
        end
        // 停顿（LED 闪烁）；PACE_MS=0 时一拍通过
        S_PACE: begin
          if ((PACE_CYC == 0) || (pace_cnt == PACE_CYC - 1)) begin
            pace_cnt <= 24'd0;
            if (idx + 5'd1 == N_VEC5) begin
              state <= S_SUMMARY;
            end else begin
              idx      <= idx + 5'd1;
              rom_addr <= idx + 5'd1;
              state    <= S_ISSUE;
            end
          end else begin
            pace_cnt <= pace_cnt + 24'd1;
          end
        end
        // 统计行："INT8 p/t  INT4 p/t  BNET p/t\n"（29B，每模式 ≤9 条）
        S_SUMMARY: begin
          msg[0]  <= "I"; msg[1]  <= "N"; msg[2]  <= "T"; msg[3]  <= "8";
          msg[4]  <= " "; msg[5]  <= 8'd48 + pas0; msg[6]  <= "/";
          msg[7]  <= 8'd48 + iss0; msg[8]  <= " "; msg[9]  <= " ";
          msg[10] <= "I"; msg[11] <= "N"; msg[12] <= "T"; msg[13] <= "4";
          msg[14] <= " "; msg[15] <= 8'd48 + pas1; msg[16] <= "/";
          msg[17] <= 8'd48 + iss1; msg[18] <= " "; msg[19] <= " ";
          msg[20] <= "B"; msg[21] <= "N"; msg[22] <= "E"; msg[23] <= "T";
          msg[24] <= " "; msg[25] <= 8'd48 + pas2; msg[26] <= "/";
          msg[27] <= 8'd48 + iss2; msg[28] <= 8'h0A;
          msg_len  <= 7'd29;
          msg_next <= S_FINAL;
          msg_busy <= 1'b1;
          msg_idx  <= 7'd0;
          state    <= S_SEND;
        end
        // 最终行："VDOT d1 d0 / t1 t0  OK|NG\n"（14B，与旧版/测试平台兼容）
        S_FINAL: begin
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
          msg_len  <= 7'd14;
          msg_next <= S_DONE;
          msg_busy <= 1'b1;
          msg_idx  <= 7'd0;
          state    <= S_SEND;
        end
        // 通用发送引擎：逐字节发 msg[0..msg_len-1]，完成后跳 msg_next
        S_SEND: begin
          if (!tx_busy && !tx_start) begin
            if (msg_idx == msg_len) begin
              msg_busy <= 1'b0;
              state    <= msg_next;
            end else begin
              tx_data  <= msg[msg_idx[5:0]];
              tx_start <= 1'b1;
              msg_idx  <= msg_idx + 7'd1;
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