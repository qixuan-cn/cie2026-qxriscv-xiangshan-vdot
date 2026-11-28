//=============================================================================
// tpu_host_mem.sv -- V1.5 仿真用主机内存模型
//
// 只用于 Verilator 仿真：为 V1.5 顶层的 hm_* 主口提供 1 拍延迟的读写，
// 另开后门端口供 C++ testbench 预装载 SQ/描述符、回读 CQ。
// 综合时不存在本文件。
//=============================================================================
module tpu_host_mem
  import tpu_v15_pkg::*;
#(
  parameter int MEM_BYTES = 1 << 18          // 256 KiB
) (
  input  logic          clk,
  input  logic          rst_n,
  // ---------------------------------------------------------- 主口
  input  logic          hm_rd_req,
  input  logic [ADDR_W-1:0] hm_rd_addr,
  output logic [DESC_W-1:0] hm_rd_data,
  output logic          hm_rd_ack,
  input  logic          hm_wr_req,
  input  logic [ADDR_W-1:0] hm_wr_addr,
  input  logic [127:0]  hm_wr_data,
  input  logic [15:0]   hm_wr_strb,
  output logic          hm_wr_ack,
  // ---------------------------------------------------------- 后门（4 B 粒度）
  input  logic          bb_we,
  input  logic [19:0]   bb_addr,
  input  logic [31:0]   bb_wdata,
  input  logic [3:0]    bb_wstrb,
  input  logic          bb_re,
  output logic [31:0]   bb_rdata
);

  localparam int MEM_WORDS = MEM_BYTES / 4;
  localparam int IDX_W     = $clog2(MEM_WORDS);

  logic [31:0] mem [0:MEM_WORDS-1];

  logic                rd_pend;
  logic [ADDR_W-1:0]   rd_addr_r;
  logic                wr_pend;
  logic [ADDR_W-1:0]   wr_addr_r;
  logic [127:0]        wr_data_r;
  logic [15:0]         wr_strb_r;

  // 字地址索引：显式按 IDX_W 截断，避免未用位/宽度告警
  logic [IDX_W-1:0]    rd_widx, wr_widx, bb_widx;
  assign rd_widx = IDX_W'(rd_addr_r >> 2);
  assign wr_widx = IDX_W'(wr_addr_r >> 2);
  assign bb_widx = IDX_W'(bb_addr  >> 2);

  // ---------------------------------------------------------------- 读数据
  always_comb begin
    hm_rd_data = '0;
    for (int j = 0; j < 32; j++) begin
      hm_rd_data[j*32 +: 32] = mem[rd_widx + IDX_W'(j)];
    end
  end

  assign bb_rdata = bb_re ? mem[bb_widx] : 32'd0;

  // ---------------------------------------------------------------- 时序
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rd_pend   <= 1'b0;
      wr_pend   <= 1'b0;
      rd_addr_r <= '0;
      wr_addr_r <= '0;
      wr_data_r <= '0;
      wr_strb_r <= '0;
      hm_rd_ack <= 1'b0;
      hm_wr_ack <= 1'b0;
    end else begin
      hm_rd_ack <= 1'b0;
      hm_wr_ack <= 1'b0;

      // 读：锁存地址，下一拍返回
      if (hm_rd_req && !rd_pend) begin
        rd_pend   <= 1'b1;
        rd_addr_r <= hm_rd_addr;
      end else if (rd_pend) begin
        rd_pend   <= 1'b0;
        hm_rd_ack <= 1'b1;
      end

      // 写：锁存，下一拍写入并应答
      if (hm_wr_req && !wr_pend) begin
        wr_pend   <= 1'b1;
        wr_addr_r <= hm_wr_addr;
        wr_data_r <= hm_wr_data;
        wr_strb_r <= hm_wr_strb;
      end else if (wr_pend) begin
        for (int j = 0; j < 4; j++) begin
          for (int b = 0; b < 4; b++) begin
            if (wr_strb_r[j*4 + b]) begin
              mem[wr_widx + IDX_W'(j)][b*8 +: 8]
                <= wr_data_r[j*32 + b*8 +: 8];
            end
          end
        end
        wr_pend   <= 1'b0;
        hm_wr_ack <= 1'b1;
      end

      // 后门写（优先级最高）
      if (bb_we) begin
        for (int b = 0; b < 4; b++) begin
          if (bb_wstrb[b]) begin
            mem[bb_widx][b*8 +: 8] <= bb_wdata[b*8 +: 8];
          end
        end
      end
    end
  end

endmodule
