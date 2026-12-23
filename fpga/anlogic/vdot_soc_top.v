//=============================================================================
// vdot_soc_top.v —— Phase B 顶层：迷你 RISC-V 核 + vdot + UART + LED
//                   （可视化升级版：逐条指令 trace 直播）
//
// 板卡：PotatoPie V4.3（EG4S20NG88），clk 10 MHz（P11），uart_tx P3，RGB 共阳。
// 程序：vdot_prog_rom.v（由 vdot_core_prog.S 汇编而来，62 字）
//
// 可视化（2026-12-23）：核每退休一条指令，顶层经 UART 打印一行
//   #NNN PC=<8hex> I=<8hex> <助记符> [xNN=写回值 | vN=低64位 | @地址 | taken/next | TX=字节]
// 每条间隔 PACE_MS（默认 30ms，整轮约 8s），蓝灯随每条闪烁，结束变白。
// 程序自身的 UART 输出（结果 hex + OK）经 64B FIFO 缓存，trace 全部结束后
// 原样打印 —— 最终输出与旧版完全一致（00000198 FFFFFFEC 00000003 / OK）。
//=============================================================================
`default_nettype none

module vdot_soc_top #(
    parameter integer DIV     = 87,           // CLK_HZ / BAUD
    parameter integer PACE_MS = 30,           // 每条指令间隔（0 = 全速，仿真用）
    parameter integer CLK_HZ  = 10000000
) (
    input  wire       clk,
    input  wire       reset_n,            // KEY1(P83)，低有效
    output wire       uart_tx,
    output wire [2:0] led_rgb,
    output wire       done
);

  localparam integer PACE_CYC = PACE_MS * (CLK_HZ / 1000);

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

  // ------------------------------------------------------------ 核
  wire        halted;
  wire [31:0] dbg_pc;
  wire        core_uart_start;
  wire [7:0]  core_uart_data;
  wire        tr_valid;
  wire [31:0] tr_pc, tr_ir;
  wire [4:0]  tr_tag;
  wire [2:0]  tr_kind;
  wire [4:0]  tr_rd;
  wire [31:0] tr_wb;
  wire [2:0]  tr_vd;
  wire [63:0] tr_vval;
  wire [31:0] tr_addr, tr_wdata;
  wire        tr_taken;

  // ------------------------------------------------------------ trace FSM 状态
  localparam [2:0] T_IDLE = 3'd0, T_SEND = 3'd1, T_PACE = 3'd2,
                   T_FLUSH = 3'd3, T_DONE = 3'd4;
  reg [2:0]  tst;
  wire       tr_busy = (tst == T_SEND) || (tst == T_PACE);

  // ------------------------------------------------------------ UART 发送寄存器
  reg        tr_start;
  reg  [7:0] tr_data;
  wire       uart_busy;

  // ------------------------------------------------------------ 程序输出 FIFO
  // 核的 MMIO UART 写进 FIFO（核只看 FIFO 满，不等真实 UART），
  // trace 结束后由 T_FLUSH 原样发出。
  reg [7:0] pfifo [0:63];
  reg [5:0] pf_wp, pf_rp;
  reg [6:0] pf_cnt;
  wire      pf_full = (pf_cnt == 7'd64);
  wire      pf_push = core_uart_start && !pf_full;
  wire      pf_pop  = (tst == T_FLUSH) && (pf_cnt != 7'd0) && !uart_busy && !tr_start;

  vdot_core u_core (
      .clk(clk), .reset(rst),
      .uart_start(core_uart_start), .uart_data(core_uart_data), .uart_busy(pf_full),
      .halted(halted), .dbg_pc(dbg_pc),
      .trace_stall(tr_busy),
      .tr_valid(tr_valid), .tr_pc(tr_pc), .tr_ir(tr_ir),
      .tr_tag(tr_tag), .tr_kind(tr_kind), .tr_rd(tr_rd), .tr_wb(tr_wb),
      .tr_vd(tr_vd), .tr_vval(tr_vval), .tr_addr(tr_addr),
      .tr_wdata(tr_wdata), .tr_taken(tr_taken)
  );

  // ------------------------------------------------------------ UART
  uart_tx #(.DIV(DIV)) u_tx (
      .clk(clk), .reset(rst), .data(tr_data), .start(tr_start),
      .tx(uart_tx), .busy(uart_busy)
  );

  // ------------------------------------------------------------ 行格式化
  function automatic [7:0] hx(input [3:0] n);
    begin
      hx = (n < 4'd10) ? (8'h30 + {4'b0, n}) : (8'h61 + {4'b0, n} - 8'd10);
    end
  endfunction

  function automatic [63:0] hex8(input [31:0] v);
    integer k;
    begin
      for (k = 0; k < 8; k = k + 1)
        hex8[8*(7-k) +: 8] = hx(v[4*(7-k) +: 4]);
    end
  endfunction

  function automatic [127:0] hex16(input [63:0] v);
    integer k;
    begin
      for (k = 0; k < 16; k = k + 1)
        hex16[8*(15-k) +: 8] = hx(v[4*(15-k) +: 4]);
    end
  endfunction

  function automatic [47:0] tagstr(input [4:0] t);
    begin
      case (t)
        5'd0:  tagstr = "LUI   ";
        5'd1:  tagstr = "AUIPC ";
        5'd2:  tagstr = "JAL   ";
        5'd3:  tagstr = "JALR  ";
        5'd4:  tagstr = "BRANCH";
        5'd5:  tagstr = "OP-IMM";
        5'd6:  tagstr = "OP    ";
        5'd7:  tagstr = "LOAD  ";
        5'd8:  tagstr = "STORE ";
        5'd9:  tagstr = "VLE8  ";
        5'd10: tagstr = "VSE8  ";
        5'd11: tagstr = "VDOT  ";
        5'd12: tagstr = "VDOT4 ";
        5'd13: tagstr = "VTDOT ";
        5'd14: tagstr = "HALT  ";
        default: tagstr = "UNK   ";
      endcase
    end
  endfunction

  reg [11:0] seq;                 // 已退休指令计数
  wire [11:0] seq_nxt = seq + 12'd1;

  // 固定前缀 34 字符：#NNN PC=xxxxxxxx I=xxxxxxxx TAG6
  wire [271:0] prefix = {
      8'h23, hx(seq_nxt[11:8]), hx(seq_nxt[7:4]), hx(seq_nxt[3:0]),
      " PC=", hex8(tr_pc), " I=", hex8(tr_ir), " ", tagstr(tr_tag)
  };

  // 附加段（最长 20 字符 + \n，装入 22 字节槽）
  reg [175:0] extra;
  reg [5:0]   exlen;
  always @(*) begin
    case (tr_kind)
      3'd1: begin  // " xNN=<8hex>"
        extra = {" x", hx({3'b0, tr_rd[4]}), hx(tr_rd[3:0]), "=",
                 hex8(tr_wb), 8'h0A, 64'b0};
        exlen = 6'd13;
      end
      3'd2: begin  // " vN=<16hex>"
        extra = {" v", hx({1'b0, tr_vd}), "=", hex16(tr_vval), 8'h0A, 8'b0};
        exlen = 6'd20;
      end
      3'd3: begin  // " vN @<8hex>"
        extra = {" v", hx({1'b0, tr_vd}), " @", hex8(tr_addr), 8'h0A, 64'b0};
        exlen = 6'd13;
      end
      3'd4: begin  // " taken" / " next"
        if (tr_taken) begin
          extra = {" taken", 8'h0A, 120'b0};
          exlen = 6'd6;
        end else begin
          extra = {" next", 8'h0A, 128'b0};
          exlen = 6'd5;
        end
      end
      3'd5: begin  // " @<8hex> =<8hex>"
        extra = {" @", hex8(tr_addr), " =", hex8(tr_wdata), 8'h0A, 8'b0};
        exlen = 6'd20;
      end
      3'd6: begin  // " TX=<2hex>"
        extra = {" TX=", hx(tr_wdata[7:4]), hx(tr_wdata[3:0]), 8'h0A, 120'b0};
        exlen = 6'd6;
      end
      default: begin
        extra = {8'h0A, 168'b0};
        exlen = 6'd0;
      end
    endcase
  end

  // ------------------------------------------------------------ 主 FSM
  reg [447:0] linebuf;        // 56 字节行缓冲（并行装载，串行移出）
  reg [5:0]   linelen, linepos;
  reg [31:0]  pace_cnt;

  always @(posedge clk) begin
    if (rst) begin
      tst      <= T_IDLE;
      seq      <= 12'd0;
      linebuf  <= 448'd0;
      linelen  <= 6'd0;
      linepos  <= 6'd0;
      pace_cnt <= 32'd0;
      tr_start <= 1'b0;
      tr_data  <= 8'd0;
      pf_wp    <= 6'd0;
      pf_rp    <= 6'd0;
      pf_cnt   <= 7'd0;
    end else begin
      tr_start <= 1'b0;

      // FIFO 计数（push 与 pop 不会同拍：pop 仅在 halted 后）
      case ({pf_push, pf_pop})
        2'b10:   pf_cnt <= pf_cnt + 7'd1;
        2'b01:   pf_cnt <= pf_cnt - 7'd1;
        default: ;
      endcase
      if (pf_push) begin
        pfifo[pf_wp] <= core_uart_data;
        pf_wp <= pf_wp + 6'd1;
      end
      if (pf_pop) pf_rp <= pf_rp + 6'd1;

      case (tst)
        // ------------------------------------------------ 等指令退休
        T_IDLE: begin
          if (tr_valid) begin
            seq     <= seq_nxt;
            linebuf <= {prefix, extra};
            linelen <= 6'd34 + exlen + 6'd1;
            linepos <= 6'd0;
            tst     <= T_SEND;
          end
        end
        // ------------------------------------------------ 逐字符发送
        T_SEND: begin
          if (!uart_busy && !tr_start) begin
            tr_data  <= linebuf[447:440];
            tr_start <= 1'b1;
            linebuf  <= {linebuf[439:0], 8'h00};
            if (linepos == linelen - 6'd1) begin
              pace_cnt <= 32'd0;
              tst      <= T_PACE;
            end else begin
              linepos <= linepos + 6'd1;
            end
          end
        end
        // ------------------------------------------------ 节奏间隔
        T_PACE: begin
          if ((PACE_MS == 0) || (pace_cnt == PACE_CYC - 1)) begin
            tst <= halted ? T_FLUSH : T_IDLE;
          end else begin
            pace_cnt <= pace_cnt + 32'd1;
          end
        end
        // ------------------------------------------------ 发程序输出
        T_FLUSH: begin
          if (pf_cnt == 7'd0) begin
            tst <= T_DONE;
          end else if (!uart_busy && !tr_start) begin
            tr_data  <= pfifo[pf_rp];
            tr_start <= 1'b1;
          end
        end
        // ------------------------------------------------ 完成
        T_DONE: tst <= T_DONE;
        default: tst <= T_IDLE;
      endcase
    end
  end

  assign done = (tst == T_DONE);
  // 蓝灯随每条指令闪烁（发送时亮、间隔时灭），完成变白；共阳低电平点亮
  wire [2:0] led_on = (tst == T_DONE) ? 3'b111 :
                      (tst == T_SEND) ? 3'b001 : 3'b000;
  assign led_rgb = ~led_on;
endmodule
`default_nettype wire