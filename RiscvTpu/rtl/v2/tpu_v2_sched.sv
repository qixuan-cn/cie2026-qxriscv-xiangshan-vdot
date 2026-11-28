//=============================================================================
// tpu_v2_sched.sv -- V2 tile 调度器（GEMM 切分 + 事件依赖 + barrier）
//
// 一条 GEMM(M,N,K) 按 TILE_M × TILE_N = 64 × 64 切分为 work item：
//   for mt in ceil(M/64):
//     for nt in ceil(N/64):
//       派发到当前空闲 tile（从上次位置轮转，保证无饥饿）
// 每个 work item 的描述符在作业描述符基础上改写：
//   m' = min(64, M-mt*64)              n' = min(64, N-nt*64)
//   a' = a + nt*64*lda                 （权重按列切）
//   scale' = scale + nt*64*srs_eff     （scale 表按列切）
//   c' = c + mt*64*(ldc>>2) + nt*64    （TMEM 按行列切）
//   b' = b + mt*64*ACT_BLOCKS          （ACT 按行切；受 ACT 容量约束）
//
// 事件/依赖（与 ar/08 §4.2 对齐）：
//   * 作业描述符 w14[7:0]  = wait_event_id（0xFF 表示不等待）；
//   * 作业描述符 w14[15:8] = set_event_id （0xFF 表示不置事件）；
//   * 作业完成时把 set_event_id 对应位置 1（由顶层并入事件位图）；
//   * 派发前要求 wait_event_id 对应位已置 1，否则停在 SCH_RUN 等待。
//
// barrier（OP_BAR）：等待事件（若有）满足且所有 tile 空闲后视为到达，
// 完成时同样可置事件。仅支持 GEMM 与 BAR 两类作业。
//
// 局限：本增量 M 切分受单 tile ACT 容量（ACT_NBLK=2048、每行 32 块）限制，
// 即 M ≤ 64 行；M 更大时作业直接以 E_SCH_ACT 失败，不做静默错误计算。
// 跨 tile 的 ACT/权重复制留待后续用 NoC 预取接入。
//=============================================================================
module tpu_v2_sched
  import tpu_pkg::*;
  import tpu_v2_pkg::*;
#(
  parameter int TILE_NUM = TPU_V2_TILE_NUM,
  parameter int TILE_M   = TPU_V2_TILE_M,
  parameter int TILE_N   = TPU_V2_TILE_N
)(
  input  logic         clk,
  input  logic         rst_n,
  // ---------------------------------------------------------- 作业提交
  input  logic         job_start,
  input  logic [511:0] job_desc,
  input  logic [63:0]  event_in,
  // ---------------------------------------------------------- tile 状态
  input  logic [TILE_NUM-1:0]   tile_busy,
  input  logic [TILE_NUM-1:0]   tile_done,
  input  logic [TILE_NUM*8-1:0] tile_status,
  // ---------------------------------------------------------- 状态/完成
  output logic         busy,
  output logic         done_pulse,
  output logic [7:0]   err_code,
  output logic [15:0]  items_total,
  output logic [15:0]  items_done,
  output logic [63:0]  event_set,
  // ---------------------------------------------------------- 派发
  output logic [TILE_NUM-1:0] start,
  output logic [511:0]        item_desc
);

  localparam int TM = TILE_M;
  localparam int TN = TILE_N;
  localparam int TW = (TILE_NUM > 1) ? $clog2(TILE_NUM) : 1;

  typedef enum logic [1:0] {
    SCH_IDLE, SCH_RUN, SCH_BAR
  } sched_state_t;

  sched_state_t state;

  // ---------------------------------------------------------------- 作业锁存
  logic [511:0] j_desc;
  logic [31:0]  j_m, j_n, j_k;
  logic [31:0]  j_a, j_b, j_c, j_lda, j_ldc, j_scale;
  logic [15:0]  j_srs;
  logic [1:0]   j_prec;
  logic [7:0]   j_wait, j_set;
  logic [15:0]  j_nt_cnt, j_total;

  // ---------------------------------------------------------------- 运行计数
  logic [15:0]         cur_mt, cur_nt, issued, done_cnt;
  logic [TILE_NUM-1:0] used;
  logic [TW-1:0]       rr;

  assign busy = (state != SCH_IDLE);

  // ---------------------------------------------------------------- work item 描述符
  logic [31:0] mt_off, nt_off, m_i, n_i, kb, srs_eff;
  logic [31:0] a_i, b_i, c_i, sc_i;

  always_comb begin
    mt_off = 32'(cur_mt) * 32'(TM);
    nt_off = 32'(cur_nt) * 32'(TN);
    m_i    = (j_m > mt_off + 32'(TM)) ? 32'(TM) : (j_m - mt_off);
    n_i    = (j_n > nt_off + 32'(TN)) ? 32'(TN) : (j_n - nt_off);
    kb     = (j_k + 32'd63) >> 6;
    srs_eff = (j_srs != 16'd0) ? 32'(j_srs) :
              (j_prec == 2'd0) ? (32'd4 + kb) : (32'd8 + 32'd4 * kb);
    a_i  = j_a + nt_off * j_lda;
    b_i  = j_b + mt_off * 32'(ACT_BLOCKS);
    c_i  = j_c + mt_off * (j_ldc >> 2) + nt_off;
    sc_i = j_scale + nt_off * srs_eff;
  end

  always_comb begin
    item_desc = j_desc;
    item_desc[63:32]    = m_i;              // w1 = M'
    item_desc[95:64]    = n_i;              // w2 = N'
    item_desc[159:128]  = a_i;              // w4 = 权重基址
    item_desc[191:160]  = b_i;              // w5 = ACT 基址
    item_desc[223:192]  = c_i;              // w6 = TMEM 基址
    item_desc[351:320]  = sc_i;             // w10 = scale 基址
    item_desc[383:352]  = 32'd0;            // w11 = next（禁用链式）
    item_desc[479:448]  = 32'd0;            // w14 = 事件控制（不下发）
  end

  // ---------------------------------------------------------------- 事件依赖
  // 0x00 与 0xFF 都视为"无依赖/不置事件"（兼容全 0 描述符）
  logic ev_ok;
  always_comb begin
    if ((j_wait == 8'd0) || (j_wait >= 8'd64))
      ev_ok = 1'b1;
    else
      ev_ok = event_in[j_wait[5:0]];
  end

  // ---------------------------------------------------------------- 空闲 tile 选择
  logic [TILE_NUM-1:0] free_vec, sel_onehot;
  logic [TW-1:0]       sel_idx;
  int                  scan;
  logic                found;

  always_comb begin
    for (int i = 0; i < TILE_NUM; i++)
      free_vec[i] = !tile_busy[i] && !used[i];

    sel_onehot = '0;
    sel_idx    = '0;
    found      = 1'b0;
    for (int k = 0; k < TILE_NUM; k++) begin
      scan = int'(rr) + k;
      if (scan >= TILE_NUM) scan = scan - TILE_NUM;
      if (!found && free_vec[scan]) begin
        found            = 1'b1;
        sel_onehot[scan] = 1'b1;
        sel_idx          = TW'(scan);
      end
    end
  end

  logic disp_en;
  always_comb
    disp_en = (state == SCH_RUN) && ev_ok && (issued < j_total) && found;

  assign start = disp_en ? sel_onehot : '0;

  // ---------------------------------------------------------------- 主状态机
  always_ff @(posedge clk or negedge rst_n) begin
    int done_next;
    int issued_next;
    int total32;
    int mt_cnt, nt_cnt;
    logic [7:0] err_tmp;

    if (!rst_n) begin
      state       <= SCH_IDLE;
      j_desc      <= 512'd0;
      j_m         <= 32'd0;
      j_n         <= 32'd0;
      j_k         <= 32'd0;
      j_a         <= 32'd0;
      j_b         <= 32'd0;
      j_c         <= 32'd0;
      j_lda       <= 32'd0;
      j_ldc       <= 32'd0;
      j_scale     <= 32'd0;
      j_srs       <= 16'd0;
      j_prec      <= 2'd0;
      j_wait      <= EV_NONE;
      j_set       <= EV_NONE;
      j_nt_cnt    <= 16'd0;
      j_total     <= 16'd0;
      cur_mt      <= 16'd0;
      cur_nt      <= 16'd0;
      issued      <= 16'd0;
      done_cnt    <= 16'd0;
      used        <= '0;
      rr          <= '0;
      done_pulse  <= 1'b0;
      err_code    <= 8'd0;
      items_total <= 16'd0;
      items_done  <= 16'd0;
      event_set   <= 64'd0;
    end else begin
      done_pulse <= 1'b0;
      event_set  <= 64'd0;

      case (state)
        // ---------------------------------------------------------- 空闲
        SCH_IDLE: begin
          if (job_start) begin
            j_desc  <= job_desc;
            j_prec  <= job_desc[21:20];
            j_m     <= job_desc[63:32];
            j_n     <= job_desc[95:64];
            j_k     <= job_desc[127:96];
            j_a     <= job_desc[159:128];
            j_b     <= job_desc[191:160];
            j_c     <= job_desc[223:192];
            j_lda   <= job_desc[255:224];
            j_ldc   <= job_desc[319:288];
            j_scale <= job_desc[351:320];
            j_srs   <= job_desc[495:480];
            j_wait  <= job_desc[455:448];
            j_set   <= job_desc[463:456];
            err_code <= 8'd0;
            cur_mt   <= 16'd0;
            cur_nt   <= 16'd0;
            issued   <= 16'd0;
            done_cnt <= 16'd0;
            used     <= '0;
            rr       <= '0;
            items_done <= 16'd0;

            mt_cnt = (int'(job_desc[63:32]) + TM - 1) / TM;
            nt_cnt = (int'(job_desc[95:64]) + TN - 1) / TN;
            total32 = mt_cnt * nt_cnt;
            err_tmp = 8'd0;

            if ((job_desc[7:0] != OP_GEMM) && (job_desc[7:0] != OP_BAR))
              err_tmp = E_SCH_OP;
            else if (job_desc[7:0] == OP_GEMM) begin
              if ((job_desc[63:32] == 32'd0) || (job_desc[95:64] == 32'd0) ||
                  (job_desc[127:96] == 32'd0) || (total32 > 65535))
                err_tmp = E_SCH_SHAPE;
              // M 切分要求 ACT 能放下全部行：b + M*ACT_BLOCKS ≤ ACT_NBLK
              else if ((job_desc[191:160] +
                        32'(job_desc[63:32]) * 32'(ACT_BLOCKS)) > 32'(ACT_NBLK))
                err_tmp = E_SCH_ACT;
            end

            if (err_tmp != 8'd0) begin
              err_code   <= err_tmp;
              items_total<= 16'd0;
              done_pulse <= 1'b1;
              state      <= SCH_IDLE;
            end else if (job_desc[7:0] == OP_BAR) begin
              items_total <= 16'd0;
              state       <= SCH_BAR;
            end else begin
              j_nt_cnt    <= 16'(nt_cnt);
              j_total     <= 16'(total32);
              items_total <= 16'(total32);
              state       <= SCH_RUN;
            end
          end
        end
        // ---------------------------------------------------------- 切分派发
        SCH_RUN: begin
          done_next   = int'(done_cnt);
          issued_next = int'(issued);

          // 回收完成项
          for (int i = 0; i < TILE_NUM; i++) begin
            if (used[i] && tile_done[i]) begin
              used[i]     <= 1'b0;
              done_next    = done_next + 1;
              if ((tile_status[i*8 +: 8] != 8'd0) && (err_code == 8'd0))
                err_code <= tile_status[i*8 +: 8];
            end
          end

          // 派发下一项
          if (ev_ok && (issued_next < int'(j_total)) && found) begin
            used[sel_idx] <= 1'b1;
            issued_next    = issued_next + 1;
            if (cur_nt + 16'd1 < j_nt_cnt) begin
              cur_nt <= cur_nt + 16'd1;
            end else begin
              cur_nt <= 16'd0;
              cur_mt <= cur_mt + 16'd1;
            end
            rr <= (sel_idx == TW'(TILE_NUM - 1)) ? TW'(0) : sel_idx + 1'b1;
          end

          done_cnt <= 16'(done_next);
          issued   <= 16'(issued_next);
          items_done <= 16'(done_next);

          if ((done_next == int'(j_total)) && (issued_next == int'(j_total))) begin
            if ((j_set != 8'd0) && (j_set < 8'd64)) event_set <= 64'd1 << j_set[5:0];
            done_pulse <= 1'b1;
            state      <= SCH_IDLE;
          end
        end
        // ---------------------------------------------------------- barrier
        SCH_BAR: begin
          if (ev_ok && (tile_busy == '0)) begin
            if ((j_set != 8'd0) && (j_set < 8'd64)) event_set <= 64'd1 << j_set[5:0];
            done_pulse <= 1'b1;
            state      <= SCH_IDLE;
          end
        end
        default: state <= SCH_IDLE;
      endcase

      // 忙时重复提交：记错误，不打断当前作业
      if (job_start && (state != SCH_IDLE))
        err_code <= E_SCH_BUSY;
    end
  end

endmodule
