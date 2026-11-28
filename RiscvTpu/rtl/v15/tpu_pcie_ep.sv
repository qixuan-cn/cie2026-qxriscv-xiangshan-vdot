//=============================================================================
// tpu_pcie_ep.sv -- 最小 PCIe Endpoint 桩（Type-0 配置空间 + MSI-X）
//
// 用途：为 tpu_pcie_top 提供可验证的端点形态。不实现真实 PCIe 事务层，
// 配置空间经一个 32-bit 对齐的简单配置访问口读写（模拟 ECAM/CFG TLP）。
// BAR0 的 MMIO 仍由 tpu_v15_axil_tile_top 的 AXI4-Lite 从口承担，本模块不管。
//
// 配置空间要点：
//   0x000 VID/DID           0x004 COMMAND/STATUS
//   0x008 CLASS/REV         0x00C HEADER(Type0)
//   0x010 BAR0（4 KB，支持写全 1 回读尺寸）  0x02C SUBSYS
//   0x034 CAP_PTR=0x40      0x040 MSI-X 能力（5 向量）
//   0x050..0x09F MSI-X 表（5 × 16 B）        0x0A0 PBA
//
// MSI-X：IRQ_CFG 使能且选中向量未被表项屏蔽时，输出 msix_valid/msix_vec。
//=============================================================================
module tpu_pcie_ep (
  input  logic         clk,
  input  logic         rst_n,
  // ---------------------------------------------------------- 配置访问（stub）
  input  logic         cfg_we,
  input  logic [11:0]  cfg_addr,
  input  logic [31:0]  cfg_wdata,
  output logic [31:0]  cfg_rdata,
  // ---------------------------------------------------------- 来自 tile 的中断
  input  logic         irq,
  input  logic [2:0]   irq_vec,
  input  logic         irq_valid,
  // ---------------------------------------------------------- MSI-X 输出
  output logic         msix_irq,
  output logic [2:0]   msix_vec,
  output logic         msix_valid
);

  // ---------------------------------------------------------------- 身份常量
  localparam logic [15:0] VENDOR_ID  = 16'h5254;    // "RT"
  localparam logic [15:0] DEVICE_ID  = 16'h0001;
  localparam logic [23:0] CLASS_CODE = 24'h0B_4000; // 协处理器（other）
  localparam logic [7:0]  CAP_PTR    = 8'h40;
  localparam int          NVEC       = 5;           // 每队列 + 1 错误向量

  // ---------------------------------------------------------------- 配置寄存器
  logic [15:0] command_r;
  logic [31:0] bar0_r;
  logic [4:0]  msix_msgctl_r;      // Message Control[15:11]：使能/掩码/保留
  logic [31:0] msix_lo_r [NVEC];
  logic [31:0] msix_hi_r [NVEC];
  logic [31:0] msix_data_r[NVEC];
  logic [31:0] msix_vc_r  [NVEC];

  // 配置写（MSI-X 表按表项展开，避免动态索引与组合/时序共享临时变量）
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      command_r     <= 16'd0;
      bar0_r        <= 32'd0;
      msix_msgctl_r <= 5'd0;
      for (int i = 0; i < NVEC; i++) begin
        msix_lo_r[i]   <= 32'd0;
        msix_hi_r[i]   <= 32'd0;
        msix_data_r[i] <= 32'd0;
        msix_vc_r[i]   <= 32'd0;      // bit0=1 表示该向量被屏蔽
      end
    end else if (cfg_we) begin
      if (cfg_addr == 12'h004) begin
        command_r <= cfg_wdata[15:0];
      end else if (cfg_addr == 12'h010) begin
        // 经典 BAR 尺寸探测：写全 1 回读尺寸掩码；否则存基址
        bar0_r <= (cfg_wdata == 32'hFFFF_FFFF) ? 32'hFFFF_F000
                                               : {cfg_wdata[31:12], 12'd0};
      end else if (cfg_addr == 12'h040) begin
        // 仅 bit15(使能)/bit14(掩码)/bit13:11(保留) 可写，表大小为只读
        msix_msgctl_r <= cfg_wdata[15:11];
      end
      for (int i = 0; i < NVEC; i++) begin
        if (cfg_addr == 12'(32'h050 + i * 16 + 0))  msix_lo_r[i]   <= cfg_wdata;
        if (cfg_addr == 12'(32'h050 + i * 16 + 4))  msix_hi_r[i]   <= cfg_wdata;
        if (cfg_addr == 12'(32'h050 + i * 16 + 8))  msix_data_r[i] <= cfg_wdata;
        if (cfg_addr == 12'(32'h050 + i * 16 + 12)) msix_vc_r[i]   <= cfg_wdata;
      end
    end
  end

  // 配置读
  always_comb begin
    cfg_rdata = 32'd0;
    if (cfg_addr == 12'h000) begin
      cfg_rdata = {DEVICE_ID, VENDOR_ID};
    end else if (cfg_addr == 12'h004) begin
      cfg_rdata = {16'h0010, command_r};          // STATUS.bit4=能力链表
    end else if (cfg_addr == 12'h008) begin
      cfg_rdata = {CLASS_CODE, 8'h01};            // REVISION=1
    end else if (cfg_addr == 12'h00C) begin
      cfg_rdata = 32'h0000_0000;                  // Type0，单功能
    end else if (cfg_addr == 12'h010) begin
      cfg_rdata = bar0_r;
    end else if (cfg_addr == 12'h02C) begin
      cfg_rdata = {16'h0001, VENDOR_ID};          // SUBSYS
    end else if (cfg_addr == 12'h034) begin
      cfg_rdata = {24'd0, CAP_PTR};
    end else if (cfg_addr == 12'h03C) begin
      cfg_rdata = 32'h0000_0100;                  // INT_PIN=1
    end else if (cfg_addr == 12'h040) begin
      // MSI-X 能力：表大小字段[10:0] 只读为 NVEC-1
      cfg_rdata = {8'h00, 8'h11, msix_msgctl_r, 11'(NVEC - 1)};
    end else if (cfg_addr == 12'h044) begin
      cfg_rdata = 32'h0000_0050;                  // 表偏移，BIR=0
    end else if (cfg_addr == 12'h048) begin
      cfg_rdata = 32'h0000_00A0;                  // PBA 偏移，BIR=0
    end else if (cfg_addr == 12'h0A0 || cfg_addr == 12'h0A4) begin
      // PBA：当前选定向量的挂起位
      cfg_rdata = (cfg_addr == 12'h0A0 && irq_valid)
                  ? (32'd1 << irq_vec) : 32'd0;
    end
    for (int i = 0; i < NVEC; i++) begin
      if (cfg_addr == 12'(32'h050 + i * 16 + 0))  cfg_rdata = msix_lo_r[i];
      if (cfg_addr == 12'(32'h050 + i * 16 + 4))  cfg_rdata = msix_hi_r[i];
      if (cfg_addr == 12'(32'h050 + i * 16 + 8))  cfg_rdata = msix_data_r[i];
      if (cfg_addr == 12'(32'h050 + i * 16 + 12)) cfg_rdata = msix_vc_r[i];
    end
  end

  // ---------------------------------------------------------------- MSI-X 输出
  logic vec_mask;

  always_comb begin
    vec_mask = 1'b0;
    for (int i = 0; i < NVEC; i++)
      if (irq_vec == 3'(i)) vec_mask = msix_vc_r[i][0];
  end

  assign msix_valid = irq && irq_valid && msix_msgctl_r[4] && !msix_msgctl_r[3] && !vec_mask;
  assign msix_vec   = irq_vec;
  assign msix_irq   = msix_valid;

endmodule
