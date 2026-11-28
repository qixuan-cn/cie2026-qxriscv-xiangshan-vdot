//=============================================================================
// tpu_axi_slave.sv -- 行为级 AXI4 从机内存模型（512-bit，支持突发）
//
// 仅供仿真：按 64 B 行存储，支持 ARLEN/AWLEN 突发（最多 256 拍）、
// 越界/非对齐返回 SLVERR、后门按行写入/读出。
//=============================================================================
/* verilator lint_off UNUSEDSIGNAL */
module tpu_axi_slave #(
  parameter int LINES = 1024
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
  input  logic [9:0]    bb_line,
  input  logic [511:0]  bb_wdata,
  output logic [511:0]  bb_rdata
);

  localparam logic [1:0] OKAY   = 2'b00;
  localparam logic [1:0] SLVERR = 2'b10;

  typedef enum logic { R_IDLE, R_RESP } rst_t;
  typedef enum logic { W_IDLE, W_RESP } wst_t;

  logic [511:0] mem [LINES];

  rst_t       rs;
  wst_t       ws;
  logic [31:0] raddr_r, waddr_r;
  logic [8:0]  rlen_r;              // 本次读突发的最后一拍索引（= ARLEN）
  logic [8:0]  rcnt_r;              // 已传输读拍索引
  logic [1:0]  bresp_r;
  logic        aw_have;

  // 地址合法性：64 B 对齐且行号在范围内
  logic r_ok, w_ok;
  assign r_ok = (raddr_r[5:0] == 6'd0) && ((raddr_r >> 6) < 32'(LINES));
  assign w_ok = (waddr_r[5:0] == 6'd0) && ((waddr_r >> 6) < 32'(LINES));

  assign s_arready = (rs == R_IDLE);
  assign s_rvalid  = (rs == R_RESP);
  assign s_rdata   = (r_ok) ? mem[raddr_r[15:6]] : 512'd0;
  assign s_rresp   = r_ok ? OKAY : SLVERR;
  assign s_rlast   = (rs == R_RESP) && (rcnt_r == rlen_r);

  assign s_awready = (ws == W_IDLE) && !aw_have;
  assign s_wready  = (ws == W_IDLE) && aw_have;
  assign s_bvalid  = (ws == W_RESP);
  assign s_bresp   = bresp_r;

  assign bb_rdata  = mem[bb_line];

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rs      <= R_IDLE;
      ws      <= W_IDLE;
      raddr_r <= 32'd0;
      waddr_r <= 32'd0;
      rlen_r  <= 9'd0;
      rcnt_r  <= 9'd0;
      bresp_r <= OKAY;
      aw_have <= 1'b0;
    end else begin
      if (bb_we)
        mem[bb_line] <= bb_wdata;

      // ------------------------------------------------------------ 读通道
      case (rs)
        R_IDLE: begin
          if (s_arvalid && s_arready) begin
            raddr_r <= s_araddr;
            rlen_r  <= {1'b0, s_arlen};
            rcnt_r  <= 9'd0;
            rs      <= R_RESP;
          end
        end
        R_RESP: begin
          if (s_rready) begin
            if (rcnt_r == rlen_r) begin
              rs <= R_IDLE;
            end else begin
              rcnt_r  <= rcnt_r + 9'd1;
              raddr_r <= raddr_r + 32'd64;
            end
          end
        end
        default: rs <= R_IDLE;
      endcase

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
                if (s_wstrb[b]) mem[waddr_r[15:6]][b*8 +: 8] <= s_wdata[b*8 +: 8];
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
