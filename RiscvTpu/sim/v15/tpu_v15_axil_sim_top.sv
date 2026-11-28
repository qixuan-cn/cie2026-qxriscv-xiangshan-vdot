//=============================================================================
// tpu_v15_axil_sim_top.sv -- 经 AXI4-Lite BAR0 驱动的真实 tile 仿真外壳
//
// 组成：tpu_v15_axil_tile_top（axil_cfg + tile_top，内含片上 L2 + DMA）
//       + tpu_host_mem（队列/描述符）+ tpu_axi_slave（DMA 的主机数据内存）。
// 主机侧只暴露 AXI4-Lite，用于验证"BAR0 → CSR → cmd_proc → tile → CQ"以及
// "BAR0 → CSR(DMA) → AXI4 主口"的完整链路。
//=============================================================================
module tpu_v15_axil_sim_top
  import tpu_v15_pkg::*;
(
  input  logic          clk,
  input  logic          rst_n,
  // ---------------------------------------------------------- AXI4-Lite BAR0
  input  logic [31:0]   s_awaddr,
  input  logic          s_awvalid,
  output logic          s_awready,
  input  logic [31:0]   s_wdata,
  input  logic [3:0]    s_wstrb,
  input  logic          s_wvalid,
  output logic          s_wready,
  output logic [1:0]    s_bresp,
  output logic          s_bvalid,
  input  logic          s_bready,
  input  logic [31:0]   s_araddr,
  input  logic          s_arvalid,
  output logic          s_arready,
  output logic [31:0]   s_rdata,
  output logic [1:0]    s_rresp,
  output logic          s_rvalid,
  input  logic          s_rready,
  // ---------------------------------------------------------- 队列后门
  input  logic          bb_we,
  input  logic [19:0]   bb_addr,
  input  logic [31:0]   bb_wdata,
  input  logic [3:0]    bb_wstrb,
  input  logic          bb_re,
  output logic [31:0]   bb_rdata,
  // ---------------------------------------------------------- ACT/TMEM 后门
  input  logic          act_h_we,
  input  logic [10:0]   act_h_idx,
  input  logic [3:0]    act_h_off,
  input  logic [63:0]   act_h_data,
  input  logic          tm_h_we,
  input  logic [13:0]   tm_h_addr,
  input  logic [31:0]   tm_h_data,
  output logic [31:0]   tm_h_rdata,
  // ---------------------------------------------------------- 片上 L2 后门（32-bit 字）
  input  logic          dram_we,
  input  logic          dram_re,
  input  logic [31:0]   dram_addr,
  input  logic [31:0]   dram_wdata,
  input  logic [3:0]    dram_wstrb,
  output logic [31:0]   dram_rdata,
  // ---------------------------------------------------------- DMA 主机内存后门（64 B 行）
  input  logic          hb_we,
  input  logic [9:0]    hb_line,
  input  logic [511:0]  hb_wdata,
  output logic [511:0]  hb_rdata,
  // ---------------------------------------------------------- ECC 统计
  output logic [31:0]   ecc_1bit_cnt,
  output logic [31:0]   ecc_2bit_cnt,
  // ---------------------------------------------------------- 中断/调试
  output logic          irq,
  output logic [2:0]    irq_vec,
  output logic          irq_valid,
  output logic [3:0]    dbg_state,
  output logic          dbg_busy,
  output logic [31:0]   dbg_icount,
  output logic [63:0]   dbg_mac_ops
);

  logic          hm_rd_req;
  logic [ADDR_W-1:0] hm_rd_addr;
  logic [DESC_W-1:0] hm_rd_data;
  logic          hm_rd_ack;
  logic          hm_wr_req;
  logic [ADDR_W-1:0] hm_wr_addr;
  logic [127:0]  hm_wr_data;
  logic [15:0]   hm_wr_strb;
  logic          hm_wr_ack;

  // DMA ↔ AXI 主机内存
  logic [31:0]   ar_addr, aw_addr;
  logic [7:0]    ar_len, aw_len;
  logic [511:0]  ar_rdata, w_data;
  logic [63:0]   w_strb;
  logic [1:0]    ar_resp, w_resp;
  logic          ar_valid, ar_ready, ar_last, ar_rvalid, ar_rready;
  logic          aw_valid, aw_ready, w_valid, w_ready, w_last;
  logic          w_bvalid, w_bready;

  logic [31:0]   l2_bb_rdata;

  tpu_v15_axil_tile_top u_top (
    .clk          (clk),
    .rst_n        (rst_n),
    .s_awaddr     (s_awaddr),
    .s_awvalid    (s_awvalid),
    .s_awready    (s_awready),
    .s_wdata      (s_wdata),
    .s_wstrb      (s_wstrb),
    .s_wvalid     (s_wvalid),
    .s_wready     (s_wready),
    .s_bresp      (s_bresp),
    .s_bvalid     (s_bvalid),
    .s_bready     (s_bready),
    .s_araddr     (s_araddr),
    .s_arvalid    (s_arvalid),
    .s_arready    (s_arready),
    .s_rdata      (s_rdata),
    .s_rresp      (s_rresp),
    .s_rvalid     (s_rvalid),
    .s_rready     (s_rready),
    .hm_rd_req    (hm_rd_req),
    .hm_rd_addr   (hm_rd_addr),
    .hm_rd_data   (hm_rd_data),
    .hm_rd_ack    (hm_rd_ack),
    .hm_wr_req    (hm_wr_req),
    .hm_wr_addr   (hm_wr_addr),
    .hm_wr_data   (hm_wr_data),
    .hm_wr_strb   (hm_wr_strb),
    .hm_wr_ack    (hm_wr_ack),
    .m_araddr     (ar_addr),
    .m_arlen      (ar_len),
    .m_arvalid    (ar_valid),
    .m_arready    (ar_ready),
    .m_rdata      (ar_rdata),
    .m_rresp      (ar_resp),
    .m_rlast      (ar_last),
    .m_rvalid     (ar_rvalid),
    .m_rready     (ar_rready),
    .m_awaddr     (aw_addr),
    .m_awlen      (aw_len),
    .m_awvalid    (aw_valid),
    .m_awready    (aw_ready),
    .m_wdata      (w_data),
    .m_wstrb      (w_strb),
    .m_wlast      (w_last),
    .m_wvalid     (w_valid),
    .m_wready     (w_ready),
    .m_bresp      (w_resp),
    .m_bvalid     (w_bvalid),
    .m_bready     (w_bready),
    .bb_we        (dram_we),
    .bb_re        (dram_re),
    .bb_addr      (dram_addr),
    .bb_wdata     (dram_wdata),
    .bb_wstrb     (dram_wstrb),
    .bb_rdata     (l2_bb_rdata),
    .ecc_1bit_cnt (ecc_1bit_cnt),
    .ecc_2bit_cnt (ecc_2bit_cnt),
    .act_h_we     (act_h_we),
    .act_h_idx    (act_h_idx),
    .act_h_off    (act_h_off),
    .act_h_data   (act_h_data),
    .tm_h_we      (tm_h_we),
    .tm_h_addr    (tm_h_addr),
    .tm_h_data    (tm_h_data),
    .tm_h_rdata   (tm_h_rdata),
    .irq          (irq),
    .irq_vec      (irq_vec),
    .irq_valid    (irq_valid),
    .dbg_state    (dbg_state),
    .dbg_busy     (dbg_busy),
    .dbg_icount   (dbg_icount),
    .dbg_mac_ops  (dbg_mac_ops)
  );

  assign dram_rdata = dram_re ? l2_bb_rdata : 32'h0;

  tpu_host_mem #(.MEM_BYTES (1 << 18)) u_hm (
    .clk        (clk),
    .rst_n      (rst_n),
    .hm_rd_req  (hm_rd_req),
    .hm_rd_addr (hm_rd_addr),
    .hm_rd_data (hm_rd_data),
    .hm_rd_ack  (hm_rd_ack),
    .hm_wr_req  (hm_wr_req),
    .hm_wr_addr (hm_wr_addr),
    .hm_wr_data (hm_wr_data),
    .hm_wr_strb (hm_wr_strb),
    .hm_wr_ack  (hm_wr_ack),
    .bb_we      (bb_we),
    .bb_addr    (bb_addr),
    .bb_wdata   (bb_wdata),
    .bb_wstrb   (bb_wstrb),
    .bb_re      (bb_re),
    .bb_rdata   (bb_rdata)
  );

  tpu_axi_slave #(.LINES (1024)) u_hb (
    .clk      (clk),
    .rst_n    (rst_n),
    .s_araddr (ar_addr),
    .s_arlen  (ar_len),
    .s_arvalid(ar_valid),
    .s_arready(ar_ready),
    .s_rdata  (ar_rdata),
    .s_rresp  (ar_resp),
    .s_rlast  (ar_last),
    .s_rvalid (ar_rvalid),
    .s_rready (ar_rready),
    .s_awaddr (aw_addr),
    .s_awlen  (aw_len),
    .s_awvalid(aw_valid),
    .s_awready(aw_ready),
    .s_wdata  (w_data),
    .s_wstrb  (w_strb),
    .s_wlast  (w_last),
    .s_wvalid (w_valid),
    .s_wready (w_ready),
    .s_bresp  (w_resp),
    .s_bvalid (w_bvalid),
    .s_bready (w_bready),
    .bb_we    (hb_we),
    .bb_line  (hb_line),
    .bb_wdata (hb_wdata),
    .bb_rdata (hb_rdata)
  );

endmodule
