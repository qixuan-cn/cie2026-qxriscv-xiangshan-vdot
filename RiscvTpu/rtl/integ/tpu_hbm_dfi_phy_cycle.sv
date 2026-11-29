//=============================================================================
// tpu_hbm_dfi_phy_cycle.sv -- HBM2e DFI 5.0 周期精准 PHY 仿真器（FAMSE 风格）
//
// 与 tpu_hbm_dfi_model（固定读延迟的行为模型）的区别：
//   * 建模行缓冲：每 bank 记录打开行，ACT 命中/换行分别计入 row_hit/row_miss；
//   * 建模时序代价：读延迟 = (T_RCD + T_CL + 换行惩罚T_RP) × PHY_RATIO，
//     换行按"隐式预充电"处理（控制器当前不发 PRE，见下）；
//   * 建模刷新：每 T_REFI 触发一次占用 T_RFC 的刷新窗口，窗口内读延迟叠加；
//   * 建模频率倒挂：PHY_RATIO 为 DFI 时钟与 PHY 有效工作节拍的比值，
//     用一个整数缩放统一体现"控制器快、PHY 慢"的效果；
//   * 输出性能计数（ref/hit/miss/cycles），供 C++ 侧性能后端采集。
//
// 明确的简化（诚实边界）：
//   * 无 DFI valid/ready 反压：控制器在本子集中假定命令总被接收，故本模型只
//     对"响应延迟/带宽代价"建模，不阻塞命令；吞吐仍由控制器状态机决定。
//   * 不做真实 CDC RTL：PHY_RATIO 以整数缩放延迟的方式近似频率倒挂，不是
//     跨时钟域的多比特握手。
//   * 不做 DRAM 合法性检查（tRAS/tFAW/tRRD 等硬约束），仅行缓冲 + 读延迟 +
//     刷新三个主要性能因素。真实 HBM2e PHY 为厂商/晶圆厂硬 IP。
//=============================================================================
module tpu_hbm_dfi_phy_cycle #(
  parameter int CH        = 4,
  parameter int LINES     = 1024,
  parameter int PHY_RATIO = 1,
  parameter int T_RCD     = 3,
  parameter int T_CL      = 4,
  parameter int T_RP      = 3,
  parameter int T_RFC     = 8,
  parameter int T_REFI    = 64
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
  output logic                 dfi_init_done,

  // ---------------------------------------------------------- 性能计数
  output logic [31:0]          phy_ref_cnt,
  output logic [31:0]          phy_row_hit,
  output logic [31:0]          phy_row_miss,
  output logic [31:0]          phy_cycles
);

  localparam int R  = (PHY_RATIO < 1) ? 1 : PHY_RATIO;
  localparam int NB = 16;                 // 每通道 bank 数

  logic [511:0] mem  [CH][LINES];
  logic         open [CH][NB];
  logic [13:0]  orow [CH][NB];

  // 读返回（控制器每通道同时最多一个未完成读，故单登记项足够）
  logic         rpend [CH];
  logic [7:0]   rdue  [CH];
  logic [3:0]   rbank [CH];
  logic [13:0]  rrow  [CH];

  // 换行惩罚（ACT 时写入，RD/WR 时消费）
  logic [7:0]   pen   [CH];

  // 刷新
  logic [31:0]  refi_rem [CH];
  logic [7:0]   ref_busy [CH];

  logic [7:0]   init_cnt;
  logic         init_done_r;

  logic [31:0]  ref_cnt_r;
  logic [31:0]  hit_cnt_r;
  logic [31:0]  miss_cnt_r;
  logic [31:0]  cyc_cnt_r;

  // 本拍各通道命令解码
  logic         is_act [CH];
  logic         is_rd  [CH];
  logic         is_wr  [CH];

  // 本拍计数增量（组合统计，避免多通道同拍互相覆盖）
  logic [3:0]   hit_inc;
  logic [3:0]   miss_inc;
  logic [3:0]   ref_inc;

  function automatic int line_idx(input logic [13:0] row,
                                  input logic [3:0]  bank);
    line_idx = (int'(row) * 16 + int'(bank)) & (LINES - 1);
  endfunction

  // 读命令的响应延迟（本拍）
  function automatic logic [7:0] rd_lat(input logic [7:0] penalty,
                                        input logic       refbusy);
    logic [7:0] base;
    base = 8'(T_RCD + T_CL) * 8'(R);
    rd_lat = base + penalty + (refbusy ? 8'(T_RFC) : 8'd0);
  endfunction

  assign dfi_init_done = init_done_r;
  assign phy_ref_cnt   = ref_cnt_r;
  assign phy_row_hit   = hit_cnt_r;
  assign phy_row_miss  = miss_cnt_r;
  assign phy_cycles    = cyc_cnt_r;

  always_comb begin
    for (int c = 0; c < CH; c++) begin
      is_act[c] = !dfi_cs_n[c] && !dfi_act_n[c];
      is_rd[c]  = !dfi_cs_n[c] &&  dfi_act_n[c] && dfi_ras_n[c] &&
                  !dfi_cas_n[c] &&  dfi_we_n[c] && dfi_rddata_en[c];
      is_wr[c]  = !dfi_cs_n[c] &&  dfi_act_n[c] && dfi_ras_n[c] &&
                  !dfi_cas_n[c] && !dfi_we_n[c] && dfi_wrdata_en[c];
    end
  end

  always_comb begin
    hit_inc  = 4'd0;
    miss_inc = 4'd0;
    ref_inc  = 4'd0;
    for (int c = 0; c < CH; c++) begin
      if (is_act[c]) begin
        if (open[c][dfi_bank[c]] && (orow[c][dfi_bank[c]] == dfi_address[c]))
          hit_inc = hit_inc + 4'd1;
        else if (open[c][dfi_bank[c]])
          miss_inc = miss_inc + 4'd1;
      end
      if (refi_rem[c] <= 32'd1)
        ref_inc = ref_inc + 4'd1;
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      init_cnt         <= 8'd0;
      init_done_r      <= 1'b0;
      dfi_rddata_valid <= '0;
      dfi_rddata       <= '0;
      ref_cnt_r        <= 32'd0;
      hit_cnt_r        <= 32'd0;
      miss_cnt_r       <= 32'd0;
      cyc_cnt_r        <= 32'd0;
      for (int c = 0; c < CH; c++) begin
        rpend[c]    <= 1'b0;
        rdue[c]     <= 8'd0;
        rbank[c]    <= 4'd0;
        rrow[c]     <= 14'd0;
        pen[c]      <= 8'd0;
        refi_rem[c] <= 32'(T_REFI);
        ref_busy[c] <= 8'd0;
        for (int b = 0; b < NB; b++) begin
          open[c][b] <= 1'b0;
          orow[c][b] <= 14'd0;
        end
      end
    end else begin
      cyc_cnt_r <= cyc_cnt_r + 32'd1;

      // ------------------------------------------------ 初始化
      if (!init_done_r) begin
        init_cnt <= init_cnt + 8'd1;
        if (init_cnt >= 8'(16 * R)) init_done_r <= 1'b1;
      end

      for (int c = 0; c < CH; c++) begin
        // ------------------------------------------------ 刷新计时
        if (ref_busy[c] != 8'd0)
          ref_busy[c] <= ref_busy[c] - 8'd1;
        if (refi_rem[c] <= 32'd1) begin
          refi_rem[c] <= 32'(T_REFI);
          ref_busy[c] <= 8'(T_RFC);
        end else begin
          refi_rem[c] <= refi_rem[c] - 32'd1;
        end

        // ------------------------------------------------ ACT：行缓冲 + 换行惩罚
        if (is_act[c]) begin
          if (open[c][dfi_bank[c]] && (orow[c][dfi_bank[c]] == dfi_address[c])) begin
            pen[c]    <= 8'd0;                   // 同行命中，无额外惩罚
          end else if (open[c][dfi_bank[c]]) begin
            pen[c]     <= 8'(T_RP) * 8'(R);      // 换行：隐式预充电
            orow[c][dfi_bank[c]] <= dfi_address[c];
          end else begin
            open[c][dfi_bank[c]] <= 1'b1;        // 冷启动：首次激活
            orow[c][dfi_bank[c]] <= dfi_address[c];
            pen[c]               <= 8'd0;
          end
        end

        // ------------------------------------------------ WR：按掩码落盘
        if (is_wr[c]) begin
          for (int b = 0; b < 64; b++) begin
            if (!dfi_wrdata_mask[c][b])
              mem[c][line_idx(orow[c][dfi_bank[c]], dfi_bank[c])][b*8 +: 8]
                <= dfi_wrdata[c][b*8 +: 8];
          end
        end

        // ------------------------------------------------ RD：按建模延迟返回
        if (is_rd[c]) begin
          rpend[c] <= 1'b1;
          rdue[c]  <= rd_lat(pen[c], ref_busy[c] != 8'd0);
          rbank[c] <= dfi_bank[c];
          rrow[c]  <= orow[c][dfi_bank[c]];
          dfi_rddata_valid[c] <= 1'b0;
        end else if (rpend[c]) begin
          if (rdue[c] <= 8'd1) begin
            dfi_rddata[c]       <= mem[c][line_idx(rrow[c], rbank[c])];
            dfi_rddata_valid[c] <= 1'b1;
            rpend[c]            <= 1'b0;
          end else begin
            rdue[c]             <= rdue[c] - 8'd1;
            dfi_rddata_valid[c] <= 1'b0;
          end
        end else begin
          dfi_rddata_valid[c] <= 1'b0;
        end
      end

      // ------------------------------------------------ 计数器（本拍增量，按通道累加）
      hit_cnt_r  <= hit_cnt_r  + 32'(hit_inc);
      miss_cnt_r <= miss_cnt_r + 32'(miss_inc);
      ref_cnt_r  <= ref_cnt_r  + 32'(ref_inc);
    end
  end

endmodule
