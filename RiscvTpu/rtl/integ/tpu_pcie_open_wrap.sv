//=============================================================================
// tpu_pcie_open_wrap.sv -- openCologne TLP 流接口到 tpu_pcie_top 的集成外壳
//
// 组成：
//   tpu_pcie_tlp_bridge（TLP AXI-Stream ↔ cfg_*/BAR0 AXI4-Lite）
//   + tpu_pcie_top（EP 配置空间桩 + BAR0 CSR + 真实 tile/L2/DMA）
//
// 端口分三类：
//   1) 面向 openCologne pcie_core 的 64-bit AXI-Stream TLP 流；
//   2) 面向主机内存的 hm_*（队列/描述符）与 m_*（DMA AXI4 主口）；
//   3) 片内后门、ECC、ACT/TMEM、中断与调试（与 tpu_pcie_top 同名同义）。
//
// 该模块可综合，可直接替换 sim 顶层里的 tpu_pcie_top + cfg/AXIL 接线；
// PCIe MAC/DLL/TL/PHY 由 openCologne 在片外/另一层提供（见 docs/09）。
//=============================================================================
module tpu_pcie_open_wrap
  import tpu_v15_pkg::*;
(
  input  logic          clk,
  input  logic          rst_n,

  // ---------------------------------------------------------- TLP 流（openCologne）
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

  // ---------------------------------------------------------- 主机内存主口（队列/描述符）
  output logic          hm_rd_req,
  output logic [ADDR_W-1:0] hm_rd_addr,
  input  logic [DESC_W-1:0] hm_rd_data,
  input  logic          hm_rd_ack,
  output logic          hm_wr_req,
  output logic [ADDR_W-1:0] hm_wr_addr,
  output logic [127:0]  hm_wr_data,
  output logic [15:0]   hm_wr_strb,
  input  logic          hm_wr_ack,

  // ---------------------------------------------------------- AXI4 主机内存主口（DMA）
  output logic [31:0]   m_araddr,
  output logic [7:0]    m_arlen,
  output logic          m_arvalid,
  input  logic          m_arready,
  input  logic [511:0]  m_rdata,
  input  logic [1:0]    m_rresp,
  input  logic          m_rlast,
  input  logic          m_rvalid,
  output logic          m_rready,
  output logic [31:0]   m_awaddr,
  output logic [7:0]    m_awlen,
  output logic          m_awvalid,
  input  logic          m_awready,
  output logic [511:0]  m_wdata,
  output logic [63:0]   m_wstrb,
  output logic          m_wlast,
  output logic          m_wvalid,
  input  logic          m_wready,
  input  logic [1:0]    m_bresp,
  input  logic          m_bvalid,
  output logic          m_bready,

  // ---------------------------------------------------------- 片上 L2 后门
  input  logic          bb_we,
  input  logic          bb_re,
  input  logic [31:0]   bb_addr,
  input  logic [31:0]   bb_wdata,
  input  logic [3:0]    bb_wstrb,
  output logic [31:0]   bb_rdata,

  // ---------------------------------------------------------- ECC 统计
  output logic [31:0]   ecc_1bit_cnt,
  output logic [31:0]   ecc_2bit_cnt,

  // ---------------------------------------------------------- ACT/TMEM 后门
  input  logic          act_h_we,
  input  logic [10:0]   act_h_idx,
  input  logic [3:0]    act_h_off,
  input  logic [63:0]   act_h_data,
  input  logic          tm_h_we,
  input  logic [13:0]   tm_h_addr,
  input  logic [31:0]   tm_h_data,
  output logic [31:0]   tm_h_rdata,

  // ---------------------------------------------------------- 中断/调试
  output logic          irq,
  output logic          msix_irq,
  output logic [2:0]    msix_vec,
  output logic          msix_valid,
  output logic [3:0]    dbg_state,
  output logic          dbg_busy,
  output logic [31:0]   dbg_icount,
  output logic [63:0]   dbg_mac_ops,

  // ---------------------------------------------------------- TLP 桥统计
  output logic [31:0]   tlp_req_cnt,
  output logic [31:0]   tlp_cpl_cnt,
  output logic [31:0]   tlp_err_cnt
);

  // ---------------------------------------------------------------- 内部 cfg/AXIL
  logic         cfg_we;
  logic [11:0]  cfg_addr;
  logic [31:0]  cfg_wdata;
  logic [31:0]  cfg_rdata;

  logic [31:0]  s_awaddr, s_wdata, s_araddr, s_rdata;
  logic         s_awvalid, s_awready, s_wvalid, s_wready, s_bvalid, s_bready;
  logic         s_arvalid, s_arready, s_rvalid, s_rready;
  logic [3:0]   s_wstrb;
  logic [1:0]   s_bresp, s_rresp;

  /* verilator lint_off UNUSEDSIGNAL */   // 桥的 busy 仅用于调试，封装不外送
  logic         tlp_busy;
  /* verilator lint_on UNUSEDSIGNAL */

  // ---------------------------------------------------------------- TLP 桥
  tpu_pcie_tlp_bridge u_tlp (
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

  // ---------------------------------------------------------------- 功能主体
  tpu_pcie_top u_pcie (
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
    .hm_rd_req    (hm_rd_req),
    .hm_rd_addr   (hm_rd_addr),
    .hm_rd_data   (hm_rd_data),
    .hm_rd_ack    (hm_rd_ack),
    .hm_wr_req    (hm_wr_req),
    .hm_wr_addr   (hm_wr_addr),
    .hm_wr_data   (hm_wr_data),
    .hm_wr_strb   (hm_wr_strb),
    .hm_wr_ack    (hm_wr_ack),
    .m_araddr     (m_araddr),
    .m_arlen      (m_arlen),
    .m_arvalid    (m_arvalid),
    .m_arready    (m_arready),
    .m_rdata      (m_rdata),
    .m_rresp      (m_rresp),
    .m_rlast      (m_rlast),
    .m_rvalid     (m_rvalid),
    .m_rready     (m_rready),
    .m_awaddr     (m_awaddr),
    .m_awlen      (m_awlen),
    .m_awvalid    (m_awvalid),
    .m_awready    (m_awready),
    .m_wdata      (m_wdata),
    .m_wstrb      (m_wstrb),
    .m_wlast      (m_wlast),
    .m_wvalid     (m_wvalid),
    .m_wready     (m_wready),
    .m_bresp      (m_bresp),
    .m_bvalid     (m_bvalid),
    .m_bready     (m_bready),
    .bb_we        (bb_we),
    .bb_re        (bb_re),
    .bb_addr      (bb_addr),
    .bb_wdata     (bb_wdata),
    .bb_wstrb     (bb_wstrb),
    .bb_rdata     (bb_rdata),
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
    .msix_irq     (msix_irq),
    .msix_vec     (msix_vec),
    .msix_valid   (msix_valid),
    .dbg_state    (dbg_state),
    .dbg_busy     (dbg_busy),
    .dbg_icount   (dbg_icount),
    .dbg_mac_ops  (dbg_mac_ops)
  );

endmodule
