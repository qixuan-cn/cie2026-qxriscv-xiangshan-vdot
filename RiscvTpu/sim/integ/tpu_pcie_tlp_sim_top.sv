//=============================================================================
// tpu_pcie_tlp_sim_top.sv -- TLP 桥 + V1.5 PCIe 仿真外壳
//
// 把 tpu_pcie_tlp_bridge 的 cfg_*/BAR0 AXI4-Lite 主口接到
// tpu_v15_pcie_sim_top（tpu_pcie_top + 主机队列内存 + DMA 数据内存），
// 对外只暴露 openCologne 风格的 64-bit AXI-Stream TLP 与各类后门。
//=============================================================================
module tpu_pcie_tlp_sim_top
  import tpu_v15_pkg::*;
(
  input  logic          clk,
  input  logic          rst_n,

  // ---------------------------------------------------------- TLP 流
  input  logic [63:0]   m_axis_rx_tdata,
  input  logic [7:0]    m_axis_rx_tkeep,
  input  logic          m_axis_rx_tlast,
  input  logic          m_axis_rx_tvalid,
  output logic          m_axis_rx_tready,
  input  logic [9:0]    m_axis_rx_tuser,

  output logic [63:0]   s_axis_tx_tdata,
  output logic [7:0]    s_axis_tx_tkeep,
  output logic          s_axis_tx_tlast,
  output logic          s_axis_tx_tvalid,
  input  logic          s_axis_tx_tready,
  output logic [3:0]    s_axis_tx_tuser,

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

  // ---------------------------------------------------------- 片上 L2 后门
  input  logic          dram_we,
  input  logic          dram_re,
  input  logic [31:0]   dram_addr,
  input  logic [31:0]   dram_wdata,
  input  logic [3:0]    dram_wstrb,
  output logic [31:0]   dram_rdata,

  // ---------------------------------------------------------- DMA 主机内存后门
  input  logic          hb_we,
  input  logic [9:0]    hb_line,
  input  logic [511:0]  hb_wdata,
  output logic [511:0]  hb_rdata,

  // ---------------------------------------------------------- 中断/调试
  output logic [31:0]   ecc_1bit_cnt,
  output logic [31:0]   ecc_2bit_cnt,
  output logic          irq,
  output logic          msix_irq,
  output logic [2:0]    msix_vec,
  output logic          msix_valid,
  output logic [3:0]    dbg_state,
  output logic          dbg_busy,
  output logic [31:0]   dbg_icount,
  output logic [63:0]   dbg_mac_ops,

  // ---------------------------------------------------------- TLP 统计
  output logic [31:0]   tlp_req_cnt,
  output logic [31:0]   tlp_cpl_cnt,
  output logic [31:0]   tlp_err_cnt,
  output logic          tlp_busy
);

  logic         cfg_we;
  logic [11:0]  cfg_addr;
  logic [31:0]  cfg_wdata;
  logic [31:0]  cfg_rdata;

  logic [31:0]  s_awaddr, s_wdata, s_araddr, s_rdata;
  logic         s_awvalid, s_awready, s_wvalid, s_wready, s_bvalid, s_bready;
  logic         s_arvalid, s_arready, s_rvalid, s_rready;
  logic [3:0]   s_wstrb;
  logic [1:0]   s_bresp, s_rresp;

  tpu_pcie_tlp_bridge u_bridge (
    .clk                (clk),
    .rst_n              (rst_n),
    .m_axis_rx_tdata    (m_axis_rx_tdata),
    .m_axis_rx_tkeep    (m_axis_rx_tkeep),
    .m_axis_rx_tlast    (m_axis_rx_tlast),
    .m_axis_rx_tvalid   (m_axis_rx_tvalid),
    .m_axis_rx_tready   (m_axis_rx_tready),
    .m_axis_rx_tuser    (m_axis_rx_tuser),
    .s_axis_tx_tdata    (s_axis_tx_tdata),
    .s_axis_tx_tkeep    (s_axis_tx_tkeep),
    .s_axis_tx_tlast    (s_axis_tx_tlast),
    .s_axis_tx_tvalid   (s_axis_tx_tvalid),
    .s_axis_tx_tready   (s_axis_tx_tready),
    .s_axis_tx_tuser    (s_axis_tx_tuser),
    .cfg_we             (cfg_we),
    .cfg_addr           (cfg_addr),
    .cfg_wdata          (cfg_wdata),
    .cfg_rdata          (cfg_rdata),
    .s_awaddr           (s_awaddr),
    .s_awvalid          (s_awvalid),
    .s_awready          (s_awready),
    .s_wdata            (s_wdata),
    .s_wstrb            (s_wstrb),
    .s_wvalid           (s_wvalid),
    .s_wready           (s_wready),
    .s_bresp            (s_bresp),
    .s_bvalid           (s_bvalid),
    .s_bready           (s_bready),
    .s_araddr           (s_araddr),
    .s_arvalid          (s_arvalid),
    .s_arready          (s_arready),
    .s_rdata            (s_rdata),
    .s_rresp            (s_rresp),
    .s_rvalid           (s_rvalid),
    .s_rready           (s_rready),
    .stat_req           (tlp_req_cnt),
    .stat_cpl           (tlp_cpl_cnt),
    .stat_err           (tlp_err_cnt),
    .busy               (tlp_busy)
  );

  tpu_v15_pcie_sim_top u_soc (
    .clk          (clk),
    .rst_n        (rst_n),
    .cfg_we       (cfg_we),
    .cfg_addr     (cfg_addr),
    .cfg_wdata    (cfg_wdata),
    .cfg_rdata    (cfg_rdata),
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
    .bb_we        (bb_we),
    .bb_addr      (bb_addr),
    .bb_wdata     (bb_wdata),
    .bb_wstrb     (bb_wstrb),
    .bb_re        (bb_re),
    .bb_rdata     (bb_rdata),
    .act_h_we     (act_h_we),
    .act_h_idx    (act_h_idx),
    .act_h_off    (act_h_off),
    .act_h_data   (act_h_data),
    .tm_h_we      (tm_h_we),
    .tm_h_addr    (tm_h_addr),
    .tm_h_data    (tm_h_data),
    .tm_h_rdata   (tm_h_rdata),
    .dram_we      (dram_we),
    .dram_re      (dram_re),
    .dram_addr    (dram_addr),
    .dram_wdata   (dram_wdata),
    .dram_wstrb   (dram_wstrb),
    .dram_rdata   (dram_rdata),
    .hb_we        (hb_we),
    .hb_line      (hb_line),
    .hb_wdata     (hb_wdata),
    .hb_rdata     (hb_rdata),
    .ecc_1bit_cnt (ecc_1bit_cnt),
    .ecc_2bit_cnt (ecc_2bit_cnt),
    .irq          (irq),
    .msix_irq     (msix_irq),
    .msix_vec     (msix_vec),
    .msix_valid   (msix_valid),
    .dbg_state    (dbg_state),
    .dbg_busy     (dbg_busy),
    .dbg_icount   (dbg_icount),
    .dbg_mac_ops  (dbg_mac_ops)
  );

endmodule
