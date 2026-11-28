//=============================================================================
// tpu_dma_engine.sv -- V1.5 DMA（AXI4 主口，多 beat 突发）
//
// 命令：dir=0 主机→L2（读 AXI，写 L2）；dir=1 L2→主机（读 L2，写 AXI）。
// 每次搬运 64 B 一行；len_bytes 必须为 64 的倍数，按行循环。
// AXI4 采用突发传输（ARLEN/AWLEN 最大 255，即单次最多 256 拍），
// 超过 256 行的搬运自动拆成多次突发。
//=============================================================================
module tpu_dma_engine (
  input  logic          clk,
  input  logic          rst_n,

  // ---------------------------------------------------------- 命令
  input  logic          start,
  input  logic          dir,          // 0: 主机→L2, 1: L2→主机
  input  logic [31:0]   host_addr,
  input  logic [1:0]    qid,
  input  logic [31:0]   l2_line,
  input  logic [31:0]   len_bytes,
  output logic          busy,
  output logic          done,
  output logic          err,
  output logic [7:0]    err_code,     // err 有效拍给出错误码（与 tpu_v15_pkg 对齐）

  // ---------------------------------------------------------- AXI4 读主口
  output logic [31:0]   m_araddr,
  output logic [7:0]    m_arlen,
  output logic          m_arvalid,
  input  logic          m_arready,
  input  logic [511:0]  m_rdata,
  input  logic [1:0]    m_rresp,
  input  logic          m_rlast,
  input  logic          m_rvalid,
  output logic          m_rready,

  // ---------------------------------------------------------- AXI4 写主口
  output logic [31:0]   m_awaddr,
  output logic [7:0]    m_awlen,
  output logic          m_awvalid,
  input  logic          m_awready,
  output logic [511:0]  m_wdata,
  output logic [63:0]   m_wstrb,
  output logic          m_wlast,
  output logic          m_wvalid,
  input  logic          m_wready,
  input  logic [1:0]    m_bresp,
  input  logic          m_bvalid,
  output logic          m_bready,

  // ---------------------------------------------------------- L2 写口
  output logic          l2_wr_en,
  output logic [1:0]    l2_wr_qid,
  output logic [31:0]   l2_wr_line,
  output logic [511:0]  l2_wr_data,
  input  logic          l2_wr_ovf,

  // ---------------------------------------------------------- L2 读口
  output logic          l2_rd_en,
  output logic [1:0]    l2_rd_qid,
  output logic [31:0]   l2_rd_line,
  input  logic [511:0]  l2_rd_data
);

  typedef enum logic [2:0] {
    D_IDLE, D_R_AR, D_R_WAIT, D_W_AR, D_W_SEND, D_W_B
  } dstate_t;

  // 错误码（数值与 tpu_v15_pkg 的 E_* 一致；此处不依赖包以免增加编译顺序约束）
  localparam logic [7:0] EC_NONE = 8'h00;
  localparam logic [7:0] EC_DEC  = 8'h07;   // AXI DECERR
  localparam logic [7:0] EC_AXI  = 8'h08;   // AXI SLVERR
  localparam logic [7:0] EC_DMA  = 8'h0D;   // 非法长度
  localparam logic [7:0] EC_OVF  = 8'h10;   // L2 越界

  dstate_t      state;
  logic [1:0]   qid_r;
  logic [31:0]  addr_r;       // 当前主机地址
  logic [31:0]  line_r;       // 当前 L2 行号
  logic [31:0]  beats_r;      // 剩余总行数
  logic [8:0]   brem_r;       // 本次突发剩余拍数（1..256）
  logic         rerr_r;       // 本次突发内出现过读响应错误
  logic         ovf_r;        // 本次突发内出现过 L2 越界
  logic [7:0]   ec_r;         // 首次错误的错误码（EC_NONE 表示尚无错误）

  // 本次突发拍数：min(剩余行数, 256)
  logic [8:0]   nbeat;
  assign nbeat = (beats_r > 32'd256) ? 9'd256 : beats_r[8:0];

  assign busy = (state != D_IDLE);
  assign err_code = ec_r;

  assign m_arvalid = (state == D_R_AR);
  assign m_araddr  = addr_r;
  assign m_arlen   = nbeat[7:0] - 8'd1;
  assign m_rready  = (state == D_R_WAIT);

  assign m_awvalid = (state == D_W_AR);
  assign m_awaddr  = addr_r;
  assign m_awlen   = nbeat[7:0] - 8'd1;
  assign m_wvalid  = (state == D_W_SEND);
  assign m_wdata   = l2_rd_data;
  assign m_wstrb   = {64{1'b1}};
  assign m_wlast   = (state == D_W_SEND) && (brem_r == 9'd1);
  assign m_bready  = (state == D_W_B);

  // 读响应每拍写入 L2 当前行；非 OKAY 的拍不落地
  assign l2_wr_en   = (state == D_R_WAIT) && m_rvalid && (m_rresp == 2'b00);
  assign l2_wr_qid  = qid_r;
  assign l2_wr_line = line_r;
  assign l2_wr_data = m_rdata;

  assign l2_rd_en   = (state == D_W_SEND);
  assign l2_rd_qid  = qid_r;
  assign l2_rd_line = line_r;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state   <= D_IDLE;
      qid_r   <= 2'd0;
      addr_r  <= 32'd0;
      line_r  <= 32'd0;
      beats_r <= 32'd0;
      brem_r  <= 9'd0;
      rerr_r  <= 1'b0;
      ovf_r   <= 1'b0;
      ec_r    <= EC_NONE;
      done    <= 1'b0;
      err     <= 1'b0;
    end else begin
      done <= 1'b0;
      err  <= 1'b0;

      case (state)
        D_IDLE: begin
          if (start) begin
            qid_r   <= qid;
            addr_r  <= host_addr;
            line_r  <= l2_line;
            beats_r <= len_bytes >> 6;
            rerr_r  <= 1'b0;
            ovf_r   <= 1'b0;
            if ((len_bytes == 32'd0) || ((len_bytes & 32'h3F) != 32'd0)) begin
              ec_r <= EC_DMA;
              err  <= 1'b1;
            end else begin
              ec_r  <= EC_NONE;
              state <= dir ? D_W_AR : D_R_AR;
            end
          end
        end

        // -------------------------------------------------- 主机→L2
        D_R_AR: begin
          if (m_arready) begin
            brem_r <= nbeat;
            state  <= D_R_WAIT;
          end
        end
        D_R_WAIT: begin
          if (m_rvalid) begin
            if (m_rresp != 2'b00) rerr_r <= 1'b1;
            if (l2_wr_ovf)        ovf_r  <= 1'b1;
            // 首次错误：AXI 响应错误优先于 L2 越界
            if ((m_rresp != 2'b00) && (ec_r == EC_NONE))
              ec_r <= (m_rresp == 2'b11) ? EC_DEC : EC_AXI;
            else if (l2_wr_ovf && (ec_r == EC_NONE))
              ec_r <= EC_OVF;

            addr_r  <= addr_r + 32'd64;
            line_r  <= line_r + 32'd1;
            beats_r <= beats_r - 32'd1;
            brem_r  <= brem_r - 9'd1;

            if (m_rlast) begin
              if (rerr_r || ovf_r || (m_rresp != 2'b00) || l2_wr_ovf) begin
                err   <= 1'b1;
                state <= D_IDLE;
              end else if (beats_r == 32'd1) begin
                done  <= 1'b1;
                state <= D_IDLE;
              end else begin
                state <= D_R_AR;
              end
            end
          end
        end

        // -------------------------------------------------- L2→主机
        D_W_AR: begin
          if (m_awready) begin
            brem_r <= nbeat;
            state  <= D_W_SEND;
          end
        end
        D_W_SEND: begin
          if (m_wready) begin
            addr_r  <= addr_r + 32'd64;
            line_r  <= line_r + 32'd1;
            beats_r <= beats_r - 32'd1;
            brem_r  <= brem_r - 9'd1;
            if (brem_r == 9'd1) state <= D_W_B;
          end
        end
        D_W_B: begin
          if (m_bvalid) begin
            if ((m_bresp != 2'b00) && (ec_r == EC_NONE))
              ec_r <= (m_bresp == 2'b11) ? EC_DEC : EC_AXI;
            if (m_bresp != 2'b00) begin
              err   <= 1'b1;
              state <= D_IDLE;
            end else if (beats_r == 32'd0) begin
              done  <= 1'b1;
              state <= D_IDLE;
            end else begin
              state <= D_W_AR;
            end
          end
        end

        default: state <= D_IDLE;
      endcase
    end
  end

endmodule
