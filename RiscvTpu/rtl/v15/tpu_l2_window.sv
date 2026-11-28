//=============================================================================
// tpu_l2_window.sv -- L2 SMEM 的 tile/DMA/后门三端口适配
//
// 把三类访问合并到 L2 的有限端口上：
//   * DMA 行口：512-bit 行读写（qid 分区由 DMA 命令给出）；
//   * tile 口：V1 的 64 B 读、32-bit 读、64 B 带掩码写（字节地址 → 行号）；
//   * 后门：仿真用 32-bit 字读写（映射到 qid 0 分区）。
//
// 地址映射：tile/后门地址按每队列窗口（PART 行 × 64 B）映射到 qid 0 分区，
// 非 64 B 对齐的 512-bit 访问、非 4 B 对齐的字访问、越界访问报错并返回 0。
//
// 端口共享约定（本版为串行使用）：tile 与 DMA 不同时访问 L2，仲裁优先级
// DMA > tile > 后门；后续接入真正并发时再替换为带仲裁的版本。
//=============================================================================
module tpu_l2_window #(
  parameter int MEM_LINES = 4096,
  parameter int NQ        = 4,
  parameter int BANKS     = 4
) (
  input  logic          clk,
  input  logic          rst_n,

  // ---------------------------------------------------------- DMA 行口
  input  logic          dma_wr_en,
  input  logic [1:0]    dma_wr_qid,
  input  logic [31:0]   dma_wr_line,
  input  logic [511:0]  dma_wr_data,
  output logic          dma_wr_ovf,
  input  logic          dma_rd_en,
  input  logic [1:0]    dma_rd_qid,
  input  logic [31:0]   dma_rd_line,
  output logic [511:0]  dma_rd_data,

  // ---------------------------------------------------------- tile 64 B 读
  input  logic [31:0]   t_rd64_addr,
  output logic [511:0]  t_rd64_data,

  // ---------------------------------------------------------- tile 64 B 读（第二口，WPB=2）
  input  logic [31:0]   t_rd64b_addr,
  output logic [511:0]  t_rd64b_data,

  // ---------------------------------------------------------- tile 32-bit 读
  input  logic [31:0]   t_rd32_addr,
  output logic [31:0]   t_rd32_data,

  // ---------------------------------------------------------- tile 64 B 写
  input  logic          t_we,
  input  logic [31:0]   t_waddr,
  input  logic [511:0]  t_wdata,
  input  logic [63:0]   t_wstrb,
  output logic          t_wr_err,

  // ---------------------------------------------------------- 仿真后门（32-bit 字）
  input  logic          bb_we,
  input  logic          bb_re,
  input  logic [31:0]   bb_addr,
  input  logic [31:0]   bb_wdata,
  input  logic [3:0]    bb_wstrb,
  output logic [31:0]   bb_rdata,

  // ---------------------------------------------------------- ECC 状态
  output logic [31:0]   ecc_1bit_cnt,
  output logic [31:0]   ecc_2bit_cnt
);

  localparam int PART  = MEM_LINES / NQ;
  localparam int IDX_W = $clog2(MEM_LINES);

  // ---------------------------------------------------------------- 地址解析
  logic [IDX_W-1:0] t64_idx, t64b_idx, t32_idx, tw_idx, bb_idx;
  logic t64_ok, t64b_ok, t32_ok, tw_ok, bb_ok;

  always_comb begin
    t64_idx  = IDX_W'(t_rd64_addr  >> 6);
    t64b_idx = IDX_W'(t_rd64b_addr >> 6);
    t32_idx  = IDX_W'(t_rd32_addr  >> 6);
    tw_idx   = IDX_W'(t_waddr      >> 6);
    bb_idx   = IDX_W'(bb_addr      >> 6);

    t64_ok  = (t_rd64_addr[5:0]  == 6'd0) && ((t_rd64_addr  >> 6) < 32'(PART));
    t64b_ok = (t_rd64b_addr[5:0] == 6'd0) && ((t_rd64b_addr >> 6) < 32'(PART));
    t32_ok  = (t_rd32_addr[1:0]  == 2'd0) && ((t_rd32_addr  >> 6) < 32'(PART));
    tw_ok   = (t_waddr[5:0]      == 6'd0) && ((t_waddr      >> 6) < 32'(PART));
    bb_ok   = (bb_addr[1:0]      == 2'd0) && ((bb_addr      >> 6) < 32'(PART));
  end

  // ---------------------------------------------------------------- 端口合并
  logic        wr_en, tile_wr, bb_wr;
  logic [1:0]  wr_qid;
  logic [31:0] wr_line;
  logic [511:0] wr_data;
  logic [63:0] wr_strb;

  logic        rd_en;
  logic [1:0]  rd_qid, rd32_qid;
  logic [31:0] rd_line, rd32_line;
  logic [3:0]  rd32_word;

  assign tile_wr = t_we && tw_ok;
  assign bb_wr   = bb_we && bb_ok;

  assign wr_en   = dma_wr_en | tile_wr | bb_wr;
  assign wr_qid  = dma_wr_en ? dma_wr_qid : 2'd0;
  assign wr_line = dma_wr_en ? dma_wr_line
                             : (tile_wr ? 32'(tw_idx) : 32'(bb_idx));
  assign wr_data = dma_wr_en ? dma_wr_data
                             : (tile_wr ? t_wdata : {16{bb_wdata}});
  assign wr_strb = dma_wr_en ? {64{1'b1}}
                             : (tile_wr ? t_wstrb : bb_strb64);

  // 后门 4-bit 字节掩码映射到目标字的 4 个字节位置
  logic [63:0] bb_strb64;
  logic [5:0]  bb_shift;
  assign bb_shift = {bb_addr[5:2], 2'b00};
  always_comb begin
    bb_strb64 = 64'd0;
    for (int b = 0; b < 4; b++) begin
      bb_strb64[bb_shift + 6'(b)] = bb_wstrb[b];
    end
  end

  assign t_wr_err = t_we && !tw_ok;

  // 主读口：DMA 优先，否则服务 tile 的 64 B 读
  assign rd_en   = dma_rd_en;
  assign rd_qid  = dma_rd_en ? dma_rd_qid : 2'd0;
  assign rd_line = dma_rd_en ? dma_rd_line : 32'(t64_idx);

  // 副读口：后门优先，否则服务 tile 的 32-bit 读
  assign rd32_qid  = 2'd0;
  assign rd32_line = bb_re ? 32'(bb_idx) : 32'(t32_idx);
  assign rd32_word = bb_re ? bb_addr[5:2]   : t_rd32_addr[5:2];

  // ---------------------------------------------------------------- L2 实例
  logic        l2_wr_ovf;
  logic [511:0] l2_rd_data, l2_rd2_data;
  logic [31:0]  l2_rd32_data;

  /* verilator lint_off PINCONNECTEMPTY */
  tpu_l2_smem #(.MEM_LINES (MEM_LINES), .NQ (NQ), .BANKS (BANKS)) u_l2 (
    .clk          (clk),
    .rst_n        (rst_n),
    .wr_en        (wr_en),
    .wr_qid       (wr_qid),
    .wr_line      (wr_line),
    .wr_data      (wr_data),
    .wr_strb      (wr_strb),
    .wr_ovf       (l2_wr_ovf),
    .rd_en        (rd_en),
    .rd_qid       (rd_qid),
    .rd_line      (rd_line),
    .rd_data      (l2_rd_data),
    .rd_ovf       (),
    .rd2_en       (1'b0),
    .rd2_qid      (2'd0),
    .rd2_line     (32'(t64b_idx)),
    .rd2_data     (l2_rd2_data),
    .rd2_ovf      (),
    .rd32_qid     (rd32_qid),
    .rd32_line    (rd32_line),
    .rd32_word    (rd32_word),
    .rd32_data    (l2_rd32_data),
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

  assign dma_wr_ovf = l2_wr_ovf;
  assign dma_rd_data = l2_rd_data;
  assign t_rd64_data  = t64_ok  ? l2_rd_data  : 512'd0;
  assign t_rd64b_data = t64b_ok ? l2_rd2_data : 512'd0;
  assign t_rd32_data = t32_ok ? l2_rd32_data : 32'd0;
  assign bb_rdata    = bb_ok ? l2_rd32_data : 32'd0;

endmodule
