//=============================================================================
// tpu_v2_top.sv -- V2 多 tile 阵列 + 共享 L2 + 简化 NoC
//
// 结构：
//   * 4 个 tpu_v2_tile 并列，各自带一片 1 MiB 私有 L2（合计 4 MiB）；
//   * 顶层另有一片 1 MiB 共享 L2（节点号 TILE_NUM），四 tile 均可经 NoC 访问；
//   * tpu_v2_noc：4 条命令槽位（虚通道），轮转仲裁，64 B flit 搬运，节点寻址；
//   * 描述符邮箱：CS2_DESC_ADDR/CS2_DESC_DATA 暂存 64 B 描述符，CS2_CMD 启动；
//   * NoC 命令邮箱：CS2_NOC_CFG/SRC/DST 配置槽位，CS2_NOC_GO 启动；
//   * V2 CSR：TILE_NUM / TILE_STATUS / TILE_PERF / NOC_STATUS / NOC_DONE / NOC_ERR。
//
// 调度语义：每个 tile 一个启动请求位，tile 空闲时派发（一拍 start 脉冲），
// 天然支持 4 条命令并发。GEMM 的 M/N 切分与跨 tile 依赖留待 WP5.3。
//
// 后门：ACT/TMEM/L2 三类后门共用一套总线，用 bd_tile 选择目标 tile；
// 共享 L2 有独立后门 sh_*，便于主机/测试直接预装载与回读。
//=============================================================================
module tpu_v2_top
  import tpu_v2_pkg::*;
#(
  parameter int TILE_NUM = TPU_V2_TILE_NUM,
  // WP2.4：tile 阵列维度（32×64 / 64×64），由调度器按此切分 work item
  parameter int TILE_M   = TPU_V2_TILE_M,
  parameter int TILE_N   = TPU_V2_TILE_N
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
  // ---------------------------------------------------------- tile L2 后门
  input  logic         bb_we,
  input  logic         bb_re,
  input  logic [31:0]  bb_addr,
  input  logic [31:0]  bb_wdata,
  input  logic [3:0]   bb_wstrb,
  output logic [31:0]  bb_rdata,
  // ---------------------------------------------------------- 共享 L2 后门
  input  logic         sh_we,
  input  logic         sh_re,
  input  logic [31:0]  sh_addr,
  input  logic [31:0]  sh_wdata,
  input  logic [3:0]   sh_wstrb,
  output logic [31:0]  sh_rdata,
  // ---------------------------------------------------------- 后门 tile 选择
  // 支持 TILE_NUM=1 的单 tile 配置（$clog2(1)=0，端口宽度至少 1 bit）
  input  logic [((TILE_NUM > 1) ? $clog2(TILE_NUM) : 1)-1:0] bd_tile,
  // ---------------------------------------------------------- 调试
  output logic [TILE_NUM-1:0]    dbg_busy,
  output logic [TILE_NUM*4-1:0]  dbg_state
);

  localparam int TILE_W = (TILE_NUM > 1) ? $clog2(TILE_NUM) : 1;
  localparam int SLOTS  = TPU_V2_NOC_SLOTS;
  localparam int NODES  = TILE_NUM + 1;
  localparam int SHNODE = TILE_NUM;              // 共享 L2 节点号 = tile 数
  localparam int JQ_W   = 2;                     // log2(JOBQ_DEPTH=4)
  localparam logic [31:0] SHAPE_W = 32'(TILE_M) | (32'(TILE_N) << 16);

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

  // ---------------------------------------------------------------- NoC 命令/节点
  logic [SLOTS-1:0]      noc_go;
  logic [SLOTS-1:0]      noc_bad;
  logic [SLOTS-1:0]      noc_done;
  logic [SLOTS-1:0]      noc_err;
  logic [SLOTS-1:0]      noc_active;
  logic [1:0]            noc_sel;
  logic [2:0]            noc_src_n [SLOTS];
  logic [2:0]            noc_dst_n [SLOTS];
  logic [15:0]           noc_len   [SLOTS];
  logic [31:0]           noc_src_a [SLOTS];
  logic [31:0]           noc_dst_a [SLOTS];

  logic [NODES-1:0]      n_rd_en;
  logic [NODES*32-1:0]   n_rd_line;
  logic [NODES*512-1:0]  n_rd_data;
  logic [NODES-1:0]      n_wr_en;
  logic [NODES*32-1:0]   n_wr_line;
  logic [NODES*512-1:0]  n_wr_data;

  // ---------------------------------------------------------------- 调度器作业邮箱
  logic [3:0]          sch_sel_word;
  logic [31:0]         sch_mem [16];
  logic                sch_start_req;
  logic                sch_busy;
  logic                sch_done_p;
  logic                sch_done_sticky;
  logic [7:0]          sch_err;
  logic [15:0]         sch_items_total, sch_items_done;
  logic [63:0]         sch_event_set;
  logic [63:0]         event_reg;
  logic [TILE_NUM-1:0] sch_start;
  logic [511:0]        sch_item_desc;
  logic [TILE_NUM*8-1:0] t_status_flat;
  logic [TILE_NUM-1:0]   t_busy_vec, t_done_vec;

  // ---------------------------------------------------------------- 多作业队列（WP5.4）
  logic [511:0]    jq_desc [JOBQ_DEPTH];
  logic [JQ_W-1:0] jq_head, jq_tail;
  logic [JQ_W:0]   jq_count;
  logic            jq_full_err;
  logic [7:0]      jq_done_cnt;
  logic            sched_start;
  logic [511:0]    sched_desc;

  // ---------------------------------------------------------------- 跨 cluster 同步（WP5.4）
  logic [TILE_NUM-1:0] sync_mask, sync_arrived;
  logic                sync_satisfied, sync_released;
  logic [7:0]          sync_ev;

  always_comb begin
    for (int i = 0; i < TILE_NUM; i++) begin
      t_status_flat[i*8 +: 8] = t_status[i];
      t_busy_vec[i]           = t_busy[i];
      t_done_vec[i]           = t_done[i];
    end
  end

  logic [511:0] sch_job_desc;
  always_comb begin
    for (int k = 0; k < 16; k++)
      sch_job_desc[k*32 +: 32] = sch_mem[k];
  end

  // ---------------------------------------------------------------- 调度器前端（直提 + 队列）
  logic jq_empty, jq_full, jq_fire;
  assign jq_empty = (jq_count == '0);
  assign jq_full  = (jq_count == (JQ_W+1)'(JOBQ_DEPTH));
  // 队列出队：有作业、调度器空闲、且本拍没有直提（直提优先）
  assign jq_fire    = !jq_empty && !sch_busy && !sch_start_req;
  assign sched_start = sch_start_req | jq_fire;
  assign sched_desc  = sch_start_req ? sch_job_desc : jq_desc[jq_head];

  // ---------------------------------------------------------------- 跨 cluster 同步
  logic [TILE_NUM-1:0] sync_arr_next;
  always_comb begin
    sync_arr_next = sync_arrived |
                    ((cfg_we && (cfg_addr == CS2_SYNC_ARR)) ? cfg_wdata[TILE_NUM-1:0]
                                                            : '0);
  end
  logic sync_done_now;
  assign sync_done_now = (sync_mask != '0) &&
                         ((sync_arr_next & sync_mask) == sync_mask) &&
                         !sync_satisfied;
  logic [63:0] sync_event_set;
  always_comb begin
    sync_event_set = 64'd0;
    if (sync_done_now && (sync_ev >= 8'd1) && (sync_ev < 8'd64))
      sync_event_set = 64'd1 << sync_ev[5:0];
  end

  // 描述符由 16 个字拼成 512 bit（V1 兼容前 64 B）
  always_comb begin
    for (int i = 0; i < TILE_NUM; i++)
      for (int k = 0; k < 16; k++)
        t_desc[i][k*32 +: 32] = sch_busy ? sch_item_desc[k*32 +: 32] : desc_mem[i][k];
  end

  // tile 空闲时把启动请求变成一拍 start 脉冲；调度器作业期间由调度器接管
  always_comb begin
    for (int i = 0; i < TILE_NUM; i++)
      t_start[i] = sch_busy ? sch_start[i] : (start_req[i] && !t_busy[i]);
  end

  // NoC 命令打包：字节地址 → 64 B 行号；非 64 B 对齐由 noc_bad 上报
  logic [SLOTS*4-1:0]   noc_cmd_src, noc_cmd_dst;
  logic [SLOTS*32-1:0]  noc_cmd_src_line, noc_cmd_dst_line;
  logic [SLOTS*16-1:0]  noc_cmd_len;

  always_comb begin
    for (int i = 0; i < SLOTS; i++) begin
      noc_cmd_src[i*4 +: 4]       = {1'b0, noc_src_n[i]};
      noc_cmd_dst[i*4 +: 4]       = {1'b0, noc_dst_n[i]};
      noc_cmd_src_line[i*32 +: 32] = noc_src_a[i] >> 6;
      noc_cmd_dst_line[i*32 +: 32] = noc_dst_a[i] >> 6;
      noc_cmd_len[i*16 +: 16]      = noc_len[i];
      noc_bad[i] = (noc_src_a[i][5:0] != 6'd0) || (noc_dst_a[i][5:0] != 6'd0);
    end
  end

  // ---------------------------------------------------------------- 命令/状态寄存器
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      desc_sel_tile <= '0;
      desc_sel_word <= 4'd0;
      start_req     <= '0;
      done_st       <= '0;
      noc_go        <= '0;
      noc_sel       <= 2'd0;
      for (int i = 0; i < TILE_NUM; i++) begin
        status_r[i] <= 8'd0;
        mac_r[i]    <= 64'd0;
      end
      for (int i = 0; i < TILE_NUM; i++)
        for (int k = 0; k < 16; k++)
          desc_mem[i][k] <= 32'd0;
      for (int i = 0; i < SLOTS; i++) begin
        noc_src_n[i] <= 3'd0;
        noc_dst_n[i] <= 3'd0;
        noc_len[i]   <= 16'd0;
        noc_src_a[i] <= 32'd0;
        noc_dst_a[i] <= 32'd0;
      end
      sch_sel_word    <= 4'd0;
      sch_start_req   <= 1'b0;
      sch_done_sticky <= 1'b0;
      event_reg       <= 64'd0;
      for (int k = 0; k < 16; k++)
        sch_mem[k] <= 32'd0;
      jq_head <= '0;
      jq_tail <= '0;
      jq_count <= '0;
      jq_full_err <= 1'b0;
      jq_done_cnt <= 8'd0;
      for (int k = 0; k < JOBQ_DEPTH; k++)
        jq_desc[k] <= 512'd0;
      sync_mask      <= '0;
      sync_arrived   <= '0;
      sync_satisfied <= 1'b0;
      sync_released  <= 1'b0;
      sync_ev        <= 8'd0;
    end else begin
      // 已派发的请求 / NoC 启动脉冲自动撤销
      for (int i = 0; i < TILE_NUM; i++)
        if (t_start[i]) start_req[i] <= 1'b0;
      noc_go        <= '0;
      sch_start_req <= 1'b0;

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
          CS2_NOC_CFG: begin
            noc_sel              <= cfg_wdata[1:0];
            noc_src_n[cfg_wdata[1:0]] <= cfg_wdata[6:4];
            noc_dst_n[cfg_wdata[1:0]] <= cfg_wdata[10:8];
            noc_len  [cfg_wdata[1:0]] <= cfg_wdata[31:16];
          end
          CS2_NOC_SRC: noc_src_a[noc_sel] <= cfg_wdata;
          CS2_NOC_DST: noc_dst_a[noc_sel] <= cfg_wdata;
          CS2_NOC_GO:  noc_go <= cfg_wdata[SLOTS-1:0];
          CS2_SCH_ADDR: sch_sel_word <= cfg_wdata[3:0];
          CS2_SCH_DATA: sch_mem[sch_sel_word] <= cfg_wdata;
          CS2_SCH_CMD: begin
            if (cfg_wdata[0]) begin
              sch_start_req   <= 1'b1;
              sch_done_sticky <= 1'b0;
            end
          end
          default: ;
        endcase
      end

      // ---------------------------------------------------------- 多作业队列
      begin
        logic push;
        logic [JQ_W:0] cnt_next;
        push     = cfg_we && (cfg_addr == CS2_SCH_PUSH) && cfg_wdata[0];
        cnt_next = jq_count;
        if (push) begin
          if (!jq_full) begin
            jq_desc[jq_tail] <= sch_job_desc;
            jq_tail          <= jq_tail + 1'b1;
            cnt_next          = cnt_next + 1'b1;
            jq_full_err      <= 1'b0;
          end else begin
            jq_full_err <= 1'b1;
          end
        end
        if (jq_fire) begin
          jq_head          <= jq_head + 1'b1;
          cnt_next          = cnt_next - 1'b1;
          sch_done_sticky  <= 1'b0;
        end
        jq_count <= cnt_next;
      end

      // ---------------------------------------------------------- 跨 cluster 同步
      if (cfg_we && (cfg_addr == CS2_SYNC_CFG)) begin
        sync_mask      <= cfg_wdata[TILE_NUM-1:0];
        sync_ev        <= cfg_wdata[15:8];
        sync_arrived   <= '0;
        sync_satisfied <= 1'b0;
        sync_released  <= 1'b0;
      end
      if (cfg_we && (cfg_addr == CS2_SYNC_ARR))
        sync_arrived <= sync_arr_next;
      if (sync_done_now)
        sync_satisfied <= 1'b1;
      if (cfg_we && (cfg_addr == CS2_SYNC_REL) && cfg_wdata[0]) begin
        sync_arrived   <= '0;
        sync_satisfied <= 1'b0;
        sync_released  <= 1'b1;
      end

      // 事件位图：主机写覆盖低 32 位；调度器完成 / 簇同步置位（按位或）
      event_reg <= ((cfg_we && (cfg_addr == CS2_EVENT))
                    ? {event_reg[63:32], cfg_wdata} : event_reg)
                   | sch_event_set | sync_event_set;

      // 调度器完成脉冲 → 粘滞完成位 + 累计完成作业数
      if (sch_done_p) begin
        sch_done_sticky <= 1'b1;
        if (jq_done_cnt != 8'hFF) jq_done_cnt <= jq_done_cnt + 8'd1;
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
  logic [31:0] noc_status_word;

  always_comb begin
    tile_status_word = 32'd0;
    for (int i = 0; i < TILE_NUM; i++)
      tile_status_word[i*8 +: 8] = {6'd0, (status_r[i] != 8'd0), t_busy[i]};
  end

  // [3:0] active / [7:4] done / [11:8] err / [12] busy
  assign noc_status_word = {19'd0, noc_err, noc_done, noc_active, (|noc_active)};

  // [0]busy [1]done [2]err [15:8]items_done [23:16]items_total
  logic [31:0] sch_status_word;
  assign sch_status_word = {8'd0, sch_items_total[7:0], sch_items_done[7:0],
                            5'd0, (sch_err != 8'd0), sch_done_sticky, sch_busy};

  // [7:0]count [8]full_err [15:9]depth [23:16]jobs_done [24]busy
  logic [31:0] sch_qstat_word;
  assign sch_qstat_word = {7'd0, sch_busy, jq_done_cnt, 7'(JOBQ_DEPTH),
                           jq_full_err, 5'd0, jq_count};

  // 跨 cluster 同步状态/配置
  logic [31:0] sync_cfg_word, sync_stat_word;
  always_comb begin
    sync_cfg_word = 32'd0;
    sync_cfg_word[TILE_NUM-1:0] = sync_mask;
    sync_cfg_word[15:8]         = sync_ev;

    sync_stat_word = 32'd0;
    sync_stat_word[TILE_NUM-1:0] = sync_arrived;
    sync_stat_word[8]   = sync_satisfied;
    sync_stat_word[9]   = sync_released;
    sync_stat_word[23:16] = sync_ev;
  end

  always_comb begin
    rdata_comb = 32'd0;
    case (cfg_addr)
      CS2_ID:        rdata_comb = V2_ID;
      // 版本号 [15:8] 为 tile 数，按实际参数反映（单 tile 构建不再谎报 4）
      CS2_VERSION:   rdata_comb = {V2_VERSION[31:16], 8'(TILE_NUM), V2_VERSION[7:0]};
      CS2_TILE_NUM:  rdata_comb = 32'(TILE_NUM);
      CS2_TILE_SHAPE: rdata_comb = SHAPE_W;
      CS2_TILE_STATUS: rdata_comb = tile_status_word;
      CS2_NOC_STATUS:  rdata_comb = noc_status_word;
      CS2_DESC_ADDR:   rdata_comb = {{(28-TILE_W){1'b0}}, desc_sel_tile, desc_sel_word};
      CS2_DESC_DATA:   rdata_comb = desc_mem[desc_sel_tile][desc_sel_word];
      CS2_CMD:         rdata_comb = 32'd0;      // 写触发，读 0
      CS2_DONE:        rdata_comb = {{(32-TILE_NUM){1'b0}}, done_st};
      CS2_NOC_CFG:     rdata_comb = {noc_len[noc_sel], 5'd0,
                                     noc_dst_n[noc_sel], 1'b0,
                                     noc_src_n[noc_sel], 1'b0, 1'b0, noc_sel};
      CS2_NOC_SRC:     rdata_comb = noc_src_a[noc_sel];
      CS2_NOC_DST:     rdata_comb = noc_dst_a[noc_sel];
      CS2_NOC_GO:      rdata_comb = 32'd0;      // 写触发，读 0
      CS2_NOC_DONE:    rdata_comb = {{(32-SLOTS){1'b0}}, noc_done};
      CS2_NOC_ERR:     rdata_comb = {{(32-SLOTS){1'b0}}, noc_err};
      CS2_SCH_ADDR:    rdata_comb = {28'd0, sch_sel_word};
      CS2_SCH_DATA:    rdata_comb = sch_mem[sch_sel_word];
      CS2_SCH_CMD:     rdata_comb = 32'd0;      // 写触发，读 0
      CS2_SCH_STATUS:  rdata_comb = sch_status_word;
      CS2_SCH_ERR:     rdata_comb = {24'd0, sch_err};
      CS2_SCH_ITEM:    rdata_comb = {sch_items_total, sch_items_done};
      CS2_EVENT:       rdata_comb = event_reg[31:0];
      CS2_SCH_QSTAT:   rdata_comb = sch_qstat_word;
      CS2_SCH_PUSH:    rdata_comb = 32'd0;      // 写触发，读 0
      CS2_SYNC_CFG:    rdata_comb = sync_cfg_word;
      CS2_SYNC_ARR:    rdata_comb = 32'd0;      // 写触发，读 0
      CS2_SYNC_STAT:   rdata_comb = sync_stat_word;
      CS2_SYNC_REL:    rdata_comb = 32'd0;      // 写触发，读 0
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

  // ---------------------------------------------------------------- tile L2 后门汇总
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

  // ---------------------------------------------------------------- NoC
  tpu_v2_noc #(.NODES (NODES), .SLOTS (SLOTS), .LINES (TPU_V2_SHARED_LINES))
  u_noc (
    .clk          (clk),
    .rst_n        (rst_n),
    .cmd_valid    (noc_go),
    .cmd_bad      (noc_bad),
    .cmd_src_node (noc_cmd_src),
    .cmd_dst_node (noc_cmd_dst),
    .cmd_src_line (noc_cmd_src_line),
    .cmd_dst_line (noc_cmd_dst_line),
    .cmd_len      (noc_cmd_len),
    .slot_done    (noc_done),
    .slot_err     (noc_err),
    .slot_active  (noc_active),
    .node_rd_en   (n_rd_en),
    .node_rd_line (n_rd_line),
    .node_rd_data (n_rd_data),
    .node_wr_en   (n_wr_en),
    .node_wr_line (n_wr_line),
    .node_wr_data (n_wr_data)
  );

  // ---------------------------------------------------------------- 共享 L2（节点 SHNODE）
  /* verilator lint_off PINCONNECTEMPTY */
  tpu_l2_window #(.MEM_LINES (TPU_V2_SHARED_LINES), .NQ (1),
                  .BANKS (TPU_V2_L2_BANKS)) u_shared (
    .clk          (clk),
    .rst_n        (rst_n),
    .dma_wr_en    (n_wr_en[SHNODE]),
    .dma_wr_qid   (2'd0),
    .dma_wr_line  (n_wr_line[SHNODE*32 +: 32]),
    .dma_wr_data  (n_wr_data[SHNODE*512 +: 512]),
    .dma_wr_ovf   (),
    .dma_rd_en    (n_rd_en[SHNODE]),
    .dma_rd_qid   (2'd0),
    .dma_rd_line  (n_rd_line[SHNODE*32 +: 32]),
    .dma_rd_data  (n_rd_data[SHNODE*512 +: 512]),
    .t_rd64_addr  (32'd0),
    .t_rd64_data  (),
    .t_rd64b_addr (32'd0),
    .t_rd64b_data (),
    .t_rd32_addr  (32'd0),
    .t_rd32_data  (),
    .t_we         (1'b0),
    .t_waddr      (32'd0),
    .t_wdata      (512'd0),
    .t_wstrb      (64'd0),
    .t_wr_err     (),
    .bb_we        (sh_we),
    .bb_re        (sh_re),
    .bb_addr      (sh_addr),
    .bb_wdata     (sh_wdata),
    .bb_wstrb     (sh_wstrb),
    .bb_rdata     (sh_rdata),
    .ecc_1bit_cnt (),
    .ecc_2bit_cnt ()
  );
  /* verilator lint_on PINCONNECTEMPTY */

  // ---------------------------------------------------------------- 调度器
  tpu_v2_sched #(.TILE_NUM (TILE_NUM), .TILE_M (TILE_M), .TILE_N (TILE_N)) u_sched (
    .clk         (clk),
    .rst_n       (rst_n),
    .job_start   (sched_start),
    .job_desc    (sched_desc),
    .event_in    (event_reg),
    .tile_busy   (t_busy_vec),
    .tile_done   (t_done_vec),
    .tile_status (t_status_flat),
    .busy        (sch_busy),
    .done_pulse  (sch_done_p),
    .err_code    (sch_err),
    .items_total (sch_items_total),
    .items_done  (sch_items_done),
    .event_set   (sch_event_set),
    .start       (sch_start),
    .item_desc   (sch_item_desc)
  );

  // ---------------------------------------------------------------- tile 阵列
  for (genvar i = 0; i < TILE_NUM; i++) begin : g_tile
    /* verilator lint_off PINCONNECTEMPTY */   // ECC 计数留待遥测增量
    tpu_v2_tile u_tile (
      .clk         (clk),
      .rst_n       (rst_n),
      .start       (t_start[i]),
      .desc        (t_desc[i]),
      .done        (t_done[i]),
      .status      (t_status[i]),
      .busy        (t_busy[i]),
      .mac_ops     (t_mac[i]),
      .n_rd_en     (n_rd_en[i]),
      .n_rd_line   (n_rd_line[i*32 +: 32]),
      .n_rd_data   (n_rd_data[i*512 +: 512]),
      .n_wr_en     (n_wr_en[i]),
      .n_wr_line   (n_wr_line[i*32 +: 32]),
      .n_wr_data   (n_wr_data[i*512 +: 512]),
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
