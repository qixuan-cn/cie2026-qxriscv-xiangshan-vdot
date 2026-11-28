//=============================================================================
// tpu_axil_sim_top.sv -- AXI4-Lite → CSR 桥的仿真外壳
//
// 组成：tpu_axil_cfg + tpu_v15_csr。用于验证 BAR0 访问路径（握手、读写、
// 越界 SLVERR）与寄存器语义；不接 tile 执行单元。
//=============================================================================
module tpu_axil_sim_top
  import tpu_v15_pkg::*;
(
  input  logic        clk,
  input  logic        rst_n,

  input  logic [31:0] s_awaddr,
  input  logic        s_awvalid,
  output logic        s_awready,
  input  logic [31:0] s_wdata,
  input  logic [3:0]  s_wstrb,
  input  logic        s_wvalid,
  output logic        s_wready,
  output logic [1:0]  s_bresp,
  output logic        s_bvalid,
  input  logic        s_bready,
  input  logic [31:0] s_araddr,
  input  logic        s_arvalid,
  output logic        s_arready,
  output logic [31:0] s_rdata,
  output logic [1:0]  s_rresp,
  output logic        s_rvalid,
  input  logic        s_rready
);

  logic        cfg_we, cfg_re;
  logic [11:0] cfg_addr;
  logic [31:0] cfg_wdata, cfg_rdata;

  tpu_axil_cfg u_axil (
    .clk       (clk),
    .rst_n     (rst_n),
    .s_awaddr  (s_awaddr),
    .s_awvalid (s_awvalid),
    .s_awready (s_awready),
    .s_wdata   (s_wdata),
    .s_wstrb   (s_wstrb),
    .s_wvalid  (s_wvalid),
    .s_wready  (s_wready),
    .s_bresp   (s_bresp),
    .s_bvalid  (s_bvalid),
    .s_bready  (s_bready),
    .s_araddr  (s_araddr),
    .s_arvalid (s_arvalid),
    .s_arready (s_arready),
    .s_rdata   (s_rdata),
    .s_rresp   (s_rresp),
    .s_rvalid  (s_rvalid),
    .s_rready  (s_rready),
    .cfg_we    (cfg_we),
    .cfg_re    (cfg_re),
    .cfg_addr  (cfg_addr),
    .cfg_wdata (cfg_wdata),
    .cfg_rdata (cfg_rdata)
  );

  /* verilator lint_off PINCONNECTEMPTY */
  tpu_v15_csr u_csr (
    .clk        (clk),
    .rst_n      (rst_n),
    .cfg_we     (cfg_we),
    .cfg_re     (cfg_re),
    .cfg_addr   (cfg_addr),
    .cfg_wdata  (cfg_wdata),
    .cfg_rdata  (cfg_rdata),
    .sq_base_o  (),
    .sq_size_o  (),
    .sq_tail_o  (),
    .cq_base_o  (),
    .cq_size_o  (),
    .cq_head_o  (),
    .ctrl_en_o  (),
    .irq_en_o   (),
    .irq_mask_o (),
    .err_irq_en_o (),
    .err_pend_o   (),
    .irq_vec_o    (),
    .irq_valid_o  (),
    .err_clear_o(),
    .irq_clear_o(),
    .dma_start_o (),
    .dma_dir_o   (),
    .dma_qid_o   (),
    .dma_src_o   (),
    .dma_dst_o   (),
    .dma_len_o   (),
    .dma_busy_i  (1'b0),
    .dma_done_i  (1'b0),
    .dma_err_i   (1'b0),
    .dma_err_code_i (8'd0),
    .sq_head_i  ('0),
    .cq_tail_i  ('0),
    .q_busy_i   ('0),
    .q_irq_i    ('0),
    .err_code_i (8'd0),
    .icount_i   (32'd0),
    .cycles_i   (64'd0),
    .overlap_cyc_i (32'd0),
    .ecc_1bit_cnt_i (32'd0),
    .ecc_2bit_cnt_i (32'd0)
  );
  /* verilator lint_on PINCONNECTEMPTY */

endmodule
