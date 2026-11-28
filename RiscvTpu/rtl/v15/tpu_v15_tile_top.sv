//=============================================================================
// tpu_v15_tile_top.sv -- V1.5 顶层（接入真实 V1 tile 引擎 + 片上 L2 + DMA）
//
// 组成：tpu_v15_csr + tpu_cmd_proc + tpu_tile_adapter + 真实 V1 tpu_top
//       + tpu_l2_window（片上 L2 SMEM）+ tpu_dma_engine（AXI4 主口）。
// 主机经 BAR0 写 CS_DMA_* 发起主机↔L2 搬运；tile 的 DRAM 侧接到片上 L2。
// AXI4 主口引到模块边界，由板级/仿真外壳接主机内存。
//=============================================================================
module tpu_v15_tile_top
  import tpu_v15_pkg::*;
#(
  // A27：透传给 tpu_cmd_proc；1 = 描述符级并发预取（默认关闭，保持串行行为）
  parameter bit PREFETCH = 1'b0
)
(
  input  logic          clk,
  input  logic          rst_n,
  // ---------------------------------------------------------- BAR0 寄存器侧
  input  logic          cfg_we,
  input  logic          cfg_re,
  input  logic [11:0]   cfg_addr,
  input  logic [31:0]   cfg_wdata,
  output logic [31:0]   cfg_rdata,
  output logic          irq,
  output logic [2:0]    irq_vec,
  output logic          irq_valid,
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
  // ---------------------------------------------------------- 片上 L2 后门（32-bit 字）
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
  // ---------------------------------------------------------- 调试
  output logic [3:0]    dbg_state,
  output logic          dbg_busy,
  output logic [31:0]   dbg_icount,
  output logic [63:0]   dbg_mac_ops
);

  // CSR ↔ cmd_proc
  logic [DMA_QUEUES*32-1:0] sq_base, sq_size, sq_tail;
  logic [DMA_QUEUES*32-1:0] cq_base, cq_size, cq_head;
  logic [DMA_QUEUES*32-1:0] sq_head, cq_tail;
  logic                     ctrl_en;
  logic                     irq_en, err_clear, irq_clear;
  logic                     err_irq_en, err_pend;
  logic [DMA_QUEUES-1:0]    irq_mask;
  logic [DMA_QUEUES-1:0]    q_busy, q_irq;
  logic [7:0]               err_code;
  logic [31:0]              icount;
  logic [63:0]              cycles;
  logic [31:0]              overlap_cyc;

  // cmd_proc ↔ tile adapter
  logic        tile_start;
  /* verilator lint_off UNUSEDSIGNAL */   // V2 描述符前 64 B，适配层只消费整块
  logic [511:0] tile_desc;
  /* verilator lint_on UNUSEDSIGNAL */
  logic        tile_done;
  logic [7:0]  tile_status;
  logic        tile_busy;
  logic [63:0] tile_mac_ops;

  // CSR → DMA 仲裁
  logic        csr_dma_start, csr_dma_dir;
  logic [1:0]  csr_dma_qid;
  logic [31:0] csr_dma_src, csr_dma_dst, csr_dma_len;

  // cmd_proc → DMA 仲裁
  logic        cmd_dma_start, cmd_dma_dir, cmd_dma_ack;
  logic [1:0]  cmd_dma_qid;
  logic [31:0] cmd_dma_src, cmd_dma_dst, cmd_dma_len;

  // 仲裁 → DMA 引擎
  logic        eng_dma_start, eng_dma_dir;
  logic [1:0]  eng_dma_qid;
  logic [31:0] eng_dma_src, eng_dma_dst, eng_dma_len;
  logic        eng_dma_busy, eng_dma_done, eng_dma_err;
  logic [7:0]  eng_dma_err_code;

  // DMA 调度器各通道命令/状态（按 qid 路由）
  logic [3:0]       dma_start_v, dma_dir_v;
  logic [3:0][31:0] dma_host_v, dma_line_v, dma_len_v;
  logic [3:0]       dma_busy_v, dma_done_v, dma_err_v;
  logic [3:0][7:0]  dma_ec_v;

  // CSR 优先：cmd 请求保持到被授予；引擎空闲时才转发，避免同拍双启动。
  logic        cmd_dma_grant;
  assign cmd_dma_grant = cmd_dma_start && !csr_dma_start && !eng_dma_busy;
  assign eng_dma_start = csr_dma_start | cmd_dma_grant;
  assign eng_dma_dir   = csr_dma_start ? csr_dma_dir : cmd_dma_dir;
  assign eng_dma_qid   = csr_dma_start ? csr_dma_qid : cmd_dma_qid;
  assign eng_dma_src   = csr_dma_start ? csr_dma_src : cmd_dma_src;
  assign eng_dma_dst   = csr_dma_start ? csr_dma_dst : cmd_dma_dst;
  assign eng_dma_len   = csr_dma_start ? csr_dma_len : cmd_dma_len;
  assign cmd_dma_ack   = cmd_dma_grant;

  // 单条命令按 qid 路由到对应 DMA 通道；状态做聚合回馈给 CSR/cmd_proc。
  always_comb begin
    dma_start_v = 4'd0;
    dma_dir_v   = 4'd0;
    dma_host_v  = '0;
    dma_line_v  = '0;
    dma_len_v   = '0;
    dma_start_v[eng_dma_qid] = eng_dma_start;
    dma_dir_v  [eng_dma_qid] = eng_dma_dir;
    dma_host_v [eng_dma_qid] = eng_dma_src;
    dma_line_v [eng_dma_qid] = eng_dma_dst;
    dma_len_v  [eng_dma_qid] = eng_dma_len;
  end

  assign eng_dma_busy = |dma_busy_v;
  assign eng_dma_done = |dma_done_v;
  assign eng_dma_err  = |dma_err_v;

  always_comb begin
    eng_dma_err_code = 8'd0;
    for (int c = 0; c < 4; c++)
      if (dma_err_v[c]) eng_dma_err_code = dma_ec_v[c];
  end

  // tile ↔ L2 窗口
  logic [31:0]  t_rd64_addr, t_rd64b_addr, t_rd32_addr, t_waddr;
  logic [511:0] t_rd64_data, t_rd64b_data, t_wdata;
  logic [31:0]  t_rd32_data;
  logic         t_we;
  logic [63:0]  t_wstrb;

  // DMA ↔ L2 窗口
  logic         dw_wr_en, dw_wr_ovf, dr_rd_en;
  logic [1:0]   dw_wr_qid, dr_rd_qid;
  logic [31:0]  dw_wr_line, dr_rd_line;
  logic [511:0] dw_wr_data, dr_rd_data;

  // 中断：各队列（已按 IRQ_MASK 过滤）+ 可选错误向量
  assign irq        = irq_en && ((|q_irq) || (err_pend && err_irq_en));
  assign dbg_busy   = (|q_busy) | tile_busy;
  assign dbg_icount = icount;
  assign dbg_mac_ops= tile_mac_ops;

  tpu_v15_csr u_csr (
    .clk          (clk),
    .rst_n        (rst_n),
    .cfg_we       (cfg_we),
    .cfg_re       (cfg_re),
    .cfg_addr     (cfg_addr),
    .cfg_wdata    (cfg_wdata),
    .cfg_rdata    (cfg_rdata),
    .sq_base_o    (sq_base),
    .sq_size_o    (sq_size),
    .sq_tail_o    (sq_tail),
    .cq_base_o    (cq_base),
    .cq_size_o    (cq_size),
    .cq_head_o    (cq_head),
    .ctrl_en_o    (ctrl_en),
    .irq_en_o     (irq_en),
    .irq_mask_o   (irq_mask),
    .err_irq_en_o (err_irq_en),
    .err_pend_o   (err_pend),
    .irq_vec_o    (irq_vec),
    .irq_valid_o  (irq_valid),
    .err_clear_o  (err_clear),
    .irq_clear_o  (irq_clear),
    .dma_start_o  (csr_dma_start),
    .dma_dir_o    (csr_dma_dir),
    .dma_qid_o    (csr_dma_qid),
    .dma_src_o    (csr_dma_src),
    .dma_dst_o    (csr_dma_dst),
    .dma_len_o    (csr_dma_len),
    .dma_busy_i   (eng_dma_busy),
    .dma_done_i   (eng_dma_done),
    .dma_err_i    (eng_dma_err),
    .dma_err_code_i (eng_dma_err_code),
    .sq_head_i    (sq_head),
    .cq_tail_i    (cq_tail),
    .q_busy_i     (q_busy),
    .q_irq_i      (q_irq),
    .err_code_i   (err_code),
    .icount_i     (icount),
    .cycles_i     (cycles),
    .overlap_cyc_i (overlap_cyc),
    .ecc_1bit_cnt_i (ecc_1bit_cnt),
    .ecc_2bit_cnt_i (ecc_2bit_cnt)
  );

  /* verilator lint_off PINCONNECTEMPTY */   // 真实 tile 只消费 desc/start；op/qid/seq/cookie 由适配层从 desc 内部再取
  tpu_cmd_proc #(.PREFETCH(PREFETCH)) u_cmd (
    .clk           (clk),
    .rst_n         (rst_n),
    .sq_base       (sq_base),
    .sq_size       (sq_size),
    .sq_tail       (sq_tail),
    .cq_base       (cq_base),
    .cq_size       (cq_size),
    .cq_head       (cq_head),
    .ctrl_en       (ctrl_en),
    .irq_mask      (irq_mask),
    .err_clear     (err_clear),
    .irq_clear_all (irq_clear),
    .sq_head       (sq_head),
    .cq_tail       (cq_tail),
    .q_busy        (q_busy),
    .q_irq         (q_irq),
    .err_code      (err_code),
    .icount        (icount),
    .cycles        (cycles),
    .overlap_cyc   (overlap_cyc),
    .hm_rd_req     (hm_rd_req),
    .hm_rd_addr    (hm_rd_addr),
    .hm_rd_data    (hm_rd_data),
    .hm_rd_ack     (hm_rd_ack),
    .hm_wr_req     (hm_wr_req),
    .hm_wr_addr    (hm_wr_addr),
    .hm_wr_data    (hm_wr_data),
    .hm_wr_strb    (hm_wr_strb),
    .hm_wr_ack     (hm_wr_ack),
    .tile_start    (tile_start),
    .tile_op       (),
    .tile_desc     (tile_desc),
    .tile_qid      (),
    .tile_seq      (),
    .tile_cookie   (),
    .tile_done     (tile_done),
    .tile_status   (tile_status),
    .dma_start     (cmd_dma_start),
    .dma_dir       (cmd_dma_dir),
    .dma_qid       (cmd_dma_qid),
    .dma_src       (cmd_dma_src),
    .dma_dst       (cmd_dma_dst),
    .dma_len       (cmd_dma_len),
    .dma_ack       (cmd_dma_ack),
    .dma_done      (eng_dma_done),
    .dma_err       (eng_dma_err),
    .dma_err_code  (eng_dma_err_code),
    .dbg_state     (dbg_state)
  );
  /* verilator lint_on PINCONNECTEMPTY */

  /* verilator lint_off PINCONNECTEMPTY */   // 适配层内部 V1 状态不对外
  tpu_tile_adapter u_tile (
    .clk         (clk),
    .rst_n       (rst_n),
    .start       (tile_start),
    .desc        (tile_desc),
    .done        (tile_done),
    .status      (tile_status),
    .busy        (tile_busy),
    .mac_ops     (tile_mac_ops),
    .mem_raddr   (t_rd64_addr),
    .mem_rdata   (t_rd64_data),
    .mem_raddr1  (t_rd64b_addr),
    .mem_rdata1  (t_rd64b_data),
    .mem_s_raddr (t_rd32_addr),
    .mem_s_rdata (t_rd32_data),
    .mem_we      (t_we),
    .mem_waddr   (t_waddr),
    .mem_wdata   (t_wdata),
    .mem_wstrb   (t_wstrb),
    .act_h_we    (act_h_we),
    .act_h_idx   (act_h_idx),
    .act_h_off   (act_h_off),
    .act_h_data  (act_h_data),
    .tm_h_we     (tm_h_we),
    .tm_h_addr   (tm_h_addr),
    .tm_h_data   (tm_h_data),
    .tm_h_rdata  (tm_h_rdata),
    .dbg_state   ()
  );
  /* verilator lint_on PINCONNECTEMPTY */

  // ---------------------------------------------------------- 片上 L2（tile/DMA/后门共用）
  /* verilator lint_off PINCONNECTEMPTY */   // tile 写错误内部观测，暂不外报
  tpu_l2_window #(.MEM_LINES (L2_MEM_LINES), .NQ (DMA_QUEUES),
                  .BANKS (L2_BANKS)) u_l2 (
    .clk          (clk),
    .rst_n        (rst_n),
    .dma_wr_en    (dw_wr_en),
    .dma_wr_qid   (dw_wr_qid),
    .dma_wr_line  (dw_wr_line),
    .dma_wr_data  (dw_wr_data),
    .dma_wr_ovf   (dw_wr_ovf),
    .dma_rd_en    (dr_rd_en),
    .dma_rd_qid   (dr_rd_qid),
    .dma_rd_line  (dr_rd_line),
    .dma_rd_data  (dr_rd_data),
    .t_rd64_addr  (t_rd64_addr),
    .t_rd64_data  (t_rd64_data),
    .t_rd64b_addr (t_rd64b_addr),
    .t_rd64b_data (t_rd64b_data),
    .t_rd32_addr  (t_rd32_addr),
    .t_rd32_data  (t_rd32_data),
    .t_we         (t_we),
    .t_waddr      (t_waddr),
    .t_wdata      (t_wdata),
    .t_wstrb      (t_wstrb),
    .t_wr_err     (),
    .bb_we        (bb_we),
    .bb_re        (bb_re),
    .bb_addr      (bb_addr),
    .bb_wdata     (bb_wdata),
    .bb_wstrb     (bb_wstrb),
    .bb_rdata     (bb_rdata),
    .ecc_1bit_cnt (ecc_1bit_cnt),
    .ecc_2bit_cnt (ecc_2bit_cnt)
  );
  /* verilator lint_on PINCONNECTEMPTY */

  // ---------------------------------------------------------- DMA（多队列调度 + AXI4 主口）
  tpu_dma_sched #(.NCH (DMA_QUEUES), .OUTSTANDING (4)) u_dma (
    .clk          (clk),
    .rst_n        (rst_n),
    .cmd_start    (dma_start_v),
    .cmd_dir      (dma_dir_v),
    .cmd_host_addr(dma_host_v),
    .cmd_l2_line  (dma_line_v),
    .cmd_len      (dma_len_v),
    .ch_busy      (dma_busy_v),
    .ch_done      (dma_done_v),
    .ch_err       (dma_err_v),
    .ch_err_code  (dma_ec_v),
    .m_araddr    (m_araddr),
    .m_arlen     (m_arlen),
    .m_arvalid   (m_arvalid),
    .m_arready   (m_arready),
    .m_rdata     (m_rdata),
    .m_rresp     (m_rresp),
    .m_rlast     (m_rlast),
    .m_rvalid    (m_rvalid),
    .m_rready    (m_rready),
    .m_awaddr    (m_awaddr),
    .m_awlen     (m_awlen),
    .m_awvalid   (m_awvalid),
    .m_awready   (m_awready),
    .m_wdata     (m_wdata),
    .m_wstrb     (m_wstrb),
    .m_wlast     (m_wlast),
    .m_wvalid    (m_wvalid),
    .m_wready    (m_wready),
    .m_bresp     (m_bresp),
    .m_bvalid    (m_bvalid),
    .m_bready    (m_bready),
    .l2_wr_en    (dw_wr_en),
    .l2_wr_qid   (dw_wr_qid),
    .l2_wr_line  (dw_wr_line),
    .l2_wr_data  (dw_wr_data),
    .l2_wr_ovf   (dw_wr_ovf),
    .l2_rd_en    (dr_rd_en),
    .l2_rd_qid   (dr_rd_qid),
    .l2_rd_line  (dr_rd_line),
    .l2_rd_data  (dr_rd_data)
  );

endmodule
