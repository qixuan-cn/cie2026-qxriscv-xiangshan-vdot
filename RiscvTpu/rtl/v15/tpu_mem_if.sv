//=============================================================================
// tpu_mem_if.sv -- 通用 AXI4 主口（512-bit 突发 + 读 outstanding）
//
// 把"请求口（一次突发）"翻译成 AXI4 读写通道：
//   * 读：请求入队后立即发 AR，最多 OUTSTANDING 个突发同时在途；R 通道按
//     入队顺序返回（单 ID，AXI 保证同 ID 顺序），由消费方 rd_ready 反压。
//   * 写：一次只处理一个写突发（AW→W→B），W 数据由请求方按拍流式给出。
//
// 请求口约定：req_beats ∈ [1, 256]，req_addr 需 64 B 对齐（由上游保证）。
// 读/写不在同一时刻混用（req_ready 内部会互斥），与 dma_engine 的单方向
// 命令语义一致。
//=============================================================================
module tpu_mem_if #(
  parameter int OUTSTANDING = 4,     // 读 outstanding 突发数（建议 2 的幂，>=2）
  parameter int TAG_W       = 2      // 读请求 tag 位宽（多通道分发用）
) (
  input  logic          clk,
  input  logic          rst_n,

  // ---------------------------------------------------------- 请求口
  input  logic          req_valid,
  output logic          req_ready,
  input  logic          req_write,     // 0=读突发，1=写突发
  input  logic [31:0]   req_addr,
  input  logic [8:0]    req_beats,     // 1..256
  input  logic [TAG_W-1:0] req_tag,    // 随读请求入队，返回时经 rd_tag 标识

  // ---------------------------------------------------------- 读数据口
  output logic [511:0]  rd_data,
  output logic          rd_valid,
  input  logic          rd_ready,
  output logic          rd_last,
  output logic [1:0]    rd_resp,
  output logic [TAG_W-1:0] rd_tag,     // 当前返回读突发所属 tag

  // ---------------------------------------------------------- 写数据口
  input  logic [511:0]  wr_data,
  input  logic [63:0]   wr_strb,
  input  logic          wr_last,
  input  logic          wr_valid,
  output logic          wr_ready,

  // ---------------------------------------------------------- 写响应
  output logic          wr_done,
  output logic [1:0]    wr_resp,

  // ---------------------------------------------------------- AXI4 主口
  output logic [31:0]   m_araddr,
  output logic [7:0]    m_arlen,
  output logic          m_arvalid,
  input  logic          m_arready,
  input  logic [511:0]  m_rdata,
  input  logic [1:0]    m_rresp,
  input  logic          m_rlast,
  input  logic          m_rvalid,
  output logic          m_rready,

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
  output logic          m_bready
);

  localparam int IDX_W = (OUTSTANDING <= 2) ? 1 : $clog2(OUTSTANDING);
  localparam int PTR_W = IDX_W + 1;

  // ---------------------------------------------------------------- 读请求队列
  logic [31:0]      q_addr [OUTSTANDING];
  logic [8:0]       q_beats[OUTSTANDING];
  logic [TAG_W-1:0] q_tag  [OUTSTANDING];
  logic [PTR_W-1:0] q_wr, q_ar, q_rd;   // 入队 / 已发 AR / 已完成

  logic [PTR_W-1:0] rd_pending;
  logic             rd_full;

  assign rd_pending = q_wr - q_rd;
  assign rd_full    = (rd_pending == PTR_W'(OUTSTANDING));

  // ---------------------------------------------------------------- 写通道状态
  typedef enum logic [1:0] { W_IDLE, W_AW, W_DATA, W_B } wst_t;
  wst_t        wstate;
  logic        w_have;
  logic [31:0] w_addr;
  logic [8:0]  w_beats;

  logic rd_idle, wr_idle;
  assign rd_idle = (q_wr == q_rd);
  assign wr_idle = (wstate == W_IDLE) && !w_have;

  // 读请求：队列有空位且写通道空闲；写请求：读全部完成且写通道空闲
  assign req_ready = req_write ? (wr_idle && rd_idle && (q_ar == q_wr))
                               : (!rd_full && (wstate == W_IDLE));

  // ---------------------------------------------------------------- AR 发号
  logic [IDX_W-1:0] ar_idx;
  assign ar_idx = q_ar[IDX_W-1:0];

  assign m_arvalid = (q_ar != q_wr);
  assign m_araddr  = q_addr[ar_idx];
  assign m_arlen   = q_beats[ar_idx][7:0] - 8'd1;

  // ---------------------------------------------------------------- R 返回
  assign rd_data  = m_rdata;
  assign rd_valid = m_rvalid;
  assign rd_last  = m_rlast;
  assign rd_resp  = m_rresp;
  assign rd_tag   = q_tag[q_rd[IDX_W-1:0]];
  assign m_rready = rd_ready;

  // ---------------------------------------------------------------- 写通道
  assign m_awvalid = (wstate == W_AW);
  assign m_awaddr  = w_addr;
  assign m_awlen   = 8'((w_beats - 9'd1));

  assign m_wvalid  = (wstate == W_DATA) && wr_valid;
  assign m_wdata   = wr_data;
  assign m_wstrb   = wr_strb;
  assign m_wlast   = wr_last;
  assign wr_ready  = (wstate == W_DATA) && m_wready;

  assign m_bready  = (wstate == W_B);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      q_wr    <= '0;
      q_ar    <= '0;
      q_rd    <= '0;
      wstate  <= W_IDLE;
      w_have  <= 1'b0;
      w_addr  <= 32'd0;
      w_beats <= 9'd1;
      wr_done <= 1'b0;
      wr_resp <= 2'b00;
    end else begin
      wr_done <= 1'b0;

      // 读请求入队
      if (req_valid && req_ready && !req_write) begin
        q_addr [q_wr[IDX_W-1:0]] <= req_addr;
        q_beats[q_wr[IDX_W-1:0]] <= req_beats;
        q_tag  [q_wr[IDX_W-1:0]] <= req_tag;
        q_wr <= q_wr + PTR_W'(1);
      end

      // 读请求发 AR
      if (m_arvalid && m_arready)
        q_ar <= q_ar + PTR_W'(1);

      // 读突发完成（最后一拍）
      if (m_rvalid && m_rready && m_rlast)
        q_rd <= q_rd + PTR_W'(1);

      // 写请求接收
      if (req_valid && req_ready && req_write) begin
        w_addr  <= req_addr;
        w_beats <= req_beats;
        w_have  <= 1'b1;
        wstate  <= W_AW;
      end

      case (wstate)
        W_AW: begin
          if (m_awready) wstate <= W_DATA;
        end
        W_DATA: begin
          if (wr_valid && wr_ready && wr_last) wstate <= W_B;
        end
        W_B: begin
          if (m_bvalid) begin
            wr_done <= 1'b1;
            wr_resp <= m_bresp;
            w_have  <= 1'b0;
            wstate  <= W_IDLE;
          end
        end
        default: ;   // W_IDLE：保留请求接收时对 wstate 的赋值
      endcase
    end
  end

endmodule
