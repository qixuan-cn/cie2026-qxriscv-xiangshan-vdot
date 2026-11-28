//=============================================================================
// tpu_dma_sim_top.sv -- DMA 引擎 + L2 SMEM + AXI 从机内存模型
//
// 用于验证 AXI4 主口：主机→L2、L2→主机、多拍突发与越界错误。主机内存按
// 64 B 行组织，后门按行读写；另开一个只读检查口访问 L2。
//=============================================================================
module tpu_dma_sim_top (
  input  logic          clk,
  input  logic          rst_n,

  // ---------------------------------------------------------- DMA 命令
  input  logic          start,
  input  logic          dir,
  input  logic [31:0]   host_addr,
  input  logic [1:0]    qid,
  input  logic [31:0]   l2_line,
  input  logic [31:0]   len_bytes,
  output logic          busy,
  output logic          done,
  output logic          err,
  output logic [7:0]    err_code,

  // ---------------------------------------------------------- 主机内存后门
  input  logic          bb_we,
  input  logic [9:0]    bb_line,
  input  logic [511:0]  bb_wdata,
  output logic [511:0]  bb_rdata,

  // ---------------------------------------------------------- L2 检查读口
  input  logic          chk_en,
  input  logic [1:0]    chk_qid,
  input  logic [31:0]   chk_line,
  output logic [511:0]  chk_data,

  // ---------------------------------------------------------- ECC 计数
  output logic [31:0]   ecc_1bit_cnt,
  output logic [31:0]   ecc_2bit_cnt,

  // ---------------------------------------------------------- 突发统计
  output logic [15:0]   ar_burst_cnt,
  output logic [15:0]   aw_burst_cnt
);

  // AXI4 主/从互连
  logic [31:0]  ar_addr;
  logic [7:0]   ar_len;
  logic         ar_valid, ar_ready;
  logic [511:0] r_data;
  logic [1:0]   r_resp;
  logic         r_last, r_valid, r_ready;
  logic [31:0]  aw_addr;
  logic [7:0]   aw_len;
  logic         aw_valid, aw_ready;
  logic [511:0] w_data;
  logic [63:0]  w_strb;
  logic         w_last, w_valid, w_ready;
  logic [1:0]   b_resp;
  logic         b_valid, b_ready;

  // DMA <-> L2
  logic         dw_en, dr_en;
  logic [1:0]   dw_qid, dr_qid;
  logic [31:0]  dw_line, dr_line;
  logic [511:0] dw_data, dr_data;
  logic         dw_ovf;

  // L2 读口（DMA 与检查口二选一，检查优先）
  logic         l2_rd_en;
  logic [1:0]   l2_rd_qid;
  logic [31:0]  l2_rd_line;
  logic [511:0] l2_rd_data;

  assign l2_rd_en   = chk_en | dr_en;
  assign l2_rd_qid  = chk_en ? chk_qid  : dr_qid;
  assign l2_rd_line = chk_en ? chk_line : dr_line;
  assign dr_data    = l2_rd_data;
  assign chk_data   = l2_rd_data;

  tpu_dma_engine u_dma (
    .clk         (clk),
    .rst_n       (rst_n),
    .start       (start),
    .dir         (dir),
    .host_addr   (host_addr),
    .qid         (qid),
    .l2_line     (l2_line),
    .len_bytes   (len_bytes),
    .busy        (busy),
    .done        (done),
    .err         (err),
    .err_code    (err_code),
    .m_araddr    (ar_addr),
    .m_arlen     (ar_len),
    .m_arvalid   (ar_valid),
    .m_arready   (ar_ready),
    .m_rdata     (r_data),
    .m_rresp     (r_resp),
    .m_rlast     (r_last),
    .m_rvalid    (r_valid),
    .m_rready    (r_ready),
    .m_awaddr    (aw_addr),
    .m_awlen     (aw_len),
    .m_awvalid   (aw_valid),
    .m_awready   (aw_ready),
    .m_wdata     (w_data),
    .m_wstrb     (w_strb),
    .m_wlast     (w_last),
    .m_wvalid    (w_valid),
    .m_wready    (w_ready),
    .m_bresp     (b_resp),
    .m_bvalid    (b_valid),
    .m_bready    (b_ready),
    .l2_wr_en    (dw_en),
    .l2_wr_qid   (dw_qid),
    .l2_wr_line  (dw_line),
    .l2_wr_data  (dw_data),
    .l2_wr_ovf   (dw_ovf),
    .l2_rd_en    (dr_en),
    .l2_rd_qid   (dr_qid),
    .l2_rd_line  (dr_line),
    .l2_rd_data  (dr_data)
  );

  /* verilator lint_off PINCONNECTEMPTY */
  tpu_l2_smem #(.MEM_LINES (4096), .NQ (4)) u_l2 (
    .clk          (clk),
    .rst_n        (rst_n),
    .wr_en        (dw_en),
    .wr_qid       (dw_qid),
    .wr_line      (dw_line),
    .wr_data      (dw_data),
    .wr_strb      ({64{1'b1}}),
    .wr_ovf       (dw_ovf),
    .rd_en        (l2_rd_en),
    .rd_qid       (l2_rd_qid),
    .rd_line      (l2_rd_line),
    .rd_data      (l2_rd_data),
    .rd_ovf       (),
    .rd2_en       (1'b0),
    .rd2_qid      (2'd0),
    .rd2_line     (32'd0),
    .rd2_data     (),
    .rd2_ovf      (),
    .rd32_qid     (2'd0),
    .rd32_line    (32'd0),
    .rd32_word    (4'd0),
    .rd32_data    (),
    .ecc_1bit_pulse(),
    .ecc_2bit_pulse(),
    .ecc_1bit_cnt (ecc_1bit_cnt),
    .ecc_2bit_cnt (ecc_2bit_cnt),
    .inj_en       (1'b0),
    .inj_qid      (2'd0),
    .inj_line     (32'd0),
    .inj_word     (4'd0),
    .inj_bit      (5'd0)
  );
  /* verilator lint_on PINCONNECTEMPTY */

  tpu_axi_slave #(.LINES (1024)) u_mem (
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

  // 突发次数统计（握手拍）
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      ar_burst_cnt <= 16'd0;
      aw_burst_cnt <= 16'd0;
    end else begin
      if (ar_valid && ar_ready) ar_burst_cnt <= ar_burst_cnt + 16'd1;
      if (aw_valid && aw_ready) aw_burst_cnt <= aw_burst_cnt + 16'd1;
    end
  end

endmodule
