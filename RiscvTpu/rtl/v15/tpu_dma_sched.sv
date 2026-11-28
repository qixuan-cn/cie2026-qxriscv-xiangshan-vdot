//=============================================================================
// tpu_dma_sched.sv -- V1.5 多队列 DMA 调度器（NCH 条独立通道）
//
// 结构：NCH × tpu_dma_chan（各自独立命令/状态）+ tpu_dma_arb（请求轮询汇聚）
//       + tpu_mem_if（唯一 AXI4 主口）。
//
// 每条通道绑定一个 L2 分区（qid = 通道号），因此不同通道可并发搬运到不同
// 分区。L2 读写口在通道间做组合选择：由于 mem_if 任一时刻只有一条读数据流
// 或一条写数据流，最多一个通道会同时驱动 L2 读/写口，选择逻辑无真实竞争。
//
// 端口：NCH 组命令口（start/dir/host/l2_line/len），NCH 组 busy/done/err。
//=============================================================================
module tpu_dma_sched #(
  parameter int NCH         = 4,
  parameter int OUTSTANDING = 4
) (
  input  logic          clk,
  input  logic          rst_n,

  // ---------------------------------------------------------- 各通道命令
  input  logic [NCH-1:0]        cmd_start,
  input  logic [NCH-1:0]        cmd_dir,
  input  logic [NCH-1:0][31:0]  cmd_host_addr,
  input  logic [NCH-1:0][31:0]  cmd_l2_line,
  input  logic [NCH-1:0][31:0]  cmd_len,

  // ---------------------------------------------------------- 各通道状态
  output logic [NCH-1:0]        ch_busy,
  output logic [NCH-1:0]        ch_done,
  output logic [NCH-1:0]        ch_err,
  output logic [NCH-1:0][7:0]   ch_err_code,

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

  localparam int TAG_W = (NCH <= 2) ? 1 : $clog2(NCH);

  // ---------------------------------------------------------------- 通道互联
  logic [NCH-1:0]        c_req_valid, c_req_write, c_req_ready;
  logic [NCH-1:0][31:0]  c_req_addr;
  logic [NCH-1:0][8:0]   c_req_beats;
  logic [NCH-1:0]        c_rd_valid, c_rd_ready;
  logic [NCH-1:0][511:0] c_wr_data;
  logic [NCH-1:0][63:0]  c_wr_strb;
  logic [NCH-1:0]        c_wr_last, c_wr_valid, c_wr_ready, c_wr_done;
  logic [NCH-1:0]        c_wr_en, c_rd_en;
  logic [NCH-1:0][1:0]   c_wr_qid, c_rd_qid;
  logic [NCH-1:0][31:0]  c_wr_line, c_rd_line;
  logic [NCH-1:0][511:0] c_wr_data_l2;

  // ---------------------------------------------------------------- mem_if 互联
  logic          req_valid, req_ready, req_write;
  logic [31:0]   req_addr;
  logic [8:0]    req_beats;
  logic [TAG_W-1:0] req_tag, rd_tag;
  logic [511:0]  rd_data;
  logic          rd_valid, rd_ready;
  logic [1:0]    rd_resp;
  logic [511:0]  wr_data;
  logic [63:0]   wr_strb;
  logic          wr_last, wr_valid, wr_ready, wr_done;
  logic [1:0]    wr_resp;

  // ---------------------------------------------------------------- 通道实例
  generate
    for (genvar c = 0; c < NCH; c++) begin : g_chan
      tpu_dma_chan u_chan (
        .clk        (clk),
        .rst_n      (rst_n),
        .start      (cmd_start[c]),
        .dir        (cmd_dir[c]),
        .host_addr  (cmd_host_addr[c]),
        .qid        (2'(c)),
        .l2_line    (cmd_l2_line[c]),
        .len_bytes  (cmd_len[c]),
        .busy       (ch_busy[c]),
        .done       (ch_done[c]),
        .err        (ch_err[c]),
        .err_code   (ch_err_code[c]),
        .req_valid  (c_req_valid[c]),
        .req_ready  (c_req_ready[c]),
        .req_write  (c_req_write[c]),
        .req_addr   (c_req_addr[c]),
        .req_beats  (c_req_beats[c]),
        .rd_data    (rd_data),
        .rd_valid   (c_rd_valid[c]),
        .rd_ready   (c_rd_ready[c]),
        .rd_resp    (rd_resp),
        .wr_data    (c_wr_data[c]),
        .wr_strb    (c_wr_strb[c]),
        .wr_last    (c_wr_last[c]),
        .wr_valid   (c_wr_valid[c]),
        .wr_ready   (c_wr_ready[c]),
        .wr_done    (c_wr_done[c]),
        .wr_resp    (wr_resp),
        .l2_wr_en   (c_wr_en[c]),
        .l2_wr_qid  (c_wr_qid[c]),
        .l2_wr_line (c_wr_line[c]),
        .l2_wr_data (c_wr_data_l2[c]),
        .l2_wr_ovf  (l2_wr_ovf),
        .l2_rd_en   (c_rd_en[c]),
        .l2_rd_qid  (c_rd_qid[c]),
        .l2_rd_line (c_rd_line[c]),
        .l2_rd_data (l2_rd_data)
      );
    end
  endgenerate

  // ---------------------------------------------------------------- 仲裁器
  tpu_dma_arb #(.NCH (NCH), .TAG_W (TAG_W)) u_arb (
    .clk          (clk),
    .rst_n        (rst_n),
    .ch_req_valid (c_req_valid),
    .ch_req_write (c_req_write),
    .ch_req_addr  (c_req_addr),
    .ch_req_beats (c_req_beats),
    .ch_req_ready (c_req_ready),
    .ch_rd_valid  (c_rd_valid),
    .ch_rd_ready  (c_rd_ready),
    .ch_wr_data   (c_wr_data),
    .ch_wr_strb   (c_wr_strb),
    .ch_wr_last   (c_wr_last),
    .ch_wr_valid  (c_wr_valid),
    .ch_wr_ready  (c_wr_ready),
    .ch_wr_done   (c_wr_done),
    .req_valid    (req_valid),
    .req_ready    (req_ready),
    .req_write    (req_write),
    .req_addr     (req_addr),
    .req_beats    (req_beats),
    .req_tag      (req_tag),
    .rd_valid     (rd_valid),
    .rd_ready     (rd_ready),
    .rd_tag       (rd_tag),
    .wr_data      (wr_data),
    .wr_strb      (wr_strb),
    .wr_last      (wr_last),
    .wr_valid     (wr_valid),
    .wr_ready     (wr_ready),
    .wr_done      (wr_done)
  );

  // ---------------------------------------------------------------- AXI4 主口
  /* verilator lint_off PINCONNECTEMPTY */   // rd_last 由拍计数替代
  tpu_mem_if #(.OUTSTANDING (OUTSTANDING), .TAG_W (TAG_W)) u_mif (
    .clk          (clk),
    .rst_n        (rst_n),
    .req_valid    (req_valid),
    .req_ready    (req_ready),
    .req_write    (req_write),
    .req_addr     (req_addr),
    .req_beats    (req_beats),
    .req_tag      (req_tag),
    .rd_data      (rd_data),
    .rd_valid     (rd_valid),
    .rd_ready     (rd_ready),
    .rd_last      (),
    .rd_resp      (rd_resp),
    .rd_tag       (rd_tag),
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

  // ---------------------------------------------------------------- L2 写口选择
  // 任一时刻至多一个通道驱动 L2 写口，按索引优先合并。
  always_comb begin
    l2_wr_en   = |c_wr_en;
    l2_wr_qid  = 2'd0;
    l2_wr_line = 32'd0;
    l2_wr_data = 512'd0;
    for (int c = 0; c < NCH; c++) begin
      if (c_wr_en[c]) begin
        l2_wr_qid  = c_wr_qid[c];
        l2_wr_line = c_wr_line[c];
        l2_wr_data = c_wr_data_l2[c];
      end
    end
  end

  // ---------------------------------------------------------------- L2 读口选择
  always_comb begin
    l2_rd_en   = |c_rd_en;
    l2_rd_qid  = 2'd0;
    l2_rd_line = 32'd0;
    for (int c = 0; c < NCH; c++) begin
      if (c_rd_en[c]) begin
        l2_rd_qid  = c_rd_qid[c];
        l2_rd_line = c_rd_line[c];
      end
    end
  end

endmodule
