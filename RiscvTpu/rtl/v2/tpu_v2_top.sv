//=============================================================================
// tpu_v2_top.sv -- V2 多 tile 阵列骨架（4 × tile + 私有 L2 分片 + 命令邮箱）
//
// 结构（本增量）：
//   * 4 个 tpu_v2_tile 并列，各自带一片 1 MiB L2（合计 4 MiB）；
//   * 描述符邮箱：CS2_DESC_ADDR/CS2_DESC_DATA 暂存 64 B 描述符，
//     CS2_CMD 按位启动对应 tile，CS2_DONE 汇报完成；
//   * V2 CSR：TILE_NUM / TILE_STATUS / TILE_PERF / NOC_STATUS。
//
// 调度语义：每个 tile 一个启动请求位，tile 空闲时派发（一拍 start 脉冲），
// 天然支持 4 条命令并发。GEMM 的 M/N 切分与跨 tile 依赖留待 WP5.3。
//
// 后门：ACT/TMEM/L2 三类后门共用一套总线，用 bd_tile 选择目标 tile，
// 便于仿真与 DFT 逐 tile 预装载/回读。
//=============================================================================
module tpu_v2_top
  import tpu_v2_pkg::*;
#(
  parameter int TILE_NUM = TPU_V2_TILE_NUM
)(
  input  logic         clk,
  input  logic         rst_n,
  // ---------------------------------------------------------- BAR0 寄存器侧
  input  logic         cfg_we,
  input  logic         cfg_re,
  input  logic [11:0]  cfg_addr,
  input  logic [31:0]  cfg_wdata,
  output logic [31:0]  cfg_rdata,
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
  // ---------------------------------------------------------- L2 后门
  input  logic         bb_we,
  input  logic         bb_re,
  input  logic [31:0]  bb_addr,
  input  logic [31:0]  bb_wdata,
  input  logic [3:0]   bb_wstrb,
  output logic [31:0]  bb_rdata,
  // ---------------------------------------------------------- 后门 tile 选择
  input  logic [$clog2(TILE_NUM)-1:0] bd_tile,
  // ---------------------------------------------------------- 调试
  output logic [TILE_NUM-1:0]    dbg_busy,
  output logic [TILE_NUM*4-1:0]  dbg_state
);

  localparam int TILE_W = (TILE_NUM > 1) ? $clog2(TILE_NUM) : 1;

  // ---------------------------------------------------------------- tile 侧信号
  logic          t_start [TILE_NUM];
  logic          t_done  [TILE_NUM];
  logic          t_busy  [TILE_NUM];
  logic [7:0]    t_status[TILE_NUM];
  logic [63:0]   t_mac   [TILE_NUM];
  logic [3:0]    t_dbg   [TILE_NUM];
  logic [511:0]  t_desc  [TILE_NUM];
  logic [31:0]   t_tm_rd [TILE_NUM];
  logic [31:0]   t_bb_rd [TILE_NUM];

  // ---------------------------------------------------------------- 命令邮箱
  logic [TILE_W-1:0] desc_sel_tile;
  logic [3:0]        desc_sel_word;
  logic [31:0]       desc_mem [TILE_NUM][16];
  logic [TILE_NUM-1:0] start_req;
  logic [TILE_NUM-1:0] done_st;
  logic [7:0]          status_r [TILE_NUM];
  logic [63:0]         mac_r    [TILE_NUM];

  // 描述符由 16 个字拼成 512 bit（V1 兼容前 64 B）
  always_comb begin
    for (int i = 0; i < TILE_NUM; i++)
      for (int k = 0; k < 16; k++)
        t_desc[i][k*32 +: 32] = desc_mem[i][k];
  end

  // tile 空闲时把启动请求变成一拍 start 脉冲
  always_comb begin
    for (int i = 0; i < TILE_NUM; i++)
      t_start[i] = start_req[i] && !t_busy[i];
  end

  // ---------------------------------------------------------------- 命令/状态寄存器
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      desc_sel_tile <= '0;
      desc_sel_word <= 4'd0;
      start_req     <= '0;
      done_st       <= '0;
      for (int i = 0; i < TILE_NUM; i++) begin
        status_r[i] <= 8'd0;
        mac_r[i]    <= 64'd0;
      end
      for (int i = 0; i < TILE_NUM; i++)
        for (int k = 0; k < 16; k++)
          desc_mem[i][k] <= 32'd0;
    end else begin
      // 已派发的请求自动撤销
      for (int i = 0; i < TILE_NUM; i++)
        if (t_start[i]) start_req[i] <= 1'b0;

      if (cfg_we) begin
        case (cfg_addr)
          CS2_DESC_ADDR: begin
            desc_sel_tile <= cfg_wdata[4 +: TILE_W];
            desc_sel_word <= cfg_wdata[3:0];
          end
          CS2_DESC_DATA: begin
            desc_mem[desc_sel_tile][desc_sel_word] <= cfg_wdata;
          end
          CS2_CMD: begin
            for (int i = 0; i < TILE_NUM; i++)
              if (cfg_wdata[i]) begin
                start_req[i] <= 1'b1;
                done_st[i]   <= 1'b0;
              end
          end
          default: ;
        endcase
      end

      // 完成时锁存状态与 MAC 计数
      for (int i = 0; i < TILE_NUM; i++)
        if (t_done[i]) begin
          status_r[i] <= t_status[i];
          mac_r[i]    <= t_mac[i];
          done_st[i]  <= 1'b1;
        end
    end
  end

  // ---------------------------------------------------------------- CSR 读
  logic [31:0] rdata_comb;
  logic [31:0] tile_status_word;

  always_comb begin
    tile_status_word = 32'd0;
    for (int i = 0; i < TILE_NUM; i++)
      tile_status_word[i*8 +: 8] = {6'd0, (status_r[i] != 8'd0), t_busy[i]};
  end

  always_comb begin
    rdata_comb = 32'd0;
    case (cfg_addr)
      CS2_ID:        rdata_comb = V2_ID;
      CS2_VERSION:   rdata_comb = V2_VERSION;
      CS2_TILE_NUM:  rdata_comb = 32'(TILE_NUM);
      CS2_TILE_STATUS: rdata_comb = tile_status_word;
      CS2_NOC_STATUS:  rdata_comb = 32'd0;      // 本增量未接 NoC
      CS2_DESC_ADDR:   rdata_comb = {26'd0, desc_sel_tile, desc_sel_word};
      CS2_DESC_DATA:   rdata_comb = desc_mem[desc_sel_tile][desc_sel_word];
      CS2_CMD:         rdata_comb = 32'd0;      // 写触发，读 0
      CS2_DONE:        rdata_comb = {{(32-TILE_NUM){1'b0}}, done_st};
      default: begin
        for (int i = 0; i < TILE_NUM; i++) begin
          if (cfg_addr == CS2_TILE_PERF + 12'(4*i))
            rdata_comb = mac_r[i][31:0];
          if (cfg_addr == CS2_TILE_ERR + 12'(4*i))
            rdata_comb = 32'(status_r[i]);
        end
      end
    endcase
  end

  assign cfg_rdata = cfg_re ? rdata_comb : 32'd0;

  // ---------------------------------------------------------------- 后门/调试汇总
  always_comb begin
    tm_h_rdata = t_tm_rd[bd_tile];
    bb_rdata   = t_bb_rd[bd_tile];
  end

  always_comb begin
    for (int i = 0; i < TILE_NUM; i++) begin
      dbg_busy[i]               = t_busy[i];
      dbg_state[i*4 +: 4]       = t_dbg[i];
    end
  end

  // ---------------------------------------------------------------- tile 阵列
  for (genvar i = 0; i < TILE_NUM; i++) begin : g_tile
    /* verilator lint_off PINCONNECTEMPTY */   // 无 DMA；ECC 计数留待遥测增量
    tpu_v2_tile u_tile (
      .clk         (clk),
      .rst_n       (rst_n),
      .start       (t_start[i]),
      .desc        (t_desc[i]),
      .done        (t_done[i]),
      .status      (t_status[i]),
      .busy        (t_busy[i]),
      .mac_ops     (t_mac[i]),
      .act_h_we    (act_h_we  && (bd_tile == TILE_W'(i))),
      .act_h_idx   (act_h_idx),
      .act_h_off   (act_h_off),
      .act_h_data  (act_h_data),
      .tm_h_we     (tm_h_we   && (bd_tile == TILE_W'(i))),
      .tm_h_addr   (tm_h_addr),
      .tm_h_data   (tm_h_data),
      .tm_h_rdata  (t_tm_rd[i]),
      .bb_we       (bb_we     && (bd_tile == TILE_W'(i))),
      .bb_re       (bb_re     && (bd_tile == TILE_W'(i))),
      .bb_addr     (bb_addr),
      .bb_wdata    (bb_wdata),
      .bb_wstrb    (bb_wstrb),
      .bb_rdata    (t_bb_rd[i]),
      .dbg_state   (t_dbg[i])
    );
    /* verilator lint_on PINCONNECTEMPTY */
  end

endmodule
