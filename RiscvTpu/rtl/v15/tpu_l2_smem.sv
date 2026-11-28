//=============================================================================
// tpu_l2_smem.sv -- V1.5 片上 L2 SMEM（qid 分区 + SECDED ECC）
//
// 每条 64 B 行按 16 个 32-bit 字存放，每字独立 SECDED（7 bit 校验），
// 读时纠单比特/检出双比特并计数。队列按 qid 均分容量：第 q 个队列只能
// 访问 [q*PART, (q+1)*PART) 的行号；行号 >= PART 视为分区越界。
//
// 多 bank：行号按低 LOG2(BANKS) 位交错映射到 BANKS 个独立存储阵列，
// 每个 bank 的深度为 MEM_LINES/BANKS。三端口（写/整行读/单字读）逻辑不变，
// 交错映射便于综合时按 bank 布局布线并控制单块 RAM 深度。
//
// 端口说明：
//   * 主读口：整行 512-bit 组合读（DMA/tile 64 B 读）；
//   * 副读口：单字 32-bit 组合读（tile scale 读/仿真后门），不计 ECC 统计；
//   * 写口：整行 512-bit + 字节掩码，未选中的字节保持原值。
//
// 本模块只做存储与 ECC；填数/回写由 dma_engine 或测试后门驱动。
//=============================================================================
module tpu_l2_smem #(
  parameter int MEM_LINES = 4096,   // 总行数（需能被 NQ*BANKS 整除）
  parameter int NQ        = 4,
  parameter int BANKS     = 4       // 存储 bank 数（需为 2 的幂）
) (
  input  logic          clk,
  input  logic          rst_n,

  // ---------------------------------------------------------- 写口（DMA/后门/tile）
  input  logic          wr_en,
  input  logic [1:0]    wr_qid,
  input  logic [31:0]   wr_line,
  input  logic [511:0]  wr_data,
  input  logic [63:0]   wr_strb,
  output logic          wr_ovf,

  // ---------------------------------------------------------- 主读口（整行）
  input  logic          rd_en,
  input  logic [1:0]    rd_qid,
  input  logic [31:0]   rd_line,
  output logic [511:0]  rd_data,
  output logic          rd_ovf,

  // ---------------------------------------------------------- 第二整行读口（WPB=2）
  input  logic          rd2_en,
  input  logic [1:0]    rd2_qid,
  input  logic [31:0]   rd2_line,
  output logic [511:0]  rd2_data,
  output logic          rd2_ovf,

  // ---------------------------------------------------------- 副读口（单字）
  input  logic [1:0]    rd32_qid,
  input  logic [31:0]   rd32_line,
  input  logic [3:0]    rd32_word,
  output logic [31:0]   rd32_data,

  // ---------------------------------------------------------- ECC 状态
  output logic          ecc_1bit_pulse,
  output logic          ecc_2bit_pulse,
  output logic [31:0]   ecc_1bit_cnt,
  output logic [31:0]   ecc_2bit_cnt,

  // ---------------------------------------------------------- 故障注入
  input  logic          inj_en,
  input  logic [1:0]    inj_qid,
  input  logic [31:0]   inj_line,
  input  logic [3:0]    inj_word,
  input  logic [4:0]    inj_bit
);

  localparam int PART   = MEM_LINES / NQ;
  localparam int WPL    = 16;                 // 64 B / 4 B
  localparam int IDX_W  = $clog2(MEM_LINES);  // 行号索引位宽
  localparam int BANK_W = $clog2(BANKS);
  localparam int ROW_W  = IDX_W - BANK_W;
  localparam int ROWS   = MEM_LINES / BANKS;  // 每 bank 深度

  logic [31:0] mem_data [BANKS][ROWS][WPL];
  logic [6:0]  mem_ecc  [BANKS][ROWS][WPL];

  logic [IDX_W-1:0] abs_w, abs_r, abs_r2, abs_r32, abs_i;
  logic [BANK_W-1:0] bank_w, bank_r, bank_r2, bank_r32, bank_i;
  logic [ROW_W-1:0]  row_w, row_r, row_r2, row_r32, row_i;
  logic wr_ok, rd_ok, rd2_ok, inj_ok;

  always_comb begin
    abs_w   = IDX_W'(int'(wr_qid) * PART + int'(wr_line));
    abs_r   = IDX_W'(int'(rd_qid) * PART + int'(rd_line));
    abs_r2  = IDX_W'(int'(rd2_qid) * PART + int'(rd2_line));
    abs_r32 = IDX_W'(int'(rd32_qid) * PART + int'(rd32_line));
    abs_i   = IDX_W'(int'(inj_qid) * PART + int'(inj_line));
    wr_ok   = (wr_line  < 32'(PART));
    rd_ok   = (rd_line  < 32'(PART));
    rd2_ok  = (rd2_line < 32'(PART));
    inj_ok  = (inj_line < 32'(PART));
    // 行号低 BANK_W 位选 bank，高 ROW_W 位为该 bank 内的行
    bank_w  = abs_w[BANK_W-1:0];
    bank_r  = abs_r[BANK_W-1:0];
    bank_r2 = abs_r2[BANK_W-1:0];
    bank_r32= abs_r32[BANK_W-1:0];
    bank_i  = abs_i[BANK_W-1:0];
    row_w   = abs_w[IDX_W-1:BANK_W];
    row_r   = abs_r[IDX_W-1:BANK_W];
    row_r2  = abs_r2[IDX_W-1:BANK_W];
    row_r32 = abs_r32[IDX_W-1:BANK_W];
    row_i   = abs_i[IDX_W-1:BANK_W];
  end

  assign wr_ovf  = wr_en && !wr_ok;
  assign rd_ovf  = rd_en && !rd_ok;
  assign rd2_ovf = rd2_en && !rd2_ok;

  // 写数据按字节掩码与旧值合并（未选中字节保持）
  logic [511:0] wr_merged;
  always_comb begin
    for (int i = 0; i < WPL; i++) begin
      for (int b = 0; b < 4; b++) begin
        wr_merged[i*32 + b*8 +: 8] =
            wr_strb[i*4 + b] ? wr_data[i*32 + b*8 +: 8]
                             : mem_data[bank_w][row_w][i][b*8 +: 8];
      end
    end
  end

  // ---------------------------------------------------------------- ECC lanes
  logic [511:0] dec_data;
  logic [15:0]  corr, dbl;
  logic [6:0]   enc_code [WPL];

  generate
    for (genvar i = 0; i < WPL; i++) begin : g_lane
      tpu_ecc_secded u_ecc (
        .enc_data     (wr_merged[i*32 +: 32]),
        .enc_code     (enc_code[i]),
        .dec_data     (mem_data[bank_r][row_r][i]),
        .dec_code     (mem_ecc[bank_r][row_r][i]),
        .dec_data_out (dec_data[i*32 +: 32]),
        .dec_corrected(corr[i]),
        .dec_double   (dbl[i])
      );
    end
  endgenerate

  // 第二整行读口：独立 ECC 解码通道（WPB=2 时同拍读相邻两个权重块）
  logic [511:0] dec2_data;
  logic [15:0]  corr2, dbl2;
  generate
    for (genvar i = 0; i < WPL; i++) begin : g_lane2
      /* verilator lint_off PINCONNECTEMPTY */
      tpu_ecc_secded u_ecc2 (
        .enc_data     (32'd0),
        .enc_code     (),
        .dec_data     (mem_data[bank_r2][row_r2][i]),
        .dec_code     (mem_ecc[bank_r2][row_r2][i]),
        .dec_data_out (dec2_data[i*32 +: 32]),
        .dec_corrected(corr2[i]),
        .dec_double   (dbl2[i])
      );
      /* verilator lint_on PINCONNECTEMPTY */
    end
  endgenerate
  // 第二整行读口暂不计入 ECC 统计（主读口仍为唯一的统计口径）
  /* verilator lint_off UNUSEDSIGNAL */
  logic corr2_any, dbl2_any;
  assign corr2_any = |corr2;
  assign dbl2_any  = |dbl2;
  /* verilator lint_on UNUSEDSIGNAL */

  // 副读口：单独一条 ECC 解码通道
  /* verilator lint_off UNUSEDSIGNAL */
  logic [6:0]  enc_r32_dummy;
  logic [31:0] enc_r32_data_dummy;
  logic        corr_r32, dbl_r32;
  /* verilator lint_on UNUSEDSIGNAL */
  logic [31:0] rd32_word_data;

  /* verilator lint_off PINCONNECTEMPTY */   // 编码侧不参与读通路
  tpu_ecc_secded u_ecc_r32 (
    .enc_data     (32'd0),
    .enc_code     (),
    .dec_data     (mem_data[bank_r32][row_r32][int'(rd32_word)]),
    .dec_code     (mem_ecc[bank_r32][row_r32][int'(rd32_word)]),
    .dec_data_out (rd32_word_data),
    .dec_corrected(corr_r32),
    .dec_double   (dbl_r32)
  );
  /* verilator lint_on PINCONNECTEMPTY */

  assign rd32_data = (rd32_line < 32'(PART)) ? rd32_word_data : 32'd0;

  // ---------------------------------------------------------------- 读写
  always_ff @(posedge clk) begin
    if (wr_en && wr_ok) begin
      for (int i = 0; i < WPL; i++) begin
        mem_data[bank_w][row_w][i] <= wr_merged[i*32 +: 32];
        mem_ecc[bank_w][row_w][i]  <= enc_code[i];
      end
    end
    if (inj_en && inj_ok)
      mem_data[bank_i][row_i][int'(inj_word)] <=
          mem_data[bank_i][row_i][int'(inj_word)] ^ (32'd1 << inj_bit);
  end

  always_comb begin
    rd_data  = rd_ok  ? dec_data  : 512'd0;
    rd2_data = rd2_ok ? dec2_data : 512'd0;
  end

  // ---------------------------------------------------------------- ECC 统计
  always_comb begin
    ecc_1bit_pulse = rd_en && rd_ok && (|corr);
    ecc_2bit_pulse = rd_en && rd_ok && (|dbl);
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      ecc_1bit_cnt <= 32'd0;
      ecc_2bit_cnt <= 32'd0;
    end else begin
      if (rd_en && rd_ok && (|corr)) ecc_1bit_cnt <= ecc_1bit_cnt + 32'd1;
      if (rd_en && rd_ok && (|dbl))  ecc_2bit_cnt <= ecc_2bit_cnt + 32'd1;
    end
  end

endmodule
