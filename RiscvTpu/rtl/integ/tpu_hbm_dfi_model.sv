//=============================================================================
// tpu_hbm_dfi_model.sv -- HBM2e PHY 行为模型（DFI 5.0 子集）
//
// 仅用于仿真：接收 tpu_hbm_dfi_ctrl 的 DFI 命令，维护 bank/row 与 64 B 行
// 存储，读命令后经 LAT 拍返回 dfi_rddata_valid/dfi_rddata。
//
// 明确的简化：
//   * 无 tCK/tRCD/tRP/tRAS/tFAW 等真实时序，仅固定 LAT 模拟读延迟；
//   * 无 refresh、无 ECC、无 bank group、无伪通道拆分；
//   * 存储按 (row*16+bank) mod LINES 索引，容量 LINES × 64 B × CH。
// 真实 HBM2e PHY 是厂商/晶圆厂硬 IP，本模型只保证 DFI 契约可仿真。
//=============================================================================
module tpu_hbm_dfi_model #(
  parameter int CH    = 4,
  parameter int LINES = 1024,
  parameter int LAT   = 4
)(
  input  logic                 clk,
  input  logic                 rst_n,

  // ---------------------------------------------------------- DFI 命令
  input  logic [CH-1:0]        dfi_cs_n,
  input  logic [CH-1:0]        dfi_act_n,
  input  logic [CH-1:0]        dfi_ras_n,
  input  logic [CH-1:0]        dfi_cas_n,
  input  logic [CH-1:0]        dfi_we_n,
  input  logic [CH-1:0][3:0]   dfi_bank,
  input  logic [CH-1:0][13:0]  dfi_address,
  input  logic [CH-1:0]        dfi_wrdata_en,
  input  logic [CH-1:0][511:0] dfi_wrdata,
  input  logic [CH-1:0][63:0]  dfi_wrdata_mask,
  input  logic [CH-1:0]        dfi_rddata_en,

  // ---------------------------------------------------------- 读返回/初始化
  output logic [CH-1:0]        dfi_rddata_valid,
  output logic [CH-1:0][511:0] dfi_rddata,
  output logic                 dfi_init_done
);

  logic [511:0] mem [CH][LINES];
  logic [3:0]   bank_r [CH];
  logic [13:0]  row_r  [CH];

  logic         pend   [CH];
  logic [7:0]   cnt    [CH];
  logic [3:0]   rb     [CH];
  logic [13:0]  rr     [CH];

  logic [7:0]   init_cnt;
  logic         init_done_r;

  function automatic int line_idx(input logic [13:0] row,
                                  input logic [3:0]  bank);
    line_idx = (int'(row) * 16 + int'(bank)) & (LINES - 1);
  endfunction

  assign dfi_init_done = init_done_r;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      init_cnt     <= 8'd0;
      init_done_r  <= 1'b0;
      dfi_rddata_valid <= '0;
      dfi_rddata       <= '0;
      for (int c = 0; c < CH; c++) begin
        bank_r[c] <= 4'd0;
        row_r[c]  <= 14'd0;
        pend[c]   <= 1'b0;
        cnt[c]    <= 8'd0;
        rb[c]     <= 4'd0;
        rr[c]     <= 14'd0;
      end
    end else begin
      // ------------------------------------------------ 初始化
      if (!init_done_r) begin
        init_cnt <= init_cnt + 8'd1;
        if (init_cnt >= 8'd15) init_done_r <= 1'b1;
      end

      for (int c = 0; c < CH; c++) begin
        // ------------------------------------------------ ACT：锁存 bank/row
        if (!dfi_cs_n[c] && !dfi_act_n[c]) begin
          bank_r[c] <= dfi_bank[c];
          row_r[c]  <= dfi_address[c];
        end

        // ------------------------------------------------ WR：按掩码落盘
        if (!dfi_cs_n[c] && dfi_act_n[c] && dfi_ras_n[c] && !dfi_cas_n[c]
            && !dfi_we_n[c] && dfi_wrdata_en[c]) begin
          for (int b = 0; b < 64; b++) begin
            if (!dfi_wrdata_mask[c][b])
              mem[c][line_idx(row_r[c], bank_r[c])][b*8 +: 8]
                <= dfi_wrdata[c][b*8 +: 8];
          end
        end

        // ------------------------------------------------ RD：登记读延迟
        if (!dfi_cs_n[c] && dfi_act_n[c] && dfi_ras_n[c] && !dfi_cas_n[c]
            && dfi_we_n[c] && dfi_rddata_en[c]) begin
          pend[c] <= 1'b1;
          cnt[c]  <= 8'(LAT);
          rb[c]   <= bank_r[c];
          rr[c]   <= row_r[c];
          dfi_rddata_valid[c] <= 1'b0;
        end else if (pend[c]) begin
          if (cnt[c] <= 8'd1) begin
            dfi_rddata[c]       <= mem[c][line_idx(rr[c], rb[c])];
            dfi_rddata_valid[c] <= 1'b1;
            pend[c]             <= 1'b0;
          end else begin
            cnt[c]              <= cnt[c] - 8'd1;
            dfi_rddata_valid[c] <= 1'b0;
          end
        end else begin
          dfi_rddata_valid[c] <= 1'b0;
        end
      end
    end
  end

endmodule
