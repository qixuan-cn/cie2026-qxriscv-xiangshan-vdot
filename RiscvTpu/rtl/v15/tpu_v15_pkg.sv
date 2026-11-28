//=============================================================================
// tpu_v15_pkg.sv -- V1.5 系统外壳参数、寄存器偏移、队列/描述符常量
//
// 依据：ar/07_V1.5_详细设计.md §2/§4/§5/§6/§9 与 ar/00_项目总体开发计划.md §11。
// 本文件是 V1.5 RTL 的唯一常量来源；V1 的 tpu_pkg 继续由 tile 内核使用，二者不冲突。
//=============================================================================
package tpu_v15_pkg;

  // ---------------------------------------------------------------- 系统参数
  localparam int DMA_QUEUES = 4;      // SQ/CQ 队列数
  localparam int ADDR_W     = 48;     // 主机物理地址位宽（DMA_CAP[23:16]）
  localparam int SQ_DEPTH   = 256;    // 每队列条目数
  localparam int CQ_DEPTH   = 256;
  localparam int DESC_W     = 1024;   // 128 B 描述符 V2
  localparam int L2_MEM_LINES = 65536;  // 4 MiB 总容量（每队列 1 MiB）
  localparam int L2_BANKS     = 4;      // 行交错的存储 bank 数

  localparam logic [31:0] V15_ID      = 32'h5254_5650;   // "RVTP"
  localparam logic [31:0] V15_VERSION = 32'h0151_0840;   // family1 / v1.5 / WPB1 / 8 列 / D64
  localparam logic [31:0] V15_CAPS    = 32'h0000_0827;   // V1 能力 + bit11 多队列

  localparam logic [31:0] PCIE_CAP_VAL = 32'h0000_0101;  // rate=Gen4, width=16
  localparam logic [31:0] DMA_CAP_VAL  = 32'h0030_0004;  // 4 队列, 48 bit 地址
  localparam logic [31:0] DESC_V2_CAP  = 32'h0000_0001;

  // ---------------------------------------------------------------- 错误码
  /* verilator lint_off UNUSEDPARAM */
  localparam logic [7:0] E_NONE       = 8'h00;
  localparam logic [7:0] E_DESC_ALIGN = 8'h01;
  localparam logic [7:0] E_DESC_RANGE = 8'h02;
  localparam logic [7:0] E_DESC_OP    = 8'h03;
  localparam logic [7:0] E_DESC_FLAGS = 8'h04;
  localparam logic [7:0] E_SHAPE      = 8'h05;
  localparam logic [7:0] E_ADDR_ALIGN = 8'h06;
  localparam logic [7:0] E_AXI_DECERR = 8'h07;
  localparam logic [7:0] E_AXI_SLVERR = 8'h08;
  localparam logic [7:0] E_TIMEOUT    = 8'h09;
  localparam logic [7:0] E_ACC_OVF    = 8'h0A;
  localparam logic [7:0] E_SBUF       = 8'h0B;
  localparam logic [7:0] E_PCIE       = 8'h0C;
  localparam logic [7:0] E_DMA        = 8'h0D;
  localparam logic [7:0] E_ECC_UNC    = 8'h0E;
  localparam logic [7:0] E_ECC_COR    = 8'h0F;
  localparam logic [7:0] E_SMEM_OVF   = 8'h10;
  /* verilator lint_on UNUSEDPARAM */

  // ---------------------------------------------------------------- 命令状态机
  localparam logic [3:0] C_IDLE       = 4'd0;
  localparam logic [3:0] C_FETCH_SQ   = 4'd1;
  localparam logic [3:0] C_DECODE     = 4'd2;
  localparam logic [3:0] C_FETCH_DESC = 4'd3;
  localparam logic [3:0] C_CHECK      = 4'd4;
  localparam logic [3:0] C_DISPATCH   = 4'd5;
  localparam logic [3:0] C_WAIT       = 4'd6;
  localparam logic [3:0] C_COMPLETE   = 4'd7;
  localparam logic [3:0] C_ERR        = 4'd8;
  localparam logic [3:0] C_DMA_REQ    = 4'd9;   // OP_DMA：请求 DMA 引擎
  localparam logic [3:0] C_DMA_WAIT   = 4'd10;  // OP_DMA：等待搬运完成
  // A27：描述符级并发预取（PREFETCH=1 时的 tile 等待期子状态）
  localparam logic [3:0] C_PF_SQ      = 4'd11;  // 读同队列下一条 SQ 条目
  localparam logic [3:0] C_PF_DESC    = 4'd12;  // 读预取描述符
  localparam logic [3:0] C_PF_CHK     = 4'd13;  // 校验预取描述符（必须为 OP_DMA）
  localparam logic [3:0] C_PF_DMA_REQ = 4'd14;  // 预取 DMA：请求引擎
  localparam logic [3:0] C_PF_DMA_WAIT= 4'd15;  // 预取 DMA：等待完成

  // ---------------------------------------------------------------- 描述符 op
  localparam logic [7:0] OP_GEMM  = 8'h01;
  localparam logic [7:0] OP_COPY  = 8'h02;
  localparam logic [7:0] OP_QUANT = 8'h03;
  localparam logic [7:0] OP_BAR   = 8'h04;
  localparam logic [7:0] OP_NOP   = 8'h05;
  localparam logic [7:0] OP_END   = 8'h06;
  localparam logic [7:0] OP_DMA   = 8'h07;      // 描述符驱动的主机↔L2 搬运

  // ---------------------------------------------------------------- CSR 偏移
  localparam logic [11:0] CS_ID        = 12'h000;
  localparam logic [11:0] CS_VERSION   = 12'h004;
  localparam logic [11:0] CS_CTRL      = 12'h008;
  localparam logic [11:0] CS_STATUS    = 12'h00C;
  localparam logic [11:0] CS_CYCLES_LO = 12'h01C;
  localparam logic [11:0] CS_CYCLES_HI = 12'h020;
  localparam logic [11:0] CS_ICOUNT    = 12'h024;
  localparam logic [11:0] CS_OVERLAP_CYC = 12'h02C;   // RO：预取 DMA 与 tile 重叠周期数（A27）
  localparam logic [11:0] CS_CAPS      = 12'h040;
  localparam logic [11:0] CS_ERROR     = 12'h044;
  localparam logic [11:0] CS_PCIE_CAP  = 12'h100;
  localparam logic [11:0] CS_PCIE_CTRL = 12'h104;
  localparam logic [11:0] CS_DMA_CAP   = 12'h110;
  localparam logic [11:0] CS_DMA_CTRL  = 12'h120;
  localparam logic [11:0] CS_DMA_SRC   = 12'h124;
  localparam logic [11:0] CS_DMA_DST   = 12'h128;
  localparam logic [11:0] CS_DMA_LEN   = 12'h12C;
  localparam logic [11:0] CS_SQ_BASE   = 12'h130;
  localparam logic [11:0] CS_CQ_BASE   = 12'h1B0;
  localparam logic [11:0] CS_IRQ_CFG   = 12'h200;
  localparam logic [11:0] CS_IRQ_MASK  = 12'h204;
  localparam logic [11:0] CS_IRQ_STATUS= 12'h208;
  localparam logic [11:0] CS_IRQ_VEC   = 12'h20C;
  localparam logic [11:0] CS_ECC_STATUS= 12'h220;   // A29：ECC 计数（W1C 相对清零）
  localparam logic [11:0] CS_L2_CTRL   = 12'h230;   // A29：L2 分区数（RO）
  localparam logic [11:0] CS_DESC_V2   = 12'h240;

  // ---------------------------------------------------------------- 中断向量
  localparam int IRQ_VECTORS = DMA_QUEUES + 1;          // 每队列 + 1 错误向量
  localparam logic [2:0] IRQ_VEC_ERR = 3'd4;            // 错误向量号 = DMA_QUEUES

  // ---------------------------------------------------------------- 小工具
  // 从扁平队列数组取第 q 个 32 bit 字
  function automatic logic [31:0] qword(input logic [DMA_QUEUES*32-1:0] v,
                                        input logic [1:0] q);
    qword = v[q*32 +: 32];
  endfunction

  // 队列深度回绕：(cur + 1) mod depth（depth 为 0 时按 1 处理）
  function automatic logic [31:0] qnext(input logic [31:0] cur,
                                        input logic [31:0] depth);
    logic [31:0] d;
    d = (depth == 32'd0) ? 32'd1 : depth;
    qnext = (cur + 32'd1 >= d) ? 32'd0 : (cur + 32'd1);
  endfunction

endpackage
