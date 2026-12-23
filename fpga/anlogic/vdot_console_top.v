//=============================================================================
// vdot_console_top.v —— Phase A+：交互式串口调试控制台（在终端里调 vdot 指令）
//
// 为什么需要它：Phase A 的 vdot_anlogic_top 是**固定 24 条向量的自检**，
// UART 只发不收、没有指令译码器 —— 终端里只能看输出，不能“执行 vdot”。
// 这个顶层加上 UART RX + 命令行解析，让你在串口终端里直接喂向量、看结果。
//
// 协议（ASCII，行结束 \n，回车 \r 忽略）：
//   V <m> <vs1:32hex> <vs2:32hex>   执行一条 vdot 指令（m = 0 vdot.vv / 1 vdot4x2.vv / 2 vtdot.vv）
//   H                              帮助
//   响应：R <vd:32hex> OK|IL         IL = 非法配置（out_illegal）
//
// 例（vdot.vv，x=1..8, w=8..1 → 0x78）：
//   V 0 00000000000000000807060504030201 00000000000000000102030405060708
//   -> R 00000000000000000000000000000078 OK
//
// 板级：clk 10 MHz（P11），uart_rx = P2（CH340 TX），uart_tx = P3，RGB 共阳（P67/P68/P8）。
//=============================================================================
`default_nettype none

module vdot_console_top #(
    parameter integer DIV = 87            // CLK_HZ / BAUD
) (
    input  wire       clk,
    input  wire       reset_n,            // KEY1(P83)，低有效
    input  wire       uart_rx,            // CH340 TX -> P2
    output wire       uart_tx,            // P3
    output wire [2:0] led_rgb,            // 共阳：低电平点亮
    output wire       done                // 恒 1（本顶层常驻）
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

  // ------------------------------------------------------------ UART RX
  wire [7:0] rx_data;
  wire       rx_valid;

  uart_rx #(.DIV(DIV)) u_rx (
      .clk(clk), .reset(rst), .rx(uart_rx), .data(rx_data), .valid(rx_valid)
  );

  // ------------------------------------------------------------ 行缓冲
  reg [7:0] line [0:95];
  reg [6:0] llen;
  reg [6:0] plen;        // 解析时的行长（llen 会在收 \n 时清 0）
  reg       parse_start;

  // ------------------------------------------------------------ 解析/执行
  localparam [2:0] P_IDLE = 3'd0, P_CMD = 3'd1, P_MODE = 3'd2, P_VS1 = 3'd3,
                   P_VS2  = 3'd4, P_RUN = 3'd5, P_WAIT = 3'd6, P_RSP = 3'd7;

  reg [2:0]   pst;
  reg [6:0]   idx;
  reg [5:0]   hc;
  reg [1:0]   mode_r;
  reg [127:0] vs1_r, vs2_r, vd_r;
  reg         stat_il;
  reg [1:0]   wait_cnt;
  reg [5:0]   si;            // 响应字符下标
  reg         is_help;       // 当前响应是帮助文本
  reg [7:0]   err_r;         // 错误码（'?'）

  function automatic [3:0] hexval(input [7:0] c);
    begin
      if (c >= 8'h30 && c <= 8'h39)      hexval = c - 8'h30;
      else if (c >= 8'h41 && c <= 8'h46) hexval = c - 8'h41 + 4'd10;
      else if (c >= 8'h61 && c <= 8'h66) hexval = c - 8'h61 + 4'd10;
      else                               hexval = 4'd0;
    end
  endfunction

  function automatic ishex(input [7:0] c);
    begin
      ishex = (c >= 8'h30 && c <= 8'h39) ||
              (c >= 8'h41 && c <= 8'h46) ||
              (c >= 8'h61 && c <= 8'h66);
    end
  endfunction

  function automatic [7:0] hexch(input [3:0] n);
    begin
      hexch = (n < 4'd10) ? (8'h30 + {4'b0, n}) : (8'h41 + {4'b0, n} - 8'd10);
    end
  endfunction

  // 帮助文本（33 字符，换行单独补）
  function automatic [7:0] helpch(input [5:0] k);
    begin
      case (k)
        6'd0: helpch = "V"; 6'd1: helpch = " ";
        6'd2: helpch = "m"; 6'd3: helpch = " ";
        6'd4: helpch = "<"; 6'd5: helpch = "v"; 6'd6: helpch = "s";
        6'd7: helpch = "1"; 6'd8: helpch = ":"; 6'd9: helpch = "3";
        6'd10: helpch = "2"; 6'd11: helpch = "h"; 6'd12: helpch = "e";
        6'd13: helpch = "x"; 6'd14: helpch = ">"; 6'd15: helpch = " ";
        6'd16: helpch = "<"; 6'd17: helpch = "v"; 6'd18: helpch = "s";
        6'd19: helpch = "2"; 6'd20: helpch = ":"; 6'd21: helpch = "3";
        6'd22: helpch = "2"; 6'd23: helpch = "h"; 6'd24: helpch = "e";
        6'd25: helpch = "x"; 6'd26: helpch = ">"; 6'd27: helpch = " ";
        6'd28: helpch = "|"; 6'd29: helpch = " ";
        6'd30: helpch = "H"; 6'd31: helpch = " ";
        default: helpch = " ";
      endcase
    end
  endfunction

  // ------------------------------------------------------------ DUT
  wire         in_valid = (pst == P_RUN);
  wire [127:0] out_vd;
  wire         out_valid, out_illegal, out_dirty;

  VDot u_dut (
      .clk(clk), .reset(rst),
      .in_valid(in_valid), .in_vs1(vs1_r), .in_vs2(vs2_r),
      .in_vl_zero(1'b0), .in_vm(1'b1), .in_sew(3'd0), .in_lmul(3'd0),
      .in_mode(mode_r),
      .out_vd(out_vd), .out_valid(out_valid),
      .out_illegal(out_illegal), .out_dirty(out_dirty)
  );

  // ------------------------------------------------------------ UART TX
  wire       tx_busy;
  reg  [7:0] tx_data;
  reg        tx_start;

  uart_tx #(.DIV(DIV)) u_tx (
      .clk(clk), .reset(rst), .data(tx_data), .start(tx_start),
      .tx(uart_tx), .busy(tx_busy)
  );

  assign done = 1'b1;
  wire [2:0] led_on = (pst == P_RSP) ? (stat_il ? 3'b100 : 3'b111) : 3'b001;
  assign led_rgb = ~led_on;               // 共阳，低电平点亮

  // 响应字符（is_help 时是帮助文本）
  wire [7:0] rsp_c = (si == 6'd0) ? 8'h52 :                       // 'R'
                     (si == 6'd1) ? 8'h20 :                       // ' '
                     (si < 6'd34) ? hexch(vd_r[4*(5'd31 - (si[5:0] - 6'd2)) +: 4]) :
                     (si == 6'd34) ? 8'h20 :
                     (si == 6'd35) ? (stat_il ? 8'h49 : 8'h4F) :  // 'I' / 'O'
                     (si == 6'd36) ? (stat_il ? 8'h4C : 8'h4B) :  // 'L' / 'K'
                                     8'h0A;

  integer j;
  always @(posedge clk) begin
    if (rst) begin
      llen        <= 7'd0;
      plen        <= 7'd0;
      parse_start <= 1'b0;
      pst         <= P_IDLE;
      idx         <= 7'd0;
      hc          <= 6'd0;
      mode_r      <= 2'd0;
      vs1_r       <= 128'd0;
      vs2_r       <= 128'd0;
      vd_r        <= 128'd0;
      stat_il     <= 1'b0;
      wait_cnt    <= 2'd0;
      si          <= 6'd0;
      is_help     <= 1'b0;
      tx_start    <= 1'b0;
      tx_data     <= 8'd0;
      for (j = 0; j < 96; j = j + 1) line[j] <= 8'd0;
    end else begin
      tx_start <= 1'b0;

      // ---- 收字符
      if (rx_valid) begin
        if (rx_data == 8'h0A) begin
          if (llen != 7'd0) begin parse_start <= 1'b1; plen <= llen; end
          llen <= 7'd0;
        end else if (rx_data != 8'h0D) begin
          if (llen < 7'd95) line[llen] <= rx_data;
          llen <= llen + 7'd1;
        end
      end

      case (pst)
        // -------------------------------------------------- 空闲
        P_IDLE: begin
          if (parse_start) begin
            parse_start <= 1'b0;
            idx <= 7'd0;
            pst <= P_CMD;
          end
        end
        // -------------------------------------------------- 命令字
        P_CMD: begin
          if (idx >= plen) begin
            err_r <= 8'h3F; pst <= P_RSP; is_help <= 1'b0; si <= 6'd0; stat_il <= 1'b1; vd_r <= 128'd0;
          end else if (line[idx] == 8'h20) begin
            idx <= idx + 7'd1;
          end else if (line[idx] == "V") begin
            idx <= idx + 7'd1; pst <= P_MODE;
          end else if (line[idx] == "H") begin
            is_help <= 1'b1; si <= 6'd0; pst <= P_RSP; stat_il <= 1'b0;
          end else begin
            err_r <= 8'h3F; pst <= P_RSP; is_help <= 1'b0; si <= 6'd0; stat_il <= 1'b1; vd_r <= 128'd0;
          end
        end
        // -------------------------------------------------- 模式
        P_MODE: begin
          if (idx >= plen) begin
            err_r <= 8'h3F; pst <= P_RSP; is_help <= 1'b0; si <= 6'd0; stat_il <= 1'b1; vd_r <= 128'd0;
          end else if (line[idx] == 8'h20) begin
            idx <= idx + 7'd1;
          end else if (line[idx] >= "0" && line[idx] <= "2") begin
            mode_r <= line[idx] - 8'h30;
            idx <= idx + 7'd1; hc <= 6'd0; pst <= P_VS1;
          end else begin
            err_r <= 8'h3F; pst <= P_RSP; is_help <= 1'b0; si <= 6'd0; stat_il <= 1'b1; vd_r <= 128'd0;
          end
        end
        // -------------------------------------------------- vs1（32 hex）
        P_VS1: begin
          if (idx >= plen) begin
            err_r <= 8'h3F; pst <= P_RSP; is_help <= 1'b0; si <= 6'd0; stat_il <= 1'b1; vd_r <= 128'd0;
          end else if (line[idx] == 8'h20) begin
            idx <= idx + 7'd1;
          end else if (ishex(line[idx])) begin
            vs1_r <= {vs1_r[123:0], hexval(line[idx])};
            idx <= idx + 7'd1;
            if (hc == 6'd31) begin hc <= 6'd0; pst <= P_VS2; end
            else hc <= hc + 6'd1;
          end else begin
            err_r <= 8'h3F; pst <= P_RSP; is_help <= 1'b0; si <= 6'd0; stat_il <= 1'b1; vd_r <= 128'd0;
          end
        end
        // -------------------------------------------------- vs2（32 hex）
        P_VS2: begin
          if (idx >= plen) begin
            err_r <= 8'h3F; pst <= P_RSP; is_help <= 1'b0; si <= 6'd0; stat_il <= 1'b1; vd_r <= 128'd0;
          end else if (line[idx] == 8'h20) begin
            idx <= idx + 7'd1;
          end else if (ishex(line[idx])) begin
            vs2_r <= {vs2_r[123:0], hexval(line[idx])};
            idx <= idx + 7'd1;
            if (hc == 6'd31) begin hc <= 6'd0; pst <= P_RUN; end
            else hc <= hc + 6'd1;
          end else begin
            err_r <= 8'h3F; pst <= P_RSP; is_help <= 1'b0; si <= 6'd0; stat_il <= 1'b1; vd_r <= 128'd0;
          end
        end
        // -------------------------------------------------- 发 vdot
        P_RUN: begin
          wait_cnt <= 2'd0;
          pst <= P_WAIT;
        end
        // -------------------------------------------------- 等 3 拍取结果
        P_WAIT: begin
          if (wait_cnt == 2'd2) begin
            vd_r    <= out_vd;
            stat_il <= out_illegal;
            si      <= 6'd0;
            is_help <= 1'b0;
            pst     <= P_RSP;
          end else begin
            wait_cnt <= wait_cnt + 2'd1;
          end
        end
        // -------------------------------------------------- 发响应
        P_RSP: begin
          if (!tx_busy && !tx_start) begin
            if (is_help) begin
              if (si == 6'd33) begin
                tx_data  <= 8'h0A;
                tx_start <= 1'b1;
                pst      <= P_IDLE;
              end else begin
                tx_data  <= helpch(si);
                tx_start <= 1'b1;
                si       <= si + 6'd1;
              end
            end else begin
              tx_data  <= (si == 6'd0) ? (stat_il && err_r == 8'h3F && vd_r == 128'd0 ? 8'h45 : rsp_c) : rsp_c;
              tx_start <= 1'b1;
              if (si == 6'd37) pst <= P_IDLE;
              else si <= si + 6'd1;
            end
          end
        end
        default: pst <= P_IDLE;
      endcase
    end
  end
endmodule
`default_nettype wire
