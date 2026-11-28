//=============================================================================
// tpu_axi_slave_pl.sv -- 带 AR outstanding/读延迟的 AXI4 从机内存模型
//
// 仅供 tpu_mem_if 验证：读通道可缓存 OS 个 AR 请求，首个数据前插入 LAT 拍
// 延迟，按入队顺序返回；写通道单突发串行（AW→W→B）。越界/非对齐返回 SLVERR。
//=============================================================================
/* verilator lint_off UNUSEDSIGNAL */
module tpu_axi_slave_pl #(
  parameter int LINES = 1024,
  parameter int OS    = 8,     // AR 队列深度（2 的幂）
  parameter int LAT   = 4      // 首个读数据前延迟拍数
) (
  input  logic          clk,
  input  logic          rst_n,

  input  logic [31:0]   s_araddr,
  input  logic [7:0]    s_arlen,
  input  logic          s_arvalid,
  output logic          s_arready,
  output logic [511:0]  s_rdata,
  output logic [1:0]    s_rresp,
  output logic          s_rlast,
  output logic          s_rvalid,
  input  logic          s_rready,

  input  logic [31:0]   s_awaddr,
  input  logic [7:0]    s_awlen,
  input  logic          s_awvalid,
  output logic          s_awready,
  input  logic [511:0]  s_wdata,
  input  logic [63:0]   s_wstrb,
  input  logic          s_wlast,
  input  logic          s_wvalid,
  output logic          s_wready,
  output logic [1:0]    s_bresp,
  output logic          s_bvalid,
  input  logic          s_bready,

  input  logic          bb_we,
  input  logic [15:0]   bb_line,
  input  logic [511:0]  bb_wdata,
  output logic [511:0]  bb_rdata
);

  localparam logic [1:0] OKAY   = 2'b00;
  localparam logic [1:0] SLVERR = 2'b10;

  localparam int IDX_W = $clog2(OS);
  localparam int PTR_W = IDX_W + 1;
  localparam int LINE_W = (LINES <= 1) ? 1 : $clog2(LINES);

  logic [511:0] mem [LINES];

  // ---------------------------------------------------------------- 读队列
  logic [31:0]      q_addr [OS];
  logic [7:0]       q_len  [OS];
  logic [PTR_W-1:0] q_wr, q_rd;
  logic [PTR_W-1:0] q_pending;

  assign q_pending = q_wr - q_rd;
  assign s_arready = (q_pending != PTR_W'(OS));

  logic        r_busy;
  logic [31:0] r_addr;
  logic [7:0]  r_len;
  logic [7:0]  r_idx;
  logic [7:0]  r_delay;

  logic r_ok;
  assign r_ok = (r_addr[5:0] == 6'd0) && ((r_addr >> 6) < 32'(LINES));

  assign s_rvalid = r_busy && (r_delay == 8'd0);
  assign s_rdata  = r_ok ? mem[r_addr[LINE_W+5:6]] : 512'd0;
  assign s_rresp  = r_ok ? OKAY : SLVERR;
  assign s_rlast  = s_rvalid && (r_idx == r_len);

  // ---------------------------------------------------------------- 写通道
  typedef enum logic { W_IDLE, W_RESP } wst_t;
  wst_t        ws;
  logic [31:0] waddr_r;
  logic [1:0]  bresp_r;
  logic        aw_have;

  logic w_ok;
  assign w_ok = (waddr_r[5:0] == 6'd0) && ((waddr_r >> 6) < 32'(LINES));

  assign s_awready = (ws == W_IDLE) && !aw_have;
  assign s_wready  = (ws == W_IDLE) && aw_have;
  assign s_bvalid  = (ws == W_RESP);
  assign s_bresp   = bresp_r;

  assign bb_rdata  = mem[bb_line[LINE_W-1:0]];

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      q_wr    <= '0;
      q_rd    <= '0;
      r_busy  <= 1'b0;
      r_addr  <= 32'd0;
      r_len   <= 8'd0;
      r_idx   <= 8'd0;
      r_delay <= 8'd0;
      ws      <= W_IDLE;
      waddr_r <= 32'd0;
      bresp_r <= OKAY;
      aw_have <= 1'b0;
    end else begin
      if (bb_we)
        mem[bb_line[LINE_W-1:0]] <= bb_wdata;

      // ------------------------------------------------------------ 读通道
      if (!r_busy) begin
        if (q_pending != '0) begin
          r_busy  <= 1'b1;
          r_addr  <= q_addr[q_rd[IDX_W-1:0]];
          r_len   <= q_len [q_rd[IDX_W-1:0]];
          r_idx   <= 8'd0;
          r_delay <= 8'(LAT);
        end
      end else if (r_delay != 8'd0) begin
        r_delay <= r_delay - 8'd1;
      end else if (s_rvalid && s_rready) begin
        if (r_idx == r_len) begin
          r_busy <= 1'b0;
          q_rd   <= q_rd + PTR_W'(1);
        end else begin
          r_idx  <= r_idx + 8'd1;
          r_addr <= r_addr + 32'd64;
        end
      end

      // AR 入队
      if (s_arvalid && s_arready) begin
        q_addr[q_wr[IDX_W-1:0]] <= s_araddr;
        q_len [q_wr[IDX_W-1:0]] <= s_arlen;
        q_wr <= q_wr + PTR_W'(1);
      end

      // ------------------------------------------------------------ 写通道
      case (ws)
        W_IDLE: begin
          if (s_awvalid && s_awready) begin
            aw_have <= 1'b1;
            waddr_r <= s_awaddr;
            bresp_r <= OKAY;
          end
          if (s_wvalid && s_wready) begin
            if (w_ok) begin
              for (int b = 0; b < 64; b++)
                if (s_wstrb[b]) mem[waddr_r[LINE_W+5:6]][b*8 +: 8] <= s_wdata[b*8 +: 8];
            end else begin
              bresp_r <= SLVERR;
            end
            waddr_r <= waddr_r + 32'd64;
            if (s_wlast) begin
              aw_have <= 1'b0;
              ws      <= W_RESP;
            end
          end
        end
        W_RESP: begin
          if (s_bready) ws <= W_IDLE;
        end
        default: ws <= W_IDLE;
      endcase
    end
  end

endmodule
/* verilator lint_on UNUSEDSIGNAL */
