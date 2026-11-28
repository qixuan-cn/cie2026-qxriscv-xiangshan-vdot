//=============================================================================
// tpu_mem_if_sim_top.sv -- tpu_mem_if + 带延迟/outstanding 的 AXI 从机
//
// 用于验证 WP4 4.1：512-bit 突发、读 outstanding、写突发、错误响应。
// 后门按行读写从机内存；ar_cnt/aw_cnt 统计 AXI 握手次数。
//=============================================================================
module tpu_mem_if_sim_top (
  input  logic          clk,
  input  logic          rst_n,

  // ---------------------------------------------------------- 请求口
  input  logic          req_valid,
  output logic          req_ready,
  input  logic          req_write,
  input  logic [31:0]   req_addr,
  input  logic [8:0]    req_beats,

  // ---------------------------------------------------------- 读数据口
  output logic [511:0]  rd_data,
  output logic          rd_valid,
  input  logic          rd_ready,
  output logic          rd_last,
  output logic [1:0]    rd_resp,

  // ---------------------------------------------------------- 写数据口
  input  logic [511:0]  wr_data,
  input  logic [63:0]   wr_strb,
  input  logic          wr_last,
  input  logic          wr_valid,
  output logic          wr_ready,
  output logic          wr_done,
  output logic [1:0]    wr_resp,

  // ---------------------------------------------------------- 后门
  input  logic          bb_we,
  input  logic [15:0]   bb_line,
  input  logic [511:0]  bb_wdata,
  output logic [511:0]  bb_rdata,

  // ---------------------------------------------------------- 统计
  output logic [15:0]   ar_cnt,
  output logic [15:0]   aw_cnt
);

  logic [31:0]  ar_addr, aw_addr;
  logic [7:0]   ar_len, aw_len;
  logic         ar_valid, ar_ready, aw_valid, aw_ready;
  logic [511:0] r_data, w_data;
  logic [1:0]   r_resp, b_resp;
  logic         r_last, r_valid, r_ready;
  logic [63:0]  w_strb;
  logic         w_last, w_valid, w_ready;
  logic         b_valid, b_ready;

  /* verilator lint_off PINCONNECTEMPTY */   // 单请求口用例不使用 tag
  tpu_mem_if #(.OUTSTANDING (4)) u_mif (
    .clk       (clk),
    .rst_n     (rst_n),
    .req_valid (req_valid),
    .req_ready (req_ready),
    .req_write (req_write),
    .req_addr  (req_addr),
    .req_beats (req_beats),
    .req_tag   (2'd0),
    .rd_data   (rd_data),
    .rd_valid  (rd_valid),
    .rd_ready  (rd_ready),
    .rd_last   (rd_last),
    .rd_resp   (rd_resp),
    .rd_tag    (),
    .wr_data   (wr_data),
    .wr_strb   (wr_strb),
    .wr_last   (wr_last),
    .wr_valid  (wr_valid),
    .wr_ready  (wr_ready),
    .wr_done   (wr_done),
    .wr_resp   (wr_resp),
    .m_araddr  (ar_addr),
    .m_arlen   (ar_len),
    .m_arvalid (ar_valid),
    .m_arready (ar_ready),
    .m_rdata   (r_data),
    .m_rresp   (r_resp),
    .m_rlast   (r_last),
    .m_rvalid  (r_valid),
    .m_rready  (r_ready),
    .m_awaddr  (aw_addr),
    .m_awlen   (aw_len),
    .m_awvalid (aw_valid),
    .m_awready (aw_ready),
    .m_wdata   (w_data),
    .m_wstrb   (w_strb),
    .m_wlast   (w_last),
    .m_wvalid  (w_valid),
    .m_wready  (w_ready),
    .m_bresp   (b_resp),
    .m_bvalid  (b_valid),
    .m_bready  (b_ready)
  );
  /* verilator lint_on PINCONNECTEMPTY */

  tpu_axi_slave_pl #(.LINES (1024), .OS (8), .LAT (4)) u_mem (
    .clk       (clk),
    .rst_n     (rst_n),
    .s_araddr  (ar_addr),
    .s_arlen   (ar_len),
    .s_arvalid (ar_valid),
    .s_arready (ar_ready),
    .s_rdata   (r_data),
    .s_rresp   (r_resp),
    .s_rlast   (r_last),
    .s_rvalid  (r_valid),
    .s_rready  (r_ready),
    .s_awaddr  (aw_addr),
    .s_awlen   (aw_len),
    .s_awvalid (aw_valid),
    .s_awready (aw_ready),
    .s_wdata   (w_data),
    .s_wstrb   (w_strb),
    .s_wlast   (w_last),
    .s_wvalid  (w_valid),
    .s_wready  (w_ready),
    .s_bresp   (b_resp),
    .s_bvalid  (b_valid),
    .s_bready  (b_ready),
    .bb_we     (bb_we),
    .bb_line   (bb_line),
    .bb_wdata  (bb_wdata),
    .bb_rdata  (bb_rdata)
  );

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      ar_cnt <= 16'd0;
      aw_cnt <= 16'd0;
    end else begin
      if (ar_valid && ar_ready) ar_cnt <= ar_cnt + 16'd1;
      if (aw_valid && aw_ready) aw_cnt <= aw_cnt + 16'd1;
    end
  end

endmodule
