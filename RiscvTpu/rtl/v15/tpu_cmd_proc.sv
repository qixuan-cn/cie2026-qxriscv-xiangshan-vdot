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
    end else if ((cur_size == 32'd128) && (x1_fmt_r > 8'd2)) begin
      chk_err = E_DESC_FLAGS;       // x1.fmt：V1.5 只支持 int8/int4/三值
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
            x1_fmt_r  <= hm_rd_data[551:544];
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
          if (tile_done) begin
            if (tile_status == 8'd0) begin
              state <= C_COMPLETE;
            end else begin
              err_code_r <= tile_status;
              state      <= C_ERR;
            end
          end else if (wait_cnt == 16'hFFFF) begin
            err_code_r <= E_TIMEOUT;
            state      <= C_ERR;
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
            state <= C_IDLE;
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
            state <= C_IDLE;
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
      if ((state == C_WAIT) && tile_done && (tile_status == 8'd0)) begin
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
          ((tile_done && (tile_status != 8'd0)) ||
           (!tile_done && (wait_cnt == 16'hFFFF)))) begin
        wr_addr_r <= cq_addr;
        wr_data_r <= {24'd0, 6'd0, cur_q, cur_seq, 32'd0,
                      tile_done ? tile_status : E_TIMEOUT, cur_cookie};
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
    end
  end

endmodule
