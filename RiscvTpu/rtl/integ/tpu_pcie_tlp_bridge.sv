//=============================================================================
// tpu_pcie_tlp_bridge.sv -- openCologne PCIe 栈的 SOC 侧 TLP 桥
//
// openCologne-PCIE（BSD-3-Clause）把 PCIe 事务层暴露成两条 64-bit AXI-Stream：
//   m_axis_rx：主机 → EP 的 TLP（本模块输入）
//   s_axis_tx：EP → 主机 的 TLP（本模块输出）
// 其原设计在这两条流后面接 eduBOS5 软核（soc_top）。本项目用本模块替换
// soc_top，把 TLP 直接翻译到 V1.5 既有的 cfg_* 配置口与 BAR0 AXI4-Lite
// 从口，从而复用 tpu_pcie_top 的配置空间、CSR、命令队列与 MSI-X。
//
// TLP 流格式（与 openCologne trn_rx 一致）：
//   * 每拍 64-bit，DW0 在 [31:0]、DW1 在 [63:32]（小端）；
//   * tkeep 恒为 8'hFF，tlast 标记一个 TLP 的最后一拍；
//   * 3DW 头占 2 拍（第 2 拍高 32-bit 是填充或首个 payload DW）；
//   * 4DW 头占 2 拍，payload 从第 3 拍开始。
//
// 支持的最小闭环：
//   * MRd / MWr（3DW 与 4DW 头），地址取低 12-bit 访问 BAR0；
//   * CfgRd0 / CfgWr0（Type-0 配置空间，偏移 12-bit）；
//   * 读请求生成 CplD；不支持或越界请求生成 UR Completion（无 payload）；
//   * MWr/CfgWr 无完成，与 PCIe 语义一致。
// payload 上限 MAX_PAYLOAD_DW 个 DW（默认 8，即 32 B），足够 CSR/队列门铃。
//
// 说明：这是"事务层流到本项目寄存器接口"的适配器，不是 PCIe MAC/PHY 本身；
// MAC/DLL/TL/PHY 由 openCologne 提供（Gen1 x1 PIO，见 docs/09）。
//=============================================================================
module tpu_pcie_tlp_bridge #(
  parameter logic [15:0] COMPLETER_ID   = 16'h0000,
  parameter int          MAX_PAYLOAD_DW = 8
)(
  input  logic         clk,
  input  logic         rst_n,

  // ---------------------------------------------------------- 主机 → EP（来自 pcie_core）
  input  logic [63:0]  m_axis_rx_tdata,
  input  logic [7:0]   m_axis_rx_tkeep,
  input  logic         m_axis_rx_tlast,
  input  logic         m_axis_rx_tvalid,
  output logic         m_axis_rx_tready,
  /* verilator lint_off UNUSEDSIGNAL */   // 仅用 tuser[1]（err_fwd）
  input  logic [9:0]   m_axis_rx_tuser,
  /* verilator lint_on UNUSEDSIGNAL */

  // ---------------------------------------------------------- EP → 主机（送往 pcie_core）
  output logic [63:0]  s_axis_tx_tdata,
  output logic [7:0]   s_axis_tx_tkeep,
  output logic         s_axis_tx_tlast,
  output logic         s_axis_tx_tvalid,
  input  logic         s_axis_tx_tready,
  output logic [3:0]   s_axis_tx_tuser,

  // ---------------------------------------------------------- 配置空间（EP 桩）
  output logic         cfg_we,
  output logic [11:0]  cfg_addr,
  output logic [31:0]  cfg_wdata,
  input  logic [31:0]  cfg_rdata,

  // ---------------------------------------------------------- BAR0 AXI4-Lite 主口
  output logic [31:0]  s_awaddr,
  output logic         s_awvalid,
  input  logic         s_awready,
  output logic [31:0]  s_wdata,
  output logic [3:0]   s_wstrb,
  output logic         s_wvalid,
  input  logic         s_wready,
  input  logic [1:0]   s_bresp,
  input  logic         s_bvalid,
  output logic         s_bready,
  output logic [31:0]  s_araddr,
  output logic         s_arvalid,
  input  logic         s_arready,
  input  logic [31:0]  s_rdata,
  input  logic [1:0]   s_rresp,
  input  logic         s_rvalid,
  output logic         s_rready,

  // ---------------------------------------------------------- 统计/调试
  output logic [31:0]  stat_req,
  output logic [31:0]  stat_cpl,
  output logic [31:0]  stat_err,
  output logic         busy
);

  localparam logic [4:0] TYPE_MEM  = 5'd0;
  localparam logic [4:0] TYPE_CFG0 = 5'd4;

  localparam logic [2:0] CPL_SC = 3'd0;
  localparam logic [2:0] CPL_UR = 3'd1;

  // 完成头 DW0：Fmt / Type / Length
  localparam logic [31:0] CPL_HDR_DATA = (32'd2 << 29) | (32'd10 << 24) | 32'd1;
  localparam logic [31:0] CPL_HDR_NONE = (32'd0 << 29) | (32'd10 << 24) | 32'd0;

  localparam int         PWD = (MAX_PAYLOAD_DW < 2) ? 1 : $clog2(MAX_PAYLOAD_DW);

  typedef enum logic [3:0] {
    S_IDLE,
    S_BEAT1,
    S_PAYLOAD,
    S_DRAIN,
    S_EXEC,
    S_CFG_WR,
    S_CFG_RD,
    S_AXI_AW,
    S_AXI_B,
    S_AXI_AR,
    S_AXI_R,
    S_CPL0,
    S_CPL1
  } st_e;

  st_e         st;

  // 接收缓冲
  /* verilator lint_off UNUSEDSIGNAL */   // hdr0 只用到 Fmt/Type/Length 字段
  logic [31:0] hdr0, hdr1;
  /* verilator lint_on UNUSEDSIGNAL */
  logic [31:0] pl [MAX_PAYLOAD_DW];
  logic [4:0]  pl_cnt;
  logic [4:0]  pl_need;
  logic [15:0] req_rid;
  logic [7:0]  req_tag;
  logic [3:0]  req_fbe, req_lbe;
  logic [31:0] req_addr;
  logic [4:0]  req_type;
  logic        req_is_wr;
  logic        req_oversize;
  logic        req_bad;          // tkeep 不完整或 tuser.err_fwd

  // 执行阶段
  logic [3:0]  dw_i;
  logic [31:0] wr_base;
  logic        aw_done, w_done;

  // 完成缓冲
  logic [31:0] cpl_dw0, cpl_dw1, cpl_dw2, cpl_dw3;
  logic        cpl_has_data;

  // ---------------------------------------------------------------- 输入握手
  assign m_axis_rx_tready = (st == S_IDLE) || (st == S_BEAT1) ||
                            (st == S_PAYLOAD) || (st == S_DRAIN);

  assign s_axis_tx_tkeep = 8'hFF;
  assign s_axis_tx_tuser = 4'h0;

  // ---------------------------------------------------------------- 输出驱动
  wire [31:0] cur_wr_addr = wr_base + {26'd0, dw_i, 2'b00};
  wire [31:0] cur_wr_data = pl[dw_i[PWD-1:0]];

  logic [3:0] cur_wstrb;
  always_comb begin
    if (pl_cnt <= 5'd1) cur_wstrb = req_fbe & req_lbe;
    else if (dw_i == 4'd0) cur_wstrb = req_fbe;
    else if (dw_i + 4'd1 == pl_cnt) cur_wstrb = req_lbe;
    else cur_wstrb = 4'hF;
  end

  always_comb begin
    cfg_we    = (st == S_CFG_WR);
    cfg_addr  = req_addr[11:0];
    cfg_wdata = pl[0];

    s_awaddr  = cur_wr_addr;
    s_wdata   = cur_wr_data;
    s_wstrb   = cur_wstrb;
    s_awvalid = (st == S_AXI_AW) && !aw_done;
    s_wvalid  = (st == S_AXI_AW) && !w_done;
    s_bready  = (st == S_AXI_B);
    s_araddr  = {20'd0, req_addr[11:0]};
    s_arvalid = (st == S_AXI_AR);
    s_rready  = (st == S_AXI_R);

    s_axis_tx_tvalid = (st == S_CPL0) || (st == S_CPL1);
    s_axis_tx_tdata  = (st == S_CPL0) ? {cpl_dw1, cpl_dw0}
                                      : {(cpl_has_data ? cpl_dw3 : 32'd0), cpl_dw2};
    s_axis_tx_tlast  = (st == S_CPL1);

    busy = (st != S_IDLE);
  end

  // ---------------------------------------------------------------- 状态机
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st           <= S_IDLE;
      hdr0         <= 32'd0;
      hdr1         <= 32'd0;
      pl_cnt       <= 5'd0;
      pl_need      <= 5'd0;
      req_rid      <= 16'd0;
      req_tag      <= 8'd0;
      req_fbe      <= 4'd0;
      req_lbe      <= 4'd0;
      req_addr     <= 32'd0;
      req_type     <= 5'd0;
      req_is_wr    <= 1'b0;
      req_oversize <= 1'b0;
      req_bad      <= 1'b0;
      dw_i         <= 4'd0;
      wr_base      <= 32'd0;
      aw_done      <= 1'b0;
      w_done       <= 1'b0;
      cpl_dw0      <= 32'd0;
      cpl_dw1      <= 32'd0;
      cpl_dw2      <= 32'd0;
      cpl_dw3      <= 32'd0;
      cpl_has_data <= 1'b0;
      stat_req     <= 32'd0;
      stat_cpl     <= 32'd0;
      stat_err     <= 32'd0;
      for (int i = 0; i < MAX_PAYLOAD_DW; i++) pl[i] <= 32'd0;
    end else begin
      case (st)
        // ------------------------------------------------------ 拍 0：DW0/DW1
        S_IDLE: begin
          if (m_axis_rx_tvalid) begin
            hdr0 <= m_axis_rx_tdata[31:0];
            hdr1 <= m_axis_rx_tdata[63:32];
            req_bad <= (m_axis_rx_tkeep != 8'hFF) || m_axis_rx_tuser[1];
            if (m_axis_rx_tlast) begin
              stat_err <= stat_err + 32'd1;
              st       <= S_IDLE;
            end else begin
              st <= S_BEAT1;
            end
          end
        end

        // ------------------------------------------------------ 拍 1：DW2/DW3
        S_BEAT1: begin
          if (m_axis_rx_tvalid) begin
            logic [1:0] fmt;
            logic [4:0] typ;
            logic [9:0] len;
            logic       is4;
            logic       has_data;
            logic       first_in_beat;

            fmt     = hdr0[30:29];
            typ     = hdr0[28:24];
            len     = hdr0[9:0];
            is4     = fmt[0];
            has_data = fmt[1];

            req_rid <= hdr1[31:16];
            req_tag <= hdr1[15:8];
            req_fbe <= hdr1[3:0];
            req_lbe <= hdr1[7:4];
            req_type <= typ;
            req_is_wr <= has_data;
            req_oversize <= (len > 10'(MAX_PAYLOAD_DW));
            req_bad <= req_bad | (m_axis_rx_tkeep != 8'hFF) |
                       m_axis_rx_tuser[1];
            pl_need <= has_data ? (len == 10'd0 ? 5'(MAX_PAYLOAD_DW) : 5'(len))
                                : 5'd0;
            pl_cnt  <= 5'd0;

            // 地址
            if (typ == TYPE_CFG0)
              req_addr <= {20'd0, m_axis_rx_tdata[11:2], 2'b00};
            else if (is4)
              req_addr <= {m_axis_rx_tdata[63:34], 2'b00};
            else
              req_addr <= {m_axis_rx_tdata[31:2], 2'b00};

            // 3DW+data：本拍高 32-bit 即首个 payload DW
            first_in_beat = 1'b0;
            if (!is4 && has_data && len != 10'd0) begin
              pl[0] <= m_axis_rx_tdata[63:32];
              pl_cnt <= 5'd1;
              first_in_beat = 1'b1;
            end

            if (len > 10'(MAX_PAYLOAD_DW)) begin
              st <= S_DRAIN;
            end else if (!has_data || (len == 10'd0)) begin
              st <= S_EXEC;
            end else if (first_in_beat && len == 10'd1) begin
              st <= S_EXEC;
            end else begin
              st <= S_PAYLOAD;
            end
          end
        end

        // ------------------------------------------------------ 后续 payload
        S_PAYLOAD: begin
          if (m_axis_rx_tvalid) begin
            logic [4:0] n;
            n = pl_cnt;
            if (n < 5'(MAX_PAYLOAD_DW)) begin
              pl[n[PWD-1:0]] <= m_axis_rx_tdata[31:0];
              n = n + 5'd1;
            end
            if (n < 5'(MAX_PAYLOAD_DW) && n < pl_need) begin
              pl[n[PWD-1:0]] <= m_axis_rx_tdata[63:32];
              n = n + 5'd1;
            end
            pl_cnt <= n;
            if (n >= pl_need || m_axis_rx_tlast) st <= S_EXEC;
          end
        end

        // ------------------------------------------------------ 超长请求：排空到 tlast
        S_DRAIN: begin
          if (m_axis_rx_tvalid && m_axis_rx_tlast) st <= S_EXEC;
        end

        // ------------------------------------------------------ 译码与分派
        S_EXEC: begin
          stat_req <= stat_req + 32'd1;

          if (req_oversize || req_bad) begin
            stat_err <= stat_err + 32'd1;
            if (!req_is_wr) begin
              cpl_dw0 <= CPL_HDR_NONE;
              cpl_dw1 <= {COMPLETER_ID, CPL_UR, 1'b0, 12'd0};
              cpl_dw2 <= {req_rid, req_tag, 1'b0, req_addr[6:0]};
              cpl_dw3 <= 32'd0;
              cpl_has_data <= 1'b0;
              st <= S_CPL0;
            end else begin
              st <= S_IDLE;
            end
          end else if (req_type == TYPE_MEM) begin
            if (req_is_wr) begin
              wr_base <= req_addr;
              dw_i    <= 4'd0;
              aw_done <= 1'b0;
              w_done  <= 1'b0;
              st      <= S_AXI_AW;
            end else if (hdr0[9:0] != 10'd1) begin
              cpl_dw0 <= CPL_HDR_NONE;
              cpl_dw1 <= {COMPLETER_ID, CPL_UR, 1'b0, 12'd0};
              cpl_dw2 <= {req_rid, req_tag, 1'b0, req_addr[6:0]};
              cpl_dw3 <= 32'd0;
              cpl_has_data <= 1'b0;
              stat_err <= stat_err + 32'd1;
              st <= S_CPL0;
            end else begin
              st <= S_AXI_AR;
            end
          end else if (req_type == TYPE_CFG0) begin
            if (req_addr[11:8] != 4'd0) begin
              // 仅支持配置空间前 256 B（ext_reg=0）
              if (!req_is_wr) begin
                cpl_dw0 <= CPL_HDR_NONE;
                cpl_dw1 <= {COMPLETER_ID, CPL_UR, 1'b0, 12'd0};
                cpl_dw2 <= {req_rid, req_tag, 1'b0, req_addr[6:0]};
                cpl_dw3 <= 32'd0;
                cpl_has_data <= 1'b0;
                st <= S_CPL0;
              end else begin
                st <= S_IDLE;
              end
              stat_err <= stat_err + 32'd1;
            end else if (req_is_wr) begin
              st <= S_CFG_WR;
            end else begin
              st <= S_CFG_RD;
            end
          end else begin
            stat_err <= stat_err + 32'd1;
            if (!req_is_wr) begin
              cpl_dw0 <= CPL_HDR_NONE;
              cpl_dw1 <= {COMPLETER_ID, CPL_UR, 1'b0, 12'd0};
              cpl_dw2 <= {req_rid, req_tag, 1'b0, 7'd0};
              cpl_dw3 <= 32'd0;
              cpl_has_data <= 1'b0;
              st <= S_CPL0;
            end else begin
              st <= S_IDLE;
            end
          end
        end

        // ------------------------------------------------------ 配置空间写
        S_CFG_WR: begin
          st <= S_IDLE;
        end

        // ------------------------------------------------------ 配置空间读
        S_CFG_RD: begin
          cpl_dw3 <= cfg_rdata;
          cpl_dw0 <= CPL_HDR_DATA;
          cpl_dw1 <= {COMPLETER_ID, CPL_SC, 1'b0, 12'd4};
          cpl_dw2 <= {req_rid, req_tag, 1'b0, req_addr[6:0]};
          cpl_has_data <= 1'b1;
          st <= S_CPL0;
        end

        // ------------------------------------------------------ AXIL 写
        S_AXI_AW: begin
          if (s_awready) aw_done <= 1'b1;
          if (s_wready)  w_done  <= 1'b1;
          if ((aw_done || s_awready) && (w_done || s_wready)) begin
            st <= S_AXI_B;
          end
        end

        // ------------------------------------------------------ AXIL 写响应
        S_AXI_B: begin
          if (s_bvalid) begin
            if (s_bresp != 2'b00) stat_err <= stat_err + 32'd1;
            if (dw_i + 4'd1 < pl_cnt) begin
              dw_i    <= dw_i + 4'd1;
              aw_done <= 1'b0;
              w_done  <= 1'b0;
              st      <= S_AXI_AW;
            end else begin
              st <= S_IDLE;
            end
          end
        end

        // ------------------------------------------------------ AXIL 读
        S_AXI_AR: begin
          if (s_arready) st <= S_AXI_R;
        end

        S_AXI_R: begin
          if (s_rvalid) begin
            if (s_rresp != 2'b00) begin
              cpl_dw0 <= CPL_HDR_NONE;
              cpl_dw1 <= {COMPLETER_ID, CPL_UR, 1'b0, 12'd0};
              cpl_dw2 <= {req_rid, req_tag, 1'b0, req_addr[6:0]};
              cpl_dw3 <= 32'd0;
              cpl_has_data <= 1'b0;
              stat_err <= stat_err + 32'd1;
              st <= S_CPL0;
            end else begin
              cpl_dw3 <= s_rdata;
              cpl_dw0 <= CPL_HDR_DATA;
              cpl_dw1 <= {COMPLETER_ID, CPL_SC, 1'b0, 12'd4};
              cpl_dw2 <= {req_rid, req_tag, 1'b0, req_addr[6:0]};
              cpl_has_data <= 1'b1;
              st <= S_CPL0;
            end
          end
        end

        // ------------------------------------------------------ 完成拍 0/1
        S_CPL0: begin
          if (s_axis_tx_tready) st <= S_CPL1;
        end

        S_CPL1: begin
          if (s_axis_tx_tready) begin
            stat_cpl <= stat_cpl + 32'd1;
            st <= S_IDLE;
          end
        end

        default: st <= S_IDLE;
      endcase
    end
  end

endmodule
