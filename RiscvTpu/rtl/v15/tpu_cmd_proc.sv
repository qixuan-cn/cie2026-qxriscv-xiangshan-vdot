//=============================================================================
// tpu_cmd_proc.sv -- V1.5 命令处理器：SQ/CQ 多队列 + 描述符取指 + 派发
//
// 依据 ar/07 §5/§7.1：
//   C_IDLE → C_FETCH_SQ → C_DECODE → C_FETCH_DESC → C_CHECK
//          → C_DISPATCH → C_WAIT → C_COMPLETE → C_IDLE，错误走 C_ERR。
// 队列仲裁：从上次服务队列的下一条开始轮转（round-robin），避免低编号队列饿死。
// 主机内存经 hm_rd/hm_wr 简单主口访问（V1.5 第一切片；后续接 dma_engine 的 AXI4）。
//=============================================================================
module tpu_cmd_proc
  import tpu_v15_pkg::*;
#(
  // A27：1 = 开启"同队列一深预取 + DMA/计算重叠"；0 = 原有严格串行语义（逐拍等价）
  parameter bit PREFETCH = 1'b0
)
(
  input  logic                        clk,
  input  logic                        rst_n,
  // ---------------------------------------------------------- 配置（来自 CSR）
  input  logic [DMA_QUEUES*32-1:0]    sq_base,
  input  logic [DMA_QUEUES*32-1:0]    sq_size,
  input  logic [DMA_QUEUES*32-1:0]    sq_tail,
  input  logic [DMA_QUEUES*32-1:0]    cq_base,
  input  logic [DMA_QUEUES*32-1:0]    cq_size,
  input  logic [DMA_QUEUES*32-1:0]    cq_head,
  input  logic                        ctrl_en,
  input  logic [DMA_QUEUES-1:0]       irq_mask,
  input  logic                        err_clear,
  input  logic                        irq_clear_all,
  // ---------------------------------------------------------- 状态（给 CSR）
  output logic [DMA_QUEUES*32-1:0]    sq_head,
  output logic [DMA_QUEUES*32-1:0]    cq_tail,
  output logic [DMA_QUEUES-1:0]       q_busy,
  output logic [DMA_QUEUES-1:0]       q_irq,
  output logic [7:0]                  err_code,
  output logic [31:0]                 icount,
  output logic [63:0]                 cycles,
  output logic [31:0]                 overlap_cyc,   // 预取 DMA 与 tile 重叠周期数
  // ---------------------------------------------------------- 主机内存主口
  output logic                        hm_rd_req,
  output logic [ADDR_W-1:0]           hm_rd_addr,
  /* verilator lint_off UNUSEDSIGNAL */  // 128 B 描述符前 64 B + x0/x1.fmt/x2，其余保留
  input  logic [DESC_W-1:0]           hm_rd_data,
  /* verilator lint_on UNUSEDSIGNAL */
  input  logic                        hm_rd_ack,
  output logic                        hm_wr_req,
  output logic [ADDR_W-1:0]           hm_wr_addr,
  output logic [127:0]                hm_wr_data,
  output logic [15:0]                 hm_wr_strb,
  input  logic                        hm_wr_ack,
  // ---------------------------------------------------------- tile 派发
  output logic                        tile_start,
  output logic [7:0]                  tile_op,
  output logic [511:0]                tile_desc,
  output logic [1:0]                  tile_qid,
  output logic [23:0]                 tile_seq,
  output logic [31:0]                 tile_cookie,
  input  logic                        tile_done,
  input  logic [7:0]                  tile_status,
  // ---------------------------------------------------------- DMA 派发（OP_DMA）
  output logic                        dma_start,   // 电平请求，保持到 dma_ack
  output logic                        dma_dir,     // 0: 主机→L2, 1: L2→主机
  output logic [1:0]                  dma_qid,
  output logic [31:0]                 dma_src,     // 主机字节地址
  output logic [31:0]                 dma_dst,     // L2 行号
  output logic [31:0]                 dma_len,     // 字节数
  input  logic                        dma_ack,     // 仲裁授予（引擎空闲且无 CSR 抢先）
  input  logic                        dma_done,
  input  logic                        dma_err,
  input  logic [7:0]                  dma_err_code,
  // ---------------------------------------------------------- 调试
  output logic [3:0]                  dbg_state
);

  logic [3:0]                state;
  logic [1:0]                cur_q;

  // SQ 条目（只保留实际使用的切片，避免无用位告警）
  logic [7:0]                sq_op_r;
  logic [31:0]               sq_desc_lo_r;
  logic [15:0]               sq_desc_hi_r;
  logic [31:0]               sq_size_r;
  logic [31:0]               sq_cookie_r;
  logic [23:0]               sq_seq_r;

  // 描述符（前 64 B + x0/x1.fmt/x2）
  logic [511:0]              desc_lo;
  logic [31:0]               x0_r, x2_r;
  logic [7:0]                x1_fmt_r;

  logic [47:0]               cur_desc_addr;
  logic [31:0]               cur_size;
  logic [31:0]               cur_cookie;
  logic [23:0]               cur_seq;

  logic [DMA_QUEUES*32-1:0]  sq_head_r, cq_tail_r;
  logic [DMA_QUEUES-1:0]     q_irq_r;
  logic [DMA_QUEUES-1:0]     q_busy_c;
  logic [7:0]                err_code_r;
  logic [31:0]               icount_r;
  logic [63:0]               cycles_r;
  logic [15:0]               wait_cnt;

  logic                      rd_issued, wr_issued;
  logic [47:0]               wr_addr_r;
  logic [127:0]              wr_data_r;
  logic [15:0]               wr_strb_r;

  logic [1:0]                sel_q;
  logic                      sel_valid;
  logic [1:0]                rr_ptr;      // 下一次仲裁的起始队列

  // tile 派发寄存
  logic                      tile_start_r;
  logic [7:0]                tile_op_r;
  logic [511:0]              tile_desc_r;
  logic [1:0]                tile_qid_r;
  logic [23:0]               tile_seq_r;
  logic [31:0]               tile_cookie_r;

  // DMA 派发寄存
  logic                      dma_start_r;
  logic                      dma_dir_r;
  logic [1:0]                dma_qid_r;
  logic [31:0]               dma_src_r, dma_dst_r, dma_len_r;

  // 描述符字段
  logic [31:0]               d_m, d_n, d_k;
  logic [7:0]                chk_err;

  // ---------------------------------------------------------- A27 预取状态
  // 下一条 SQ 条目（独立于当前条目，避免污染当前描述符状态）
  logic [31:0]               pf_sq_desc_lo;
  logic [15:0]               pf_sq_desc_hi;
  logic [31:0]               pf_sq_size;
  logic [31:0]               pf_sq_cookie;
  logic [23:0]               pf_sq_seq;
  // 预取描述符切片（只取前 64 B 的用到的字段 + x0/x1.fmt/x2）
  logic [7:0]                pf_op;
  logic                      pf_dir;
  logic [31:0]               pf_h, pf_l2, pf_len;
  logic [31:0]               pf_x0, pf_x2;
  logic [7:0]                pf_x1_fmt;
  logic [7:0]                pf_chk_err;
  // 预取执行状态
  logic                      pf_tried;      // 本轮 tile 等待已尝试过预取
  logic                      pf_valid;      // 存在已启动的预取条目（待写第二条 CQ）
  logic [7:0]                pf_status;     // 预取 DMA 结果
  logic [31:0]               pf_cookie;
  logic [23:0]               pf_seq;
  logic                      pf_busy;       // 预取 DMA 已授予、尚未完成（重叠计数用）
  logic                      pf_bubble;     // 预取读描述符前的 1 拍空泡（与主机读握手隔离）
  logic                      cq_phase;      // 完成阶段：0=当前条目，1=预取条目
  logic                      tile_done_lat; // 预取期间锁存的 tile 完成
  logic [7:0]                tile_status_lat;
  logic [31:0]               overlap_cyc_r;
  // 预取描述符地址/长度（由 SQ 条目拼出）
  logic [47:0]               pf_desc_addr;
  logic [31:0]               pf_size;

  assign pf_desc_addr = {pf_sq_desc_hi, pf_sq_desc_lo};
  assign pf_size      = pf_sq_size;

  // 当前 tile 的"有效完成"：正常在 C_WAIT 观测，或预取期间被锁存。
  // PREFETCH=0 时 tile_done_lat 恒为 0，退化为原有 tile_done / tile_status。
  logic                      cur_tile_done;
  logic [7:0]                cur_tile_status;
  assign cur_tile_done   = tile_done | (PREFETCH && tile_done_lat);
  assign cur_tile_status = tile_done ? tile_status
                                     : (tile_done_lat ? tile_status_lat : tile_status);

  // 预取是否可尝试：下一条存在且 CQ 至少 2 个空位（当前 + 预取）
  logic                      pf_next_ok;
  assign pf_next_ok =
      (qnext(sq_head_r[cur_q*32 +: 32], sq_depth) != sq_tail[cur_q*32 +: 32]) &&
      (qnext(cq_tail_r[cur_q*32 +: 32], cq_depth) != cq_head[cur_q*32 +: 32]) &&
      (qnext(qnext(cq_tail_r[cur_q*32 +: 32], cq_depth), cq_depth) !=
       cq_head[cur_q*32 +: 32]);


  // 地址与深度
  logic [31:0]               sq_depth, cq_depth;
  logic [47:0]               sq_addr, cq_addr;

  assign d_m = desc_lo[63:32];
  assign d_n = desc_lo[95:64];
  assign d_k = desc_lo[127:96];

  assign sq_depth = sq_size[cur_q*32 +: 32];
  assign cq_depth = cq_size[cur_q*32 +: 32];
  assign sq_addr  = {16'd0, sq_base[cur_q*32 +: 32]}
                  + ({16'd0, sq_head_r[cur_q*32 +: 32]} << 5);
  assign cq_addr  = {16'd0, cq_base[cur_q*32 +: 32]}
                  + ({16'd0, cq_tail_r[cur_q*32 +: 32]} << 4);

  assign sq_head  = sq_head_r;
  assign cq_tail  = cq_tail_r;
  assign q_busy   = q_busy_c;
  assign q_irq    = q_irq_r;
  assign err_code = err_code_r;
  assign icount   = icount_r;
  assign cycles   = cycles_r;
  assign overlap_cyc = overlap_cyc_r;
  assign dbg_state= state;

  assign tile_start  = tile_start_r;
  assign tile_op     = tile_op_r;
  assign tile_desc   = tile_desc_r;
  assign tile_qid    = tile_qid_r;
  assign tile_seq    = tile_seq_r;
  assign tile_cookie = tile_cookie_r;

  assign dma_start = dma_start_r;
  assign dma_dir   = dma_dir_r;
  assign dma_qid   = dma_qid_r;
  assign dma_src   = dma_src_r;
  assign dma_dst   = dma_dst_r;
  assign dma_len   = dma_len_r;

  // ---------------------------------------------------------------- 组合
  always_comb begin
    sel_q     = rr_ptr;
    sel_valid = 1'b0;
    for (int i = 0; i < DMA_QUEUES; i++) begin
      logic [1:0] q;
      q = 2'((int'(rr_ptr) + i) % DMA_QUEUES);
      if (!sel_valid &&
          (sq_head_r[q*32 +: 32] != sq_tail[q*32 +: 32]) &&
          (qnext(cq_tail_r[q*32 +: 32], cq_size[q*32 +: 32]) != cq_head[q*32 +: 32])) begin
        sel_q     = q;
        sel_valid = 1'b1;
      end
    end
  end

  always_comb begin
    q_busy_c = '0;
    if (state != C_IDLE) q_busy_c[cur_q] = 1'b1;
  end

  always_comb begin
    chk_err = 8'd0;
    if (cur_desc_addr[5:0] != 6'd0) begin
      chk_err = E_DESC_ALIGN;
    end else if (cur_size != 32'd64 && cur_size != 32'd128) begin
      chk_err = E_DESC_RANGE;
    end else if (!op_ok(desc_lo[7:0])) begin
      chk_err = E_DESC_OP;
    end else if (x1_fmt_r > 8'd2) begin
      chk_err = E_DESC_FLAGS;       // w0[21:20]=prec：V1.5 只支持 int8/int4/三值
    end else if ((cur_size == 32'd128) && (x2_r != 32'd0)) begin
      chk_err = E_DESC_FLAGS;       // x2.sparse：V2 能力
    end else if ((cur_size == 32'd128) && (x0_r != 32'd0) && (x0_r[0] == 1'b0)) begin
      chk_err = E_DESC_FLAGS;       // x0.tile_mask：单 tile 必须含 tile0
    end else if (desc_lo[7:0] == OP_DMA) begin
      // OP_DMA：desc[63:32]=host_addr，desc[95:64]=l2_byte_addr，desc[127:96]=len
      if ((d_m[5:0] != 6'd0) || (d_n[5:0] != 6'd0)) begin
        chk_err = E_ADDR_ALIGN;     // 主机/L2 地址须 64 B 对齐
      end else if ((d_k == 32'd0) || ((d_k & 32'h3F) != 32'd0)) begin
        chk_err = E_DMA;            // 长度须为非零 64 B 倍数
      end
    end else if (need_shape(desc_lo[7:0]) &&
                 ((d_m == 32'd0) || (d_n == 32'd0) || (d_k == 32'd0))) begin
      chk_err = E_SHAPE;
    end
  end

  // 预取描述符独立校验：规则与 chk_err 一致，但只用 pf_* 寄存器，互不影响。
  always_comb begin
    pf_chk_err = 8'd0;
    if (pf_desc_addr[5:0] != 6'd0) begin
      pf_chk_err = E_DESC_ALIGN;
    end else if (pf_size != 32'd64 && pf_size != 32'd128) begin
      pf_chk_err = E_DESC_RANGE;
    end else if (!op_ok(pf_op)) begin
      pf_chk_err = E_DESC_OP;
    end else if (pf_x1_fmt > 8'd2) begin
      pf_chk_err = E_DESC_FLAGS;
    end else if ((pf_size == 32'd128) && (pf_x2 != 32'd0)) begin
      pf_chk_err = E_DESC_FLAGS;
    end else if ((pf_size == 32'd128) && (pf_x0 != 32'd0) && (pf_x0[0] == 1'b0)) begin
      pf_chk_err = E_DESC_FLAGS;
    end else if (pf_op == OP_DMA) begin
      if ((pf_h[5:0] != 6'd0) || (pf_l2[5:0] != 6'd0)) begin
        pf_chk_err = E_ADDR_ALIGN;
      end else if ((pf_len == 32'd0) || ((pf_len & 32'h3F) != 32'd0)) begin
        pf_chk_err = E_DMA;
      end
    end else if (need_shape(pf_op) &&
                 ((pf_h == 32'd0) || (pf_l2 == 32'd0) || (pf_len == 32'd0))) begin
      pf_chk_err = E_SHAPE;
    end
  end

  function automatic logic op_ok(input logic [7:0] o);
    op_ok = (o == OP_GEMM) || (o == OP_COPY) || (o == OP_QUANT) ||
            (o == OP_BAR)  || (o == OP_NOP)  || (o == OP_END)  ||
            (o == OP_DMA);
  endfunction

  function automatic logic need_shape(input logic [7:0] o);
    need_shape = (o == OP_GEMM) || (o == OP_COPY) || (o == OP_QUANT);
  endfunction

  // ---------------------------------------------------------------- 主状态机
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state          <= C_IDLE;
      cur_q          <= 2'd0;
      rr_ptr         <= 2'd0;
      sq_op_r        <= 8'd0;
      sq_desc_lo_r   <= 32'd0;
      sq_desc_hi_r   <= 16'd0;
      sq_size_r      <= 32'd0;
      sq_cookie_r    <= 32'd0;
      sq_seq_r       <= 24'd0;
      desc_lo        <= 512'd0;
      x0_r           <= 32'd0;
      x2_r           <= 32'd0;
      x1_fmt_r       <= 8'd0;
      cur_desc_addr  <= 48'd0;
      cur_size       <= 32'd0;
      cur_cookie     <= 32'd0;
      cur_seq        <= 24'd0;
      sq_head_r      <= '0;
      cq_tail_r      <= '0;
      q_irq_r        <= '0;
      err_code_r     <= 8'd0;
      icount_r       <= 32'd0;
      cycles_r       <= 64'd0;
      wait_cnt       <= 16'd0;
      rd_issued      <= 1'b0;
      wr_issued      <= 1'b0;
      wr_addr_r      <= 48'd0;
      wr_data_r      <= 128'd0;
      wr_strb_r      <= 16'd0;
      hm_rd_req      <= 1'b0;
      hm_rd_addr     <= 48'd0;
      hm_wr_req      <= 1'b0;
      hm_wr_addr     <= 48'd0;
      hm_wr_data     <= 128'd0;
      hm_wr_strb     <= 16'd0;
      tile_start_r   <= 1'b0;
      tile_op_r      <= 8'd0;
      tile_desc_r    <= 512'd0;
      tile_qid_r     <= 2'd0;
      tile_seq_r     <= 24'd0;
      tile_cookie_r  <= 32'd0;
      dma_start_r    <= 1'b0;
      dma_dir_r      <= 1'b0;
      dma_qid_r      <= 2'd0;
      dma_src_r      <= 32'd0;
      dma_dst_r      <= 32'd0;
      dma_len_r      <= 32'd0;
      // A27 预取状态
      pf_sq_desc_lo  <= 32'd0;
      pf_sq_desc_hi  <= 16'd0;
      pf_sq_size     <= 32'd0;
      pf_sq_cookie   <= 32'd0;
      pf_sq_seq      <= 24'd0;
      pf_op          <= 8'd0;
      pf_dir         <= 1'b0;
      pf_h           <= 32'd0;
      pf_l2          <= 32'd0;
      pf_len         <= 32'd0;
      pf_x0          <= 32'd0;
      pf_x2          <= 32'd0;
      pf_x1_fmt      <= 8'd0;
      pf_tried       <= 1'b0;
      pf_valid       <= 1'b0;
      pf_status      <= 8'd0;
      pf_cookie      <= 32'd0;
      pf_seq         <= 24'd0;
      pf_busy        <= 1'b0;
      pf_bubble      <= 1'b0;
      cq_phase       <= 1'b0;
      tile_done_lat  <= 1'b0;
      tile_status_lat<= 8'd0;
      overlap_cyc_r  <= 32'd0;
    end else begin
      tile_start_r <= 1'b0;
      dma_start_r  <= 1'b0;

      if (state != C_IDLE) cycles_r <= cycles_r + 64'd1;
      if (err_clear)       err_code_r <= 8'd0;
      if (irq_clear_all)   q_irq_r    <= '0;

      case (state)
        // ---------------------------------------------------------- 等待
        C_IDLE: begin
          rd_issued <= 1'b0;
          wr_issued <= 1'b0;
          wait_cnt  <= 16'd0;
          pf_tried  <= 1'b0;
          pf_valid  <= 1'b0;
          pf_busy   <= 1'b0;
          pf_bubble <= 1'b0;
          cq_phase  <= 1'b0;
          tile_done_lat <= 1'b0;
          if (ctrl_en && sel_valid) begin
            cur_q <= sel_q;
            state <= C_FETCH_SQ;
          end
        end

        // ---------------------------------------------------------- 读 SQ 条目
        C_FETCH_SQ: begin
          if (rd_issued && hm_rd_ack) begin
            hm_rd_req     <= 1'b0;
            rd_issued     <= 1'b0;
            sq_op_r       <= hm_rd_data[7:0];
            sq_desc_lo_r  <= hm_rd_data[63:32];
            sq_desc_hi_r  <= hm_rd_data[79:64];
            sq_size_r     <= hm_rd_data[127:96];
            sq_cookie_r   <= hm_rd_data[159:128];
            sq_seq_r      <= hm_rd_data[183:160];
            state         <= C_DECODE;
          end else if (!rd_issued) begin
            hm_rd_req  <= 1'b1;
            hm_rd_addr <= sq_addr;
            rd_issued  <= 1'b1;
          end
        end

        // ---------------------------------------------------------- 解析 SQ 条目
        C_DECODE: begin
          if (sq_op_r == 8'd0) begin
            // op=0：指针模式；op=1 inline 在 V1.6 通过 64 B SQ 条目实现
            cur_desc_addr <= {sq_desc_hi_r, sq_desc_lo_r};
            cur_size      <= sq_size_r;
            cur_cookie    <= sq_cookie_r;
            cur_seq       <= sq_seq_r;
            state         <= C_FETCH_DESC;
          end else begin
            err_code_r <= E_DESC_OP;
            state      <= C_ERR;
          end
        end

        // ---------------------------------------------------------- 读描述符
        C_FETCH_DESC: begin
          if (rd_issued && hm_rd_ack) begin
            hm_rd_req <= 1'b0;
            rd_issued <= 1'b0;
            desc_lo   <= hm_rd_data[511:0];
            x0_r      <= hm_rd_data[543:512];
            x1_fmt_r  <= {6'd0, hm_rd_data[21:20]};  // 与数据通路一致：w0[21:20]=prec
            x2_r      <= hm_rd_data[607:576];
            state     <= C_CHECK;
          end else if (!rd_issued) begin
            hm_rd_req  <= 1'b1;
            hm_rd_addr <= cur_desc_addr;
            rd_issued  <= 1'b1;
          end
        end

        // ---------------------------------------------------------- 校验
        C_CHECK: begin
          if (chk_err != 8'd0) begin
            err_code_r <= chk_err;
            state      <= C_ERR;
          end else begin
            state <= C_DISPATCH;
          end
        end

        // ---------------------------------------------------------- 派发
        C_DISPATCH: begin
          rr_ptr   <= 2'((int'(cur_q) + 1) % DMA_QUEUES);
          wait_cnt <= 16'd0;
          tile_done_lat <= 1'b0;
          if (desc_lo[7:0] == OP_DMA) begin
            // 描述符字段：host=desc[63:32]，L2 字节地址=desc[95:64]，长度=desc[127:96]
            dma_dir_r <= desc_lo[8];
            dma_qid_r <= cur_q;
            dma_src_r <= d_m;
            dma_dst_r <= d_n >> 6;     // 字节地址 → 64 B 行号
            dma_len_r <= d_k;
            dma_start_r <= 1'b1;       // 电平请求，C_DMA_REQ 继续保持
            state <= C_DMA_REQ;
          end else begin
            tile_op_r     <= desc_lo[7:0];
            tile_desc_r   <= desc_lo;
            tile_qid_r    <= cur_q;
            tile_seq_r    <= cur_seq;
            tile_cookie_r <= cur_cookie;
            tile_start_r  <= 1'b1;
            state         <= C_WAIT;
          end
        end

        // ---------------------------------------------------------- 等待 DMA 授予
        C_DMA_REQ: begin
          dma_start_r <= 1'b1;
          if (dma_ack) begin
            dma_start_r <= 1'b0;
            wait_cnt    <= 16'd0;
            state       <= C_DMA_WAIT;
          end else if (wait_cnt == 16'hFFFF) begin
            dma_start_r <= 1'b0;
            err_code_r  <= E_TIMEOUT;
            state       <= C_ERR;
          end else begin
            wait_cnt <= wait_cnt + 16'd1;
          end
        end

        // ---------------------------------------------------------- 等待 DMA 完成
        C_DMA_WAIT: begin
          if (dma_done) begin
            state <= C_COMPLETE;
          end else if (dma_err) begin
            err_code_r <= (dma_err_code != 8'd0) ? dma_err_code : E_DMA;
            state      <= C_ERR;
          end else if (wait_cnt == 16'hFFFF) begin
            err_code_r <= E_TIMEOUT;
            state      <= C_ERR;
          end else begin
            wait_cnt <= wait_cnt + 16'd1;
          end
        end

        // ---------------------------------------------------------- 等待完成
        C_WAIT: begin
          if (PREFETCH && !pf_tried) begin
            // 尝试预取同队列下一条；条件不满足则原地退回串行等待
            pf_tried <= 1'b1;
            wait_cnt <= 16'd0;
            if (pf_next_ok) state <= C_PF_SQ;
          end else if (cur_tile_done) begin
            if (cur_tile_status == 8'd0) begin
              state <= C_COMPLETE;
            end else begin
              err_code_r <= cur_tile_status;
              state      <= C_ERR;
            end
          end else if (wait_cnt == 16'hFFFF) begin
            err_code_r <= E_TIMEOUT;
            state      <= C_ERR;
          end else begin
            wait_cnt <= wait_cnt + 16'd1;
          end
        end

        // ---------------------------------------------------------- 预取：读下一条 SQ
        C_PF_SQ: begin
          if (rd_issued && hm_rd_ack) begin
            hm_rd_req    <= 1'b0;
            rd_issued    <= 1'b0;
            pf_sq_desc_lo<= hm_rd_data[63:32];
            pf_sq_desc_hi<= hm_rd_data[79:64];
            pf_sq_size   <= hm_rd_data[127:96];
            pf_sq_cookie <= hm_rd_data[159:128];
            pf_sq_seq    <= hm_rd_data[183:160];
            if (hm_rd_data[7:0] == 8'd0) begin
              pf_bubble <= 1'b1;
              state     <= C_PF_DESC;
            end
            else begin wait_cnt <= 16'd0; state <= C_WAIT; end
          end else if (!rd_issued) begin
            hm_rd_req  <= 1'b1;
            hm_rd_addr <= {16'd0, sq_base[cur_q*32 +: 32]} +
                          ({16'd0, qnext(sq_head_r[cur_q*32 +: 32], sq_depth)} << 5);
            rd_issued  <= 1'b1;
          end
        end

        // ---------------------------------------------------------- 预取：读描述符
        C_PF_DESC: begin
          if (pf_bubble) begin
            // 主机读握手有 1 拍延迟；留一拍空泡，隔离上一笔读的残留应答
            pf_bubble <= 1'b0;
          end else if (rd_issued && hm_rd_ack) begin
            hm_rd_req  <= 1'b0;
            rd_issued  <= 1'b0;
            pf_op      <= hm_rd_data[7:0];
            pf_dir     <= hm_rd_data[8];
            pf_h       <= hm_rd_data[63:32];
            pf_l2      <= hm_rd_data[95:64];
            pf_len     <= hm_rd_data[127:96];
            pf_x0      <= hm_rd_data[543:512];
            pf_x1_fmt  <= {6'd0, hm_rd_data[21:20]};  // 与数据通路一致：w0[21:20]=prec
            pf_x2      <= hm_rd_data[607:576];
            state      <= C_PF_CHK;
          end else if (!rd_issued) begin
            hm_rd_req  <= 1'b1;
            hm_rd_addr <= pf_desc_addr;
            rd_issued  <= 1'b1;
          end
        end

        // ---------------------------------------------------------- 预取：校验并请求 DMA
        C_PF_CHK: begin
          if ((pf_chk_err != 8'd0) || (pf_op != OP_DMA)) begin
            // 校验失败 / 非 DMA：放弃预取，退回首条串行语义
            wait_cnt <= 16'd0;
            state    <= C_WAIT;
          end else begin
            dma_dir_r   <= pf_dir;
            dma_qid_r   <= cur_q;
            dma_src_r   <= pf_h;
            dma_dst_r   <= pf_l2 >> 6;   // 字节地址 → 64 B 行号
            dma_len_r   <= pf_len;
            pf_cookie   <= pf_sq_cookie;
            pf_seq      <= pf_sq_seq;
            pf_status   <= 8'd0;
            dma_start_r <= 1'b1;
            wait_cnt    <= 16'd0;
            state       <= C_PF_DMA_REQ;
          end
        end

        // ---------------------------------------------------------- 预取 DMA：等待授予
        C_PF_DMA_REQ: begin
          dma_start_r <= 1'b1;
          if (dma_ack) begin
            dma_start_r <= 1'b0;
            pf_busy     <= 1'b1;
            wait_cnt    <= 16'd0;
            state       <= C_PF_DMA_WAIT;
          end else if (wait_cnt == 16'hFFFF) begin
            dma_start_r <= 1'b0;
            pf_status   <= E_TIMEOUT;
            pf_valid    <= 1'b1;   // 仍占一条 CQ，错误仅记入第二条
            wait_cnt    <= 16'd0;
            state       <= C_WAIT;
          end else begin
            wait_cnt <= wait_cnt + 16'd1;
          end
        end

        // ---------------------------------------------------------- 预取 DMA：等待完成
        C_PF_DMA_WAIT: begin
          if (dma_done) begin
            pf_status <= 8'd0;
            pf_valid  <= 1'b1;
            pf_busy   <= 1'b0;
            wait_cnt  <= 16'd0;
            state     <= C_WAIT;
          end else if (dma_err) begin
            pf_status <= (dma_err_code != 8'd0) ? dma_err_code : E_DMA;
            pf_valid  <= 1'b1;
            pf_busy   <= 1'b0;
            wait_cnt  <= 16'd0;
            state     <= C_WAIT;
          end else if (wait_cnt == 16'hFFFF) begin
            pf_status <= E_TIMEOUT;
            pf_valid  <= 1'b1;
            pf_busy   <= 1'b0;
            wait_cnt  <= 16'd0;
            state     <= C_WAIT;
          end else begin
            wait_cnt <= wait_cnt + 16'd1;
          end
        end

        // ---------------------------------------------------------- 写完成队列
        C_COMPLETE: begin
          if (wr_issued && hm_wr_ack) begin
            hm_wr_req <= 1'b0;
            wr_issued <= 1'b0;
            sq_head_r[cur_q*32 +: 32] <= qnext(sq_head_r[cur_q*32 +: 32], sq_depth);
            cq_tail_r[cur_q*32 +: 32] <= qnext(cq_tail_r[cur_q*32 +: 32], cq_depth);
            icount_r <= icount_r + 32'd1;
            if (!irq_mask[cur_q]) q_irq_r[cur_q] <= 1'b1;
            if (PREFETCH && pf_valid && !cq_phase) begin
              // 第一条（当前）已写，准备第二条（预取）并停留一拍
              cq_phase <= 1'b1;
              wr_addr_r <= {16'd0, cq_base[cur_q*32 +: 32]} +
                           ({16'd0, qnext(cq_tail_r[cur_q*32 +: 32], cq_depth)} << 4);
              wr_data_r <= {24'd0, 6'd0, cur_q, pf_seq, 32'd0, pf_status, pf_cookie};
              wr_strb_r <= 16'hFFFF;
            end else begin
              cq_phase <= 1'b0;
              pf_valid <= 1'b0;
              state    <= C_IDLE;
            end
          end else if (!wr_issued) begin
            hm_wr_req  <= 1'b1;
            hm_wr_addr <= wr_addr_r;
            hm_wr_data <= wr_data_r;
            hm_wr_strb <= wr_strb_r;
            wr_issued  <= 1'b1;
          end
        end

        // ---------------------------------------------------------- 错误完成
        C_ERR: begin
          if (wr_issued && hm_wr_ack) begin
            hm_wr_req <= 1'b0;
            wr_issued <= 1'b0;
            sq_head_r[cur_q*32 +: 32] <= qnext(sq_head_r[cur_q*32 +: 32], sq_depth);
            cq_tail_r[cur_q*32 +: 32] <= qnext(cq_tail_r[cur_q*32 +: 32], cq_depth);
            icount_r <= icount_r + 32'd1;
            if (!irq_mask[cur_q]) q_irq_r[cur_q] <= 1'b1;
            if (PREFETCH && pf_valid && !cq_phase) begin
              cq_phase <= 1'b1;
              wr_addr_r <= {16'd0, cq_base[cur_q*32 +: 32]} +
                           ({16'd0, qnext(cq_tail_r[cur_q*32 +: 32], cq_depth)} << 4);
              wr_data_r <= {24'd0, 6'd0, cur_q, pf_seq, 32'd0, pf_status, pf_cookie};
              wr_strb_r <= 16'hFFFF;
            end else begin
              cq_phase <= 1'b0;
              pf_valid <= 1'b0;
              state    <= C_IDLE;
            end
          end else if (!wr_issued) begin
            hm_wr_req  <= 1'b1;
            hm_wr_addr <= wr_addr_r;
            hm_wr_data <= wr_data_r;
            hm_wr_strb <= wr_strb_r;
            wr_issued  <= 1'b1;
          end
        end

        default: state <= C_IDLE;
      endcase

      // ---------------------------------------------------------- CQ 条目锁存
      if ((state == C_WAIT) && cur_tile_done && (cur_tile_status == 8'd0)) begin
        wr_addr_r <= cq_addr;
        wr_data_r <= {24'd0, 6'd0, cur_q, cur_seq, 32'd0, 8'd0, cur_cookie};
        wr_strb_r <= 16'hFFFF;
      end
      if ((state == C_CHECK) && (chk_err != 8'd0)) begin
        wr_addr_r <= cq_addr;
        wr_data_r <= {24'd0, 6'd0, cur_q, cur_seq, 32'd0, chk_err, cur_cookie};
        wr_strb_r <= 16'hFFFF;
      end
      if ((state == C_WAIT) &&
          ((cur_tile_done && (cur_tile_status != 8'd0)) ||
           (!cur_tile_done && (wait_cnt == 16'hFFFF)))) begin
        wr_addr_r <= cq_addr;
        wr_data_r <= {24'd0, 6'd0, cur_q, cur_seq, 32'd0,
                      cur_tile_done ? cur_tile_status : E_TIMEOUT, cur_cookie};
        wr_strb_r <= 16'hFFFF;
      end
      if ((state == C_DMA_WAIT) && dma_done) begin
        wr_addr_r <= cq_addr;
        wr_data_r <= {24'd0, 6'd0, cur_q, cur_seq, 32'd0, 8'd0, cur_cookie};
        wr_strb_r <= 16'hFFFF;
      end
      if ((state == C_DMA_WAIT) &&
          (dma_err || (!dma_done && (wait_cnt == 16'hFFFF)))) begin
        wr_addr_r <= cq_addr;
        wr_data_r <= {24'd0, 6'd0, cur_q, cur_seq, 32'd0,
                      dma_err ? ((dma_err_code != 8'd0) ? dma_err_code : E_DMA)
                              : E_TIMEOUT,
                      cur_cookie};
        wr_strb_r <= 16'hFFFF;
      end

      // A27：预取期间 tile_done 仅 1 拍，需锁存供返回 C_WAIT 后使用
      if (PREFETCH &&
          ((state == C_PF_SQ) || (state == C_PF_DESC) || (state == C_PF_CHK) ||
           (state == C_PF_DMA_REQ) || (state == C_PF_DMA_WAIT) ||
           ((state == C_WAIT) && !pf_tried)) &&
          tile_done && !tile_done_lat) begin
        tile_done_lat   <= 1'b1;
        tile_status_lat <= tile_status;
      end
      // A27：重叠周期 = 预取 DMA 在飞 且 tile 尚未完成的周期
      if (PREFETCH && pf_busy && !cur_tile_done) begin
        overlap_cyc_r <= overlap_cyc_r + 32'd1;
      end
    end
  end

endmodule
