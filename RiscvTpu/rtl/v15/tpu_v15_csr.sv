//=============================================================================
// tpu_v15_csr.sv -- V1.5 BAR0 寄存器窗口（CSR + SQ/CQ + PCIe/DMA/中断）
//
// 依据 ar/07 §4：V1 的 0x000–0x05C 保留；V1.5 新增 0x100–0x240。
// 本模块只做寄存器存取与队列头尾，命令执行在 tpu_cmd_proc。
//=============================================================================
module tpu_v15_csr
  import tpu_v15_pkg::*;
(
  input  logic                        clk,
  input  logic                        rst_n,
  // ---------------------------------------------------------- 寄存器总线
  input  logic                        cfg_we,
  input  logic                        cfg_re,
  input  logic [11:0]                 cfg_addr,
  input  logic [31:0]                 cfg_wdata,
  output logic [31:0]                 cfg_rdata,
  // ---------------------------------------------------------- 给 cmd_proc 的配置
  output logic [DMA_QUEUES*32-1:0]    sq_base_o,
  output logic [DMA_QUEUES*32-1:0]    sq_size_o,
  output logic [DMA_QUEUES*32-1:0]    sq_tail_o,
  output logic [DMA_QUEUES*32-1:0]    cq_base_o,
  output logic [DMA_QUEUES*32-1:0]    cq_size_o,
  output logic [DMA_QUEUES*32-1:0]    cq_head_o,
  output logic                        ctrl_en_o,
  output logic                        irq_en_o,
  output logic [DMA_QUEUES-1:0]       irq_mask_o,
  output logic                        err_irq_en_o,
  output logic                        err_pend_o,
  output logic [2:0]                  irq_vec_o,
  output logic                        irq_valid_o,
  output logic                        err_clear_o,
  output logic                        irq_clear_o,
  // ---------------------------------------------------------- DMA 命令/状态
  output logic                        dma_start_o,
  output logic                        dma_dir_o,
  output logic [1:0]                  dma_qid_o,
  output logic [31:0]                 dma_src_o,
  output logic [31:0]                 dma_dst_o,
  output logic [31:0]                 dma_len_o,
  input  logic                        dma_busy_i,
  input  logic                        dma_done_i,
  input  logic                        dma_err_i,
  input  logic [7:0]                  dma_err_code_i,
  // ---------------------------------------------------------- 来自 cmd_proc 的状态
  input  logic [DMA_QUEUES*32-1:0]    sq_head_i,
  input  logic [DMA_QUEUES*32-1:0]    cq_tail_i,
  input  logic [DMA_QUEUES-1:0]       q_busy_i,
  input  logic [DMA_QUEUES-1:0]       q_irq_i,
  input  logic [7:0]                  err_code_i,
  input  logic [31:0]                 icount_i,
  input  logic [63:0]                 cycles_i,
  input  logic [31:0]                 overlap_cyc_i,  // A27：预取 DMA 与计算重叠周期
  // ---------------------------------------------------------- A29：L2 ECC 计数
  input  logic [31:0]                 ecc_1bit_cnt_i,
  input  logic [31:0]                 ecc_2bit_cnt_i
);

  logic [DMA_QUEUES*32-1:0] sq_base_r, sq_size_r, sq_tail_r;
  logic [DMA_QUEUES*32-1:0] cq_base_r, cq_size_r, cq_head_r;
  logic [7:0]               ctrl_r;
  logic [31:0]              pcie_ctrl_r;
  logic [31:0]              dma_src_r, dma_dst_r, dma_len_r;
  logic                     dma_dir_r;
  logic [1:0]               dma_qid_r;
  logic                     dma_done_lat, dma_err_lat;
  logic [7:0]               dma_errcode_lat;
  logic                     dma_start_int;
  logic [31:0]              irq_cfg_r;
  logic [DMA_QUEUES-1:0]    irq_mask_r;

  // A29：ECC_STATUS 采用"相对清零"：保存上次清零时的硬件计数，
  // 读回值为增量（饱和 0xFFFF）。写 [0]/[16] 分别把可纠/不可纠基线抬到当前值，
  // 无需改动 l2_smem 的计数器本身。
  logic [31:0]              ecc1_seen_r, ecc2_seen_r;
  logic [31:0]              ecc1_diff, ecc2_diff;
  logic [15:0]              ecc1_show, ecc2_show;

  assign ecc1_diff = ecc_1bit_cnt_i - ecc1_seen_r;
  assign ecc2_diff = ecc_2bit_cnt_i - ecc2_seen_r;
  assign ecc1_show = (ecc1_diff > 32'd65535) ? 16'hFFFF : ecc1_diff[15:0];
  assign ecc2_show = (ecc2_diff > 32'd65535) ? 16'hFFFF : ecc2_diff[15:0];

  logic [1:0]               sq_qi, cq_qi;

  assign sq_qi = 2'((cfg_addr - CS_SQ_BASE) >> 4);
  assign cq_qi = 2'((cfg_addr - CS_CQ_BASE) >> 4);

  assign sq_base_o  = sq_base_r;
  assign sq_size_o  = sq_size_r;
  assign sq_tail_o  = sq_tail_r;
  assign cq_base_o  = cq_base_r;
  assign cq_size_o  = cq_size_r;
  assign cq_head_o  = cq_head_r;
  assign ctrl_en_o  = ctrl_r[0];
  assign irq_en_o   = irq_cfg_r[0];
  assign irq_mask_o = irq_mask_r;
  assign err_irq_en_o = irq_cfg_r[2];                 // IRQ_CFG[2]：错误向量使能（默认关）
  assign err_pend_o = (err_code_i != 8'd0) || dma_err_lat;

  // 向量选择：错误向量优先，其次编号最小的未屏蔽队列。
  logic        irq_vec_vld;
  logic [2:0]  irq_vec_sel;
  always_comb begin
    irq_vec_vld = 1'b0;
    irq_vec_sel = 3'd0;
    if (err_pend_o && err_irq_en_o) begin
      irq_vec_vld = 1'b1;
      irq_vec_sel = IRQ_VEC_ERR;
    end else begin
      for (int q = 0; q < DMA_QUEUES; q++) begin
        if (!irq_vec_vld && q_irq_i[q] && !irq_mask_r[q]) begin
          irq_vec_vld = 1'b1;
          irq_vec_sel = 3'(q);
        end
      end
    end
  end
  assign irq_vec_o   = irq_vec_sel;
  assign irq_valid_o = irq_vec_vld;

  // ---------------------------------------------------------------- DMA 命令
  // 写 CS_DMA_CTRL 时 bit3=start 触发一次搬运；同拍写入的 dir/qid 直接透传，
  // 避免依赖寄存器更新时序（寄存器值要到下一拍才可见）。
  assign dma_start_int = cfg_we && (cfg_addr == CS_DMA_CTRL) &&
                         cfg_wdata[3] && !dma_busy_i;
  assign dma_start_o = dma_start_int;
  assign dma_src_o   = dma_src_r;
  assign dma_dst_o   = dma_dst_r;
  assign dma_len_o   = dma_len_r;

  always_comb begin
    dma_dir_o = dma_dir_r;
    dma_qid_o = dma_qid_r;
    if (dma_start_int) begin
      dma_dir_o = cfg_wdata[4];
      dma_qid_o = cfg_wdata[6:5];
    end
  end

  // ---------------------------------------------------------------- 写
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      for (int q = 0; q < DMA_QUEUES; q++) begin
        sq_base_r[q*32 +: 32] <= 32'd0;
        sq_size_r[q*32 +: 32] <= 32'(SQ_DEPTH);
        sq_tail_r[q*32 +: 32] <= 32'd0;
        cq_base_r[q*32 +: 32] <= 32'd0;
        cq_size_r[q*32 +: 32] <= 32'(CQ_DEPTH);
        cq_head_r[q*32 +: 32] <= 32'd0;
      end
      ctrl_r      <= 8'd0;
      pcie_ctrl_r <= 32'd0;
      dma_src_r   <= 32'd0;
      dma_dst_r   <= 32'd0;
      dma_len_r   <= 32'd0;
      dma_dir_r   <= 1'b0;
      dma_qid_r   <= 2'd0;
      dma_done_lat<= 1'b0;
      dma_err_lat <= 1'b0;
      dma_errcode_lat <= 8'd0;
      irq_cfg_r   <= 32'd0;
      irq_mask_r  <= '0;
      ecc1_seen_r <= 32'd0;
      ecc2_seen_r <= 32'd0;
      err_clear_o <= 1'b0;
      irq_clear_o <= 1'b0;
    end else begin
      err_clear_o <= 1'b0;
      irq_clear_o <= 1'b0;

      // DMA 状态锁存：新的启动清除旧状态；引擎 pulse 置位；清错命令清除。
      if (dma_start_int) begin
        dma_done_lat <= 1'b0;
        dma_err_lat  <= 1'b0;
      end
      if (dma_done_i) dma_done_lat <= 1'b1;
      if (dma_err_i) begin
        dma_err_lat     <= 1'b1;
        dma_errcode_lat <= dma_err_code_i;
      end
      if (err_clear_o) begin
        dma_err_lat     <= 1'b0;
        dma_errcode_lat <= 8'd0;
      end

      if (cfg_we) begin
        if (cfg_addr >= CS_SQ_BASE && cfg_addr < CS_SQ_BASE + 12'd64) begin
          case (cfg_addr[3:0])
            4'h0: sq_base_r[sq_qi*32 +: 32] <= cfg_wdata;
            4'h4: ;                                       // SQ_HEAD：只读
            4'h8: sq_tail_r[sq_qi*32 +: 32] <= cfg_wdata;  // 写 doorbell
            4'hC: sq_size_r[sq_qi*32 +: 32] <= cfg_wdata;
            default: ;
          endcase
        end else if (cfg_addr >= CS_CQ_BASE && cfg_addr < CS_CQ_BASE + 12'd64) begin
          case (cfg_addr[3:0])
            4'h0: cq_base_r[cq_qi*32 +: 32] <= cfg_wdata;
            4'h4: cq_head_r[cq_qi*32 +: 32] <= cfg_wdata;
            4'h8: ;                                       // CQ_TAIL：只读
            4'hC: cq_size_r[cq_qi*32 +: 32] <= cfg_wdata;
            default: ;
          endcase
        end else begin
          case (cfg_addr)
            CS_CTRL:      ctrl_r      <= cfg_wdata[7:0];
            CS_ERROR:     err_clear_o <= cfg_wdata[0];
            CS_PCIE_CTRL: pcie_ctrl_r <= cfg_wdata;
            CS_DMA_CTRL: begin
              dma_dir_r <= cfg_wdata[4];
              dma_qid_r <= cfg_wdata[6:5];
            end
            CS_DMA_SRC:   dma_src_r   <= cfg_wdata;
            CS_DMA_DST:   dma_dst_r   <= cfg_wdata;
            CS_DMA_LEN:   dma_len_r   <= cfg_wdata;
            CS_IRQ_CFG: begin
              irq_cfg_r   <= cfg_wdata;
              irq_clear_o <= cfg_wdata[1];
            end
            CS_IRQ_MASK:  irq_mask_r  <= cfg_wdata[DMA_QUEUES-1:0];
            CS_ECC_STATUS: begin
              if (cfg_wdata[0])  ecc1_seen_r <= ecc_1bit_cnt_i;
              if (cfg_wdata[16]) ecc2_seen_r <= ecc_2bit_cnt_i;
            end
            default: ;
          endcase
        end
      end
    end
  end

  // ---------------------------------------------------------------- 读
  always_comb begin
    cfg_rdata = 32'h0;
    if (cfg_re) begin
      if (cfg_addr == CS_ID) begin
        cfg_rdata = V15_ID;
      end else if (cfg_addr == CS_VERSION) begin
        cfg_rdata = V15_VERSION;
      end else if (cfg_addr == CS_CTRL) begin
        cfg_rdata = {24'd0, ctrl_r};
      end else if (cfg_addr == CS_STATUS) begin
        cfg_rdata = 32'h0;
        cfg_rdata[0] = |q_busy_i;
        cfg_rdata[1] = (err_code_i != 8'd0) || dma_err_lat;
        cfg_rdata[4] = |q_irq_i;
        cfg_rdata[8] = 1'b1;                 // ready
      end else if (cfg_addr == CS_CYCLES_LO) begin
        cfg_rdata = cycles_i[31:0];
      end else if (cfg_addr == CS_CYCLES_HI) begin
        cfg_rdata = cycles_i[63:32];
      end else if (cfg_addr == CS_ICOUNT) begin
        cfg_rdata = icount_i;
      end else if (cfg_addr == CS_OVERLAP_CYC) begin
        cfg_rdata = overlap_cyc_i;
      end else if (cfg_addr == CS_CAPS) begin
        cfg_rdata = V15_CAPS;
      end else if (cfg_addr == CS_ERROR) begin
        cfg_rdata = {24'd0, dma_err_lat ? dma_errcode_lat : err_code_i};
      end else if (cfg_addr == CS_PCIE_CAP) begin
        cfg_rdata = PCIE_CAP_VAL;
      end else if (cfg_addr == CS_PCIE_CTRL) begin
        cfg_rdata = pcie_ctrl_r;
      end else if (cfg_addr == CS_DMA_CAP) begin
        cfg_rdata = DMA_CAP_VAL;
      end else if (cfg_addr == CS_DMA_CTRL) begin
        cfg_rdata = 32'h0;
        cfg_rdata[0]   = dma_busy_i;
        cfg_rdata[1]   = dma_done_lat;
        cfg_rdata[2]   = dma_err_lat;
        cfg_rdata[4]   = dma_dir_r;
        cfg_rdata[6:5] = dma_qid_r;
      end else if (cfg_addr == CS_DMA_SRC) begin
        cfg_rdata = dma_src_r;
      end else if (cfg_addr == CS_DMA_DST) begin
        cfg_rdata = dma_dst_r;
      end else if (cfg_addr == CS_DMA_LEN) begin
        cfg_rdata = dma_len_r;
      end else if (cfg_addr == CS_IRQ_CFG) begin
        cfg_rdata = irq_cfg_r;
      end else if (cfg_addr == CS_IRQ_MASK) begin
        cfg_rdata = {{(32-DMA_QUEUES){1'b0}}, irq_mask_r};
      end else if (cfg_addr == CS_IRQ_STATUS) begin
        cfg_rdata = {{(32-IRQ_VECTORS){1'b0}}, err_pend_o, q_irq_i};  // [4]=错误向量，[3:0]=各队列
      end else if (cfg_addr == CS_IRQ_VEC) begin
        cfg_rdata = {28'd0, irq_vec_vld, irq_vec_sel};  // [3]=有效，[2:0]=向量号
      end else if (cfg_addr == CS_ECC_STATUS) begin
        cfg_rdata = {ecc2_show, ecc1_show};             // [31:16] 不可纠，[15:0] 可纠
      end else if (cfg_addr == CS_L2_CTRL) begin
        // V1.5：分区数由结构固定（=DMA_QUEUES）；预取在描述符级（A27），无 L2 预取深度。
        cfg_rdata = 32'(DMA_QUEUES);
      end else if (cfg_addr == CS_DESC_V2) begin
        cfg_rdata = DESC_V2_CAP;
      end else if (cfg_addr >= CS_SQ_BASE && cfg_addr < CS_SQ_BASE + 12'd64) begin
        case (cfg_addr[3:0])
          4'h0: cfg_rdata = sq_base_r[sq_qi*32 +: 32];
          4'h4: cfg_rdata = sq_head_i[sq_qi*32 +: 32];
          4'h8: cfg_rdata = sq_tail_r[sq_qi*32 +: 32];
          4'hC: cfg_rdata = sq_size_r[sq_qi*32 +: 32];
          default: cfg_rdata = 32'h0;
        endcase
      end else if (cfg_addr >= CS_CQ_BASE && cfg_addr < CS_CQ_BASE + 12'd64) begin
        case (cfg_addr[3:0])
          4'h0: cfg_rdata = cq_base_r[cq_qi*32 +: 32];
          4'h4: cfg_rdata = cq_head_r[cq_qi*32 +: 32];
          4'h8: cfg_rdata = cq_tail_i[cq_qi*32 +: 32];
          4'hC: cfg_rdata = cq_size_r[cq_qi*32 +: 32];
          default: cfg_rdata = 32'h0;
        endcase
      end
    end
  end

endmodule
