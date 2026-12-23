//=============================================================================
// vdot_mlp_top.v —— Phase C：小模型 MLP 推理（vdot 指令驱动，安路 FPGA）
//
// 模型（int8，2 层）：
//   x[64] --W1[16][64]--> acc[16] --(>>7, ReLU, clamp127)--> h[16]
//         --W2[8][16]--> y[8]（int32 输出）
//
// 硬件流程：
//   1. 读 ROM 的 x（4 字）与期望 y（2 字）到寄存器
//   2. 层 1：16 行 × 8 次 vdot.vv（每行 64 个 int8 = 8 个 8 元素点积）
//      → 累加 → h_i = clamp(acc >>> 7, 0, 127) → 打包进 h_vec
//   3. 层 2：8 行 × 2 次 vdot.vv（16 个 int8）
//   4. 与 ROM 中的期望 y 比较（完整 32 位），打印 "MLP <8×8hex>\n"
//   5. RGB：蓝=运行，白=全对，红=有错；done 拉高
//
// 与 vdotlang 的 gemv_i8 数值契约一致：int8×int8 精确整数累加（int32）。
//=============================================================================
`default_nettype none

module vdot_mlp_top #(
    parameter integer DIV = 87            // CLK_HZ / BAUD（10MHz -> 87）
) (
    input  wire       clk,
    input  wire       reset_n,            // KEY1(P83)，低有效
    output wire       uart_tx,
    output wire [2:0] led_rgb,            // 共阳：低电平点亮
    output wire       done
);

  // ------------------------------------------------------ 上电自动复位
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

  // ------------------------------------------------------------ ROM
  wire [6:0]   rom_addr;
  wire [127:0] rom_data;

  mlp_rom u_rom (.addr(rom_addr), .data(rom_data));

  // ------------------------------------------------------------ FSM 状态
  localparam [2:0] S_IDLE  = 3'd0,
                   S_LOAD  = 3'd1,   // 读 x（4 字）+ 期望 y（2 字）
                   S_ISSUE = 3'd2,
                   S_WAIT  = 3'd3,
                   S_PRINT = 3'd4,
                   S_DONE  = 3'd5;

  reg [2:0]  state;
  reg [3:0]  row;        // 0..15（层1）/ 0..7（层2）
  reg [2:0]  kk;         // 0..7（层1）/ 0..1（层2）
  reg        layer;      // 0 = 层1, 1 = 层2
  reg [1:0]  wait_cnt;
  reg [2:0]  load_cnt;

  reg [127:0] x_words [0:3];
  reg [127:0] h_vec;
  reg [31:0]  y_reg [0:7];
  reg [31:0]  exp_y [0:7];
  reg [31:0]  acc;

  // ------------------------------------------------------------ 地址/操作数
  // S_LOAD：0..3 -> x 字，4 -> exp y[0..3]，5 -> exp y[4..7]
  wire [6:0] addr_load = (load_cnt < 3'd4) ? {5'b0, load_cnt[1:0]} :
                         (load_cnt == 3'd4) ? 7'd76 : 7'd77;
  // S_ISSUE：层1 读 W1（4 + row*4 + word），层2 读 W2（68 + row）
  wire [6:0] addr_w1   = 7'd4 + {row, 2'b00} + {5'b0, kk[2:1]};
  wire [6:0] addr_w2   = 7'd68 + {3'b0, row};

  assign rom_addr = (state == S_LOAD)  ? addr_load :
                    (state == S_ISSUE) ? (layer ? addr_w2 : addr_w1) : 7'd0;

  wire [127:0] x_word = x_words[kk[2:1]];
  wire         hi     = kk[0];          // 0 = 低 8 字节, 1 = 高 8 字节
  wire [127:0] vs1    = layer ? (hi ? {64'd0, h_vec[127:64]}   : {64'd0, h_vec[63:0]})
                              : (hi ? {64'd0, x_word[127:64]}  : {64'd0, x_word[63:0]});
  wire [127:0] vs2    = hi ? {64'd0, rom_data[127:64]} : {64'd0, rom_data[63:0]};

  wire         in_valid = (state == S_ISSUE);

  // ------------------------------------------------------------ DUT
  wire [127:0] out_vd;
  wire         out_valid, out_illegal, out_dirty;

  VDot u_dut (
      .clk(clk), .reset(rst),
      .in_valid(in_valid), .in_vs1(vs1), .in_vs2(vs2),
      .in_vl_zero(1'b0), .in_vm(1'b1), .in_sew(3'd0), .in_lmul(3'd0),
      .in_mode(2'd0),                       // INT8（vdot.vv）
      .out_vd(out_vd), .out_valid(out_valid),
      .out_illegal(out_illegal), .out_dirty(out_dirty)
  );

  // ------------------------------------------------------------ 累加/量化
  wire [31:0] acc_now = acc + out_vd[31:0];
  // 注意：>>> 只有在左操作数是 signed 时才是算术右移；acc_now 是 unsigned，
  // 所以必须先 $signed() 再移位（否则负数会被当成大正数 → clamp 到 127）。
  wire signed [31:0] acc_s  = $signed(acc_now);
  wire signed [31:0] sh_now = acc_s >>> 7;
  wire [7:0]  h_byte  = (sh_now < 0)         ? 8'd0 :
                        (sh_now > 32'sd127)  ? 8'd127 : sh_now[7:0];

  // ------------------------------------------------------------ 期望值比较
  wire all_ok = (y_reg[0] == exp_y[0]) && (y_reg[1] == exp_y[1]) &&
                (y_reg[2] == exp_y[2]) && (y_reg[3] == exp_y[3]) &&
                (y_reg[4] == exp_y[4]) && (y_reg[5] == exp_y[5]) &&
                (y_reg[6] == exp_y[6]) && (y_reg[7] == exp_y[7]);

  // ------------------------------------------------------------ 打印
  reg  [2:0] grp;        // 0..7（y 下标）
  reg  [3:0] sub;        // 0..8（8 个 hex 位 + 分隔符）
  reg  [2:0] pfx;        // 0..3（"MLP "）
  reg        prt_data;   // 0 = 前缀, 1 = 数据

  wire [31:0] cur_y = y_reg[grp];
  wire [3:0]  nib   = cur_y[4 * (3'd7 - sub[2:0]) +: 4];
  wire [7:0]  hexc  = (nib < 4'd10) ? (8'h30 + {4'b0, nib}) : (8'h41 + {4'b0, nib} - 8'd10);
  wire [7:0]  pfx_c = (pfx == 3'd0) ? 8'h4D :   // 'M'
                      (pfx == 3'd1) ? 8'h4C :   // 'L'
                      (pfx == 3'd2) ? 8'h50 :   // 'P'
                                      8'h20;    // ' '
  wire [7:0]  data_c = (sub < 4'd8) ? hexc : ((grp == 3'd7) ? 8'h0A : 8'h20);

  // ------------------------------------------------------------ UART
  wire       tx_busy;
  reg  [7:0] tx_data;
  reg        tx_start;

  uart_tx #(.DIV(DIV)) u_uart (
      .clk(clk), .reset(rst), .data(tx_data), .start(tx_start),
      .tx(uart_tx), .busy(tx_busy)
  );

  assign done = (state == S_DONE);
  wire [2:0] led_on = (state == S_DONE) ? (all_ok ? 3'b111 : 3'b100) : 3'b001;
  assign led_rgb = ~led_on;                 // 共阳，低电平点亮

  integer i;
  always @(posedge clk) begin
    if (rst) begin
      state    <= S_IDLE;
      row      <= 4'd0;
      kk       <= 3'd0;
      layer    <= 1'b0;
      wait_cnt <= 2'd0;
      load_cnt <= 3'd0;
      acc      <= 32'd0;
      h_vec    <= 128'd0;
      grp      <= 3'd0;
      sub      <= 4'd0;
      pfx      <= 3'd0;
      prt_data <= 1'b0;
      tx_start <= 1'b0;
      tx_data  <= 8'd0;
      for (i = 0; i < 4; i = i + 1) x_words[i] <= 128'd0;
      for (i = 0; i < 8; i = i + 1) begin
        y_reg[i] <= 32'd0;
        exp_y[i] <= 32'd0;
      end
    end else begin
      tx_start <= 1'b0;
      case (state)
        // ------------------------------------------------------ 读 x / 期望 y
        S_IDLE: begin
          load_cnt <= 3'd0;
          row      <= 4'd0;
          kk       <= 3'd0;
          layer    <= 1'b0;
          acc      <= 32'd0;
          state    <= S_LOAD;
        end
        S_LOAD: begin
          if (load_cnt < 3'd4) x_words[load_cnt[1:0]] <= rom_data;
          else if (load_cnt == 3'd4) begin
            exp_y[0] <= rom_data[31:0];
            exp_y[1] <= rom_data[63:32];
            exp_y[2] <= rom_data[95:64];
            exp_y[3] <= rom_data[127:96];
          end else begin
            exp_y[4] <= rom_data[31:0];
            exp_y[5] <= rom_data[63:32];
            exp_y[6] <= rom_data[95:64];
            exp_y[7] <= rom_data[127:96];
          end
          if (load_cnt == 3'd5) begin
            load_cnt <= 3'd0;
            state    <= S_ISSUE;
          end else begin
            load_cnt <= load_cnt + 3'd1;
          end
        end
        // ------------------------------------------------------ 发一条 vdot
        S_ISSUE: begin
          wait_cnt <= 2'd0;
          state    <= S_WAIT;
        end
        // ------------------------------------------------------ 等 3 拍取结果
        S_WAIT: begin
          if (wait_cnt == 2'd2) begin
            if (!layer) begin
              // 层 1：kk 0..7
              if (kk == 3'd7) begin
                h_vec[row[3:0] * 8 +: 8] <= h_byte;
                acc <= 32'd0;
                kk  <= 3'd0;
                if (row == 4'd15) begin
                  row   <= 4'd0;
                  layer <= 1'b1;
                end else begin
                  row <= row + 4'd1;
                end
                state <= S_ISSUE;
              end else begin
                kk    <= kk + 3'd1;
                acc   <= acc_now;
                state <= S_ISSUE;
              end
            end else begin
              // 层 2：kk 0..1
              if (kk == 3'd1) begin
                y_reg[row[2:0]] <= acc_now;
                acc <= 32'd0;
                kk  <= 3'd0;
                if (row == 4'd7) begin
                  prt_data <= 1'b0;
                  pfx      <= 3'd0;
                  grp      <= 3'd0;
                  sub      <= 4'd0;
                  state    <= S_PRINT;
                end else begin
                  row   <= row + 4'd1;
                  state <= S_ISSUE;
                end
              end else begin
                kk    <= kk + 3'd1;
                acc   <= acc_now;
                state <= S_ISSUE;
              end
            end
          end else begin
            wait_cnt <= wait_cnt + 2'd1;
          end
        end
        // ------------------------------------------------------ 打印一行
        S_PRINT: begin
          if (!tx_busy && !tx_start) begin
            tx_start <= 1'b1;
            tx_data  <= prt_data ? data_c : pfx_c;
            if (!prt_data) begin
              if (pfx == 3'd3) begin
                prt_data <= 1'b1;
                pfx      <= 3'd0;
                grp      <= 3'd0;
                sub      <= 4'd0;
              end else begin
                pfx <= pfx + 3'd1;
              end
            end else begin
              if (sub == 4'd8) begin
                sub <= 4'd0;
                if (grp == 3'd7) begin
                  state <= S_DONE;
                end else begin
                  grp <= grp + 3'd1;
                end
              end else begin
                sub <= sub + 4'd1;
              end
            end
          end
        end
        S_DONE: state <= S_DONE;
        default: state <= S_IDLE;
      endcase
    end
  end
endmodule
`default_nettype wire
