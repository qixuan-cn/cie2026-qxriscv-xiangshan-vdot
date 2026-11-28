//=============================================================================
// tpu_dma_engine.sv -- V1.5 DMA 引擎（单通道薄封装）
//
// 由 tpu_dma_chan（通道状态机）+ tpu_mem_if（AXI4 主口）组成，对外端口与
// 语义保持与早期单通道版本一致，供 tb_dma 等既有用例直接使用。
// 多队列版本见 tpu_dma_sched（4×tpu_dma_chan + tpu_dma_arb + tpu_mem_if）。
//=============================================================================
module tpu_dma_engine (
  input  logic          clk,
  input  logic          rst_n,

  // ---------------------------------------------------------- 命令
  input  logic          start,
  input  logic          dir,          // 0: 主机→L2, 1: L2→主机
  input  logic [31:0]   host_addr,
  input  logic [1:0]    qid,
  input  logic [31:0]   l2_line,
  input  logic [31:0]   len_bytes,
  output logic          busy,
  output logic          done,
  output logic          err,
  output logic [7:0]    err_code,

  // ---------------------------------------------------------- AXI4 读主口
  output logic [31:0]   m_araddr,
  output logic [7:0]    m_arlen,
  output logic          m_arvalid,
  input  logic          m_arready,
  input  logic [511:0]  m_rdata,
  input  logic [1:0]    m_rresp,
  input  logic          m_rlast,
  input  logic          m_rvalid,
  output logic          m_rready,

  // ---------------------------------------------------------- AXI4 写主口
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

  // ---------------------------------------------------------- L2 写口
  output logic          l2_wr_en,
  output logic [1:0]    l2_wr_qid,
  output logic [31:0]   l2_wr_line,
  output logic [511:0]  l2_wr_data,
  input  logic          l2_wr_ovf,

  // ---------------------------------------------------------- L2 读口
  output logic          l2_rd_en,
  output logic [1:0]    l2_rd_qid,
  output logic [31:0]   l2_rd_line,
  input  logic [511:0]  l2_rd_data
);

  localparam int OUTSTANDING = 4;

  // ---------------------------------------------------------------- 通道 ↔ mem_if
  logic         req_valid, req_ready, req_write;
  logic [31:0]  req_addr;
  logic [8:0]   req_beats;
  logic [511:0] rd_data;
  logic         rd_valid, rd_ready;
  logic [1:0]   rd_resp;
  logic [511:0] wr_data;
  logic [63:0]  wr_strb;
  logic         wr_last, wr_valid, wr_ready;
  logic         wr_done;
  logic [1:0]   wr_resp;

  tpu_dma_chan u_chan (
    .clk        (clk),
    .rst_n      (rst_n),
    .start      (start),
    .dir        (dir),
    .host_addr  (host_addr),
    .qid        (qid),
    .l2_line    (l2_line),
    .len_bytes  (len_bytes),
    .busy       (busy),
    .done       (done),
    .err        (err),
    .err_code   (err_code),
    .req_valid  (req_valid),
    .req_ready  (req_ready),
    .req_write  (req_write),
    .req_addr   (req_addr),
    .req_beats  (req_beats),
    .rd_data    (rd_data),
    .rd_valid   (rd_valid),
    .rd_ready   (rd_ready),
    .rd_resp    (rd_resp),
    .wr_data    (wr_data),
    .wr_strb    (wr_strb),
    .wr_last    (wr_last),
    .wr_valid   (wr_valid),
    .wr_ready   (wr_ready),
    .wr_done    (wr_done),
    .wr_resp    (wr_resp),
    .l2_wr_en   (l2_wr_en),
    .l2_wr_qid  (l2_wr_qid),
    .l2_wr_line (l2_wr_line),
    .l2_wr_data (l2_wr_data),
    .l2_wr_ovf  (l2_wr_ovf),
    .l2_rd_en   (l2_rd_en),
    .l2_rd_qid  (l2_rd_qid),
    .l2_rd_line (l2_rd_line),
    .l2_rd_data (l2_rd_data)
  );

  /* verilator lint_off PINCONNECTEMPTY */   // 单通道不使用 tag，rd_last 由拍计数替代
  tpu_mem_if #(.OUTSTANDING (OUTSTANDING), .TAG_W (1)) u_mif (
    .clk          (clk),
    .rst_n        (rst_n),
    .req_valid    (req_valid),
    .req_ready    (req_ready),
    .req_write    (req_write),
    .req_addr     (req_addr),
    .req_beats    (req_beats),
    .req_tag      (1'b0),
    .rd_data      (rd_data),
    .rd_valid     (rd_valid),
    .rd_ready     (rd_ready),
    .rd_last      (),
    .rd_resp      (rd_resp),
    .rd_tag       (),
    .wr_data      (wr_data),
    .wr_strb      (wr_strb),
    .wr_last      (wr_last),
    .wr_valid     (wr_valid),
    .wr_ready     (wr_ready),
    .wr_done      (wr_done),
    .wr_resp      (wr_resp),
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
    .m_bready     (m_bready)
  );
  /* verilator lint_on PINCONNECTEMPTY */

endmodule
