//=============================================================================
// tpu_dma_arb.sv -- N 路 DMA 通道 → 单个 tpu_mem_if 的请求/数据仲裁
//
// 请求：轮询（round-robin）从各通道选取一个突发请求提交给 mem_if；读请求
// 优先于写请求，避免“写突发需等待在途读排空”阻塞新读请求的提交。
//   * 读：req_tag = 通道号，mem_if 返回 rd_tag 后据此把读数据/响应分发给
//     对应通道；rd_ready 取对应通道的 rd_ready。
//   * 写：一旦写突发请求被接收即独占所有权（wr_owner），直到 wr_done；
//     期间不再提交任何新请求，W 数据/写响应仅路由给所有者。
//
// 约定：NCH 为 2 的幂，TAG_W = log2(NCH)。
//=============================================================================
module tpu_dma_arb #(
  parameter int NCH   = 4,
  parameter int TAG_W = 2
) (
  input  logic          clk,
  input  logic          rst_n,

  // ---------------------------------------------------------- 通道请求
  input  logic [NCH-1:0]        ch_req_valid,
  input  logic [NCH-1:0]        ch_req_write,
  input  logic [NCH-1:0][31:0]  ch_req_addr,
  input  logic [NCH-1:0][8:0]   ch_req_beats,
  output logic [NCH-1:0]        ch_req_ready,

  // ---------------------------------------------------------- 读数据下发
  // 读数据/响应由 mem_if 直接广播给各通道，仲裁器只负责 valid/ready 路由。
  output logic [NCH-1:0]        ch_rd_valid,
  input  logic [NCH-1:0]        ch_rd_ready,

  // ---------------------------------------------------------- 写数据上行
  input  logic [NCH-1:0][511:0] ch_wr_data,
  input  logic [NCH-1:0][63:0]  ch_wr_strb,
  input  logic [NCH-1:0]        ch_wr_last,
  input  logic [NCH-1:0]        ch_wr_valid,
  output logic [NCH-1:0]        ch_wr_ready,
  output logic [NCH-1:0]        ch_wr_done,

  // ---------------------------------------------------------- mem_if 请求口
  output logic          req_valid,
  input  logic          req_ready,
  output logic          req_write,
  output logic [31:0]   req_addr,
  output logic [8:0]    req_beats,
  output logic [TAG_W-1:0] req_tag,

  // ---------------------------------------------------------- mem_if 读数据口
  input  logic          rd_valid,
  output logic          rd_ready,
  input  logic [TAG_W-1:0] rd_tag,

  // ---------------------------------------------------------- mem_if 写数据口
  output logic [511:0]  wr_data,
  output logic [63:0]   wr_strb,
  output logic          wr_last,
  output logic          wr_valid,
  input  logic          wr_ready,
  input  logic          wr_done
);

  localparam int IDX = $clog2(NCH);

  // ---------------------------------------------------------------- 状态
  logic [IDX-1:0] rr_ptr;
  logic           wr_active;
  logic [IDX-1:0] wr_owner;

  logic [NCH-1:0] read_req, write_req;
  assign read_req  = ch_req_valid & ~ch_req_write;
  assign write_req = ch_req_valid &  ch_req_write;

  // ---------------------------------------------------------------- 轮询选择
  logic        grant_valid;
  logic [IDX-1:0] grant_idx;
  logic        found;

  always_comb begin
    grant_valid = 1'b0;
    grant_idx   = rr_ptr;
    found       = 1'b0;
    // 先读：从 rr_ptr 起找第一个读请求
    for (int k = 0; k < NCH; k++) begin
      if (!found && read_req[IDX'(rr_ptr + IDX'(k))]) begin
        found       = 1'b1;
        grant_valid = 1'b1;
        grant_idx   = rr_ptr + IDX'(k);
      end
    end
    // 无读请求时再选写请求
    if (!found) begin
      for (int k = 0; k < NCH; k++) begin
        if (!found && write_req[IDX'(rr_ptr + IDX'(k))]) begin
          found       = 1'b1;
          grant_valid = 1'b1;
          grant_idx   = rr_ptr + IDX'(k);
        end
      end
    end
  end

  // ---------------------------------------------------------------- 请求提交
  assign req_valid = grant_valid && !wr_active;
  assign req_write = ch_req_write[grant_idx];
  assign req_addr  = ch_req_addr [grant_idx];
  assign req_beats = ch_req_beats[grant_idx];
  assign req_tag   = TAG_W'(grant_idx);

  always_comb begin
    ch_req_ready = '0;
    if (req_valid && req_ready) ch_req_ready[grant_idx] = 1'b1;
  end

  // ---------------------------------------------------------------- 读数据分发
  assign rd_ready = ch_rd_ready[rd_tag];

  always_comb begin
    for (int c = 0; c < NCH; c++)
      ch_rd_valid[c] = rd_valid && (rd_tag == TAG_W'(c));
  end

  // ---------------------------------------------------------------- 写数据路由
  assign wr_data  = ch_wr_data[wr_owner];
  assign wr_strb  = ch_wr_strb[wr_owner];
  assign wr_last  = ch_wr_last[wr_owner];
  assign wr_valid = wr_active && ch_wr_valid[wr_owner];

  always_comb begin
    ch_wr_ready = '0;
    ch_wr_done  = '0;
    if (wr_active) begin
      ch_wr_ready[wr_owner] = wr_ready;
      ch_wr_done [wr_owner] = wr_done;
    end
  end

  // ---------------------------------------------------------------- 状态更新
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rr_ptr    <= '0;
      wr_active <= 1'b0;
      wr_owner  <= '0;
    end else begin
      if (req_valid && req_ready) begin
        rr_ptr <= grant_idx + IDX'(1);
        if (ch_req_write[grant_idx]) begin
          wr_active <= 1'b1;
          wr_owner  <= grant_idx;
        end
      end
      if (wr_active && wr_done)
        wr_active <= 1'b0;
    end
  end

endmodule
