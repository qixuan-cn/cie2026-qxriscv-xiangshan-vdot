//=============================================================================
// tpu_dma4_sim_top.sv -- 多队列 DMA 调度器 + 4 分区 L2 + AXI 从机内存模型
//
// 用于验证 WP3 3.3（SG-DMA ×4）：4 条通道并发搬运、按 qid 写入各自 L2 分区、
// 按序完成与错误隔离。主机内存按 64 B 行组织，后门按行读写；另开只读检查口
// 访问 L2（检查时复用主读口，DMA 读暂让位）。
//=============================================================================
module tpu_dma4_sim_top (
  input  logic          clk,
  input  logic          rst_n,

  // ---------------------------------------------------------- 各通道命令
  input  logic [3:0]    cmd_start,
  input  logic [3:0]    cmd_dir,
  input  logic [31:0]   cmd_host0,
  input  logic [31:0]   cmd_host1,
  input  logic [31:0]   cmd_host2,
  input  logic [31:0]   cmd_host3,
  input  logic [31:0]   cmd_line0,
  input  logic [31:0]   cmd_line1,
  input  logic [31:0]   cmd_line2,
  input  logic [31:0]   cmd_line3,
  input  logic [31:0]   cmd_len0,
  input  logic [31:0]   cmd_len1,
  input  logic [31:0]   cmd_len2,
  input  logic [31:0]   cmd_len3,
  output logic [3:0]    busy,
  output logic [3:0]    done,
  output logic [3:0]    err,
  output logic [7:0]    ec0,
  output logic [7:0]    ec1,
  output logic [7:0]    ec2,
  output logic [7:0]    ec3,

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

  // 通道命令打包
  logic [3:0][31:0] s_host, s_line, s_len;
  logic [3:0][7:0]  s_ec;
  assign s_host = {cmd_host3, cmd_host2, cmd_host1, cmd_host0};
  assign s_line = {cmd_line3, cmd_line2, cmd_line1, cmd_line0};
  assign s_len  = {cmd_len3,  cmd_len2,  cmd_len1,  cmd_len0};
  assign ec0 = s_ec[0];
  assign ec1 = s_ec[1];
  assign ec2 = s_ec[2];
  assign ec3 = s_ec[3];

  // 调度器 ↔ L2
  logic         sw_en, sr_en, sw_ovf;
  logic [1:0]   sw_qid, sr_qid;
  logic [31:0]  sw_line, sr_line;
  logic [511:0] sw_data;

  // L2 读口（调度器与检查口二选一，检查优先）
  logic         l2_rd_en;
  logic [1:0]   l2_rd_qid;
  logic [31:0]  l2_rd_line;
  logic [511:0] l2_rd_data;

  assign l2_rd_en   = chk_en | sr_en;
  assign l2_rd_qid  = chk_en ? chk_qid  : sr_qid;
  assign l2_rd_line = chk_en ? chk_line : sr_line;
  assign chk_data   = l2_rd_data;

  tpu_dma_sched #(.NCH (4), .OUTSTANDING (4)) u_sched (
    .clk          (clk),
    .rst_n        (rst_n),
    .cmd_start    (cmd_start),
    .cmd_dir      (cmd_dir),
    .cmd_host_addr(s_host),
    .cmd_l2_line  (s_line),
    .cmd_len      (s_len),
    .ch_busy      (busy),
    .ch_done      (done),
    .ch_err       (err),
    .ch_err_code  (s_ec),
    .m_araddr     (ar_addr),
    .m_arlen      (ar_len),
    .m_arvalid    (ar_valid),
    .m_arready    (ar_ready),
    .m_rdata      (r_data),
    .m_rresp      (r_resp),
    .m_rlast      (r_last),
    .m_rvalid     (r_valid),
    .m_rready     (r_ready),
    .m_awaddr     (aw_addr),
    .m_awlen      (aw_len),
    .m_awvalid    (aw_valid),
    .m_awready    (aw_ready),
    .m_wdata      (w_data),
    .m_wstrb      (w_strb),
    .m_wlast      (w_last),
    .m_wvalid     (w_valid),
    .m_wready     (w_ready),
    .m_bresp      (b_resp),
    .m_bvalid     (b_valid),
    .m_bready     (b_ready),
    .l2_wr_en     (sw_en),
    .l2_wr_qid    (sw_qid),
    .l2_wr_line   (sw_line),
    .l2_wr_data   (sw_data),
    .l2_wr_ovf    (sw_ovf),
    .l2_rd_en     (sr_en),
    .l2_rd_qid    (sr_qid),
    .l2_rd_line   (sr_line),
    .l2_rd_data   (l2_rd_data)
  );

  /* verilator lint_off PINCONNECTEMPTY */
  tpu_l2_smem #(.MEM_LINES (4096), .NQ (4), .BANKS (4)) u_l2 (
    .clk          (clk),
    .rst_n        (rst_n),
    .wr_en        (sw_en),
    .wr_qid       (sw_qid),
    .wr_line      (sw_line),
    .wr_data      (sw_data),
    .wr_strb      ({64{1'b1}}),
    .wr_ovf       (sw_ovf),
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
    .ecc_1bit_cnt (),
    .ecc_2bit_cnt (),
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
