//=============================================================================
// tpu_v2_tile.sv -- V2 单个 tile（V1 tile 引擎 + 私有 L2 分片）
//
// 组成：tpu_tile_adapter（描述符注入 + 完成/状态映射）
//       + tpu_l2_window（每 tile 私有 1 MiB，单 qid 分区）。
//
// 端口语义：
//   * start/desc/done/status/busy/mac_ops：与 V1.5 适配层一致，由顶层调度；
//   * act_h_*/tm_h_*：tile 内 ACT/TMEM 后门，顶层按 tile 选择路由；
//   * bb_*：本 tile L2 的 32-bit 字后门（预装载/回读，仿真与 DFT 用）；
//   * n_rd_*/n_wr_*：本 tile L2 分片的 64 B 行口，接顶层 NoC（跨 tile 搬运）；
//   * dbg_state：V1 前端状态，便于多 tile 并发调试。
//
// tile 引擎仍按零延迟存储器使用本分片；跨分片访问不经引擎地址空间，而由
// NoC 以显式 64 B flit 命令搬运（避免改动 V1 数据通路的时序假设）。
//=============================================================================
module tpu_v2_tile
  import tpu_v2_pkg::*;
(
  input  logic         clk,
  input  logic         rst_n,
  // ---------------------------------------------------------- 命令/完成
  input  logic         start,
  input  logic [511:0] desc,
  output logic         done,
  output logic [7:0]   status,
  output logic         busy,
  output logic [63:0]  mac_ops,
  // ---------------------------------------------------------- NoC 节点行口
  input  logic         n_rd_en,
  input  logic [31:0]  n_rd_line,
  output logic [511:0] n_rd_data,
  input  logic         n_wr_en,
  input  logic [31:0]  n_wr_line,
  input  logic [511:0] n_wr_data,
  // ---------------------------------------------------------- ACT 后门
  input  logic         act_h_we,
  input  logic [10:0]  act_h_idx,
  input  logic [3:0]   act_h_off,
  input  logic [63:0]  act_h_data,
  // ---------------------------------------------------------- TMEM 后门
  input  logic         tm_h_we,
  input  logic [13:0]  tm_h_addr,
  input  logic [31:0]  tm_h_data,
  output logic [31:0]  tm_h_rdata,
  // ---------------------------------------------------------- 本 tile L2 后门
  input  logic         bb_we,
  input  logic         bb_re,
  input  logic [31:0]  bb_addr,
  input  logic [31:0]  bb_wdata,
  input  logic [3:0]   bb_wstrb,
  output logic [31:0]  bb_rdata,
  // ---------------------------------------------------------- 调试
  output logic [3:0]   dbg_state
);

  // tile ↔ 本分片 L2
  logic [31:0]  t_rd64_addr, t_rd64b_addr, t_rd32_addr, t_waddr;
  logic [511:0] t_rd64_data, t_rd64b_data, t_wdata;
  logic [31:0]  t_rd32_data;
  logic         t_we;
  logic [63:0]  t_wstrb;
  /* verilator lint_off UNUSEDSIGNAL */   // 非 64 B 对齐/越界写错误，本增量不对外上报
  logic         t_wr_err;
  /* verilator lint_on UNUSEDSIGNAL */

  tpu_tile_adapter u_adapter (
    .clk         (clk),
    .rst_n       (rst_n),
    .start       (start),
    .desc        (desc),
    .done        (done),
    .status      (status),
    .busy        (busy),
    .mac_ops     (mac_ops),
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
    .dbg_state   (dbg_state)
  );

  /* verilator lint_off PINCONNECTEMPTY */   // ECC 计数留待遥测增量接入
  tpu_l2_window #(.MEM_LINES (TPU_V2_L2_LINES), .NQ (1),
                  .BANKS (TPU_V2_L2_BANKS)) u_l2 (
    .clk          (clk),
    .rst_n        (rst_n),
    .dma_wr_en    (n_wr_en),
    .dma_wr_qid   (2'd0),
    .dma_wr_line  (n_wr_line),
    .dma_wr_data  (n_wr_data),
    .dma_wr_ovf   (),
    .dma_rd_en    (n_rd_en),
    .dma_rd_qid   (2'd0),
    .dma_rd_line  (n_rd_line),
    .dma_rd_data  (n_rd_data),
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
    .t_wr_err     (t_wr_err),
    .bb_we        (bb_we),
    .bb_re        (bb_re),
    .bb_addr      (bb_addr),
    .bb_wdata     (bb_wdata),
    .bb_wstrb     (bb_wstrb),
    .bb_rdata     (bb_rdata),
    .ecc_1bit_cnt (),
    .ecc_2bit_cnt ()
  );
  /* verilator lint_on PINCONNECTEMPTY */

endmodule
