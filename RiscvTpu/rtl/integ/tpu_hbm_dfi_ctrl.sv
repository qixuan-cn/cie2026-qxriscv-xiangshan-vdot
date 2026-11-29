//=============================================================================
// tpu_hbm_dfi_ctrl.sv -- HBM2e 控制器前端（DFI 5.0 子集）
//
// 对外请求/数据接口与 rtl/v2/tpu_hbm2e.sv 完全兼容（可直接替换）：
//   64 B flit 级 req/rd/wr，4 通道按 addr[9:8] 交织，每通道独立读写队列、
//   读优先、反压、带宽与每通道请求计数。
//
// 对 PHY 侧输出 DFI 5.0 的一个功能子集（1:1 时钟，便于行为仿真）：
//   dfi_cs_n / dfi_act_n / dfi_ras_n / dfi_cas_n / dfi_we_n
//   dfi_bank[3:0]（HBM2e 每伪通道 16 bank）
//   dfi_address[13:0]（ACT 时为 row，RD/WR 时为列偏移，本实现取 0）
//   dfi_wrdata_en / dfi_wrdata[511:0] / dfi_wrdata_mask[63:0]
//   dfi_rddata_en / dfi_rddata_valid / dfi_rddata[511:0]
//
// 每个 64 B flit 映射为一次 ACT + 一次 RD/WR（不分 bank 组流水、不做行命中
// 合并、不做 refresh 时序）。这些属于真实 HBM 控制器 IP 的时序/调度部分；
// 本模块负责"把请求变成合法 DFI 命令序列"，PHY 由厂商硬 IP 或
// tpu_hbm_dfi_model 行为模型承担。
//
// 地址映射（与 tpu_hbm2e 一致）：
//   line = addr[19:10], chan = addr[9:8], offset = addr[7:0]（须 0）
//   bank = addr[13:10], row = addr[27:14]
//=============================================================================
module tpu_hbm_dfi_ctrl #(
  parameter int CH = 4,
  parameter int QD = 4
)(
  input  logic          clk,
  input  logic          rst_n,

  // ---------------------------------------------------------- 请求口
  input  logic          req_valid,
  output logic          req_ready,
  input  logic          req_write,
  input  logic [31:0]   req_addr,
  input  logic [3:0]    req_len,
  input  logic [3:0]    req_tag,

  // ---------------------------------------------------------- 读数据口
  output logic [511:0]  rd_data,
  output logic          rd_valid,
  input  logic          rd_ready,
  output logic          rd_last,
  output logic [3:0]    rd_tag,

  // ---------------------------------------------------------- 写数据口
  input  logic [511:0]  wr_data,
  input  logic [63:0]   wr_strb,
  input  logic          wr_last,
  input  logic          wr_valid,
  output logic          wr_ready,
  output logic          wr_done,
  output logic [1:0]    wr_resp,

  // ---------------------------------------------------------- 状态/带宽
  output logic [CH-1:0]    ch_busy,
  output logic [63:0]      rd_bytes,
  output logic [63:0]      wr_bytes,
  output logic [CH*16-1:0] ch_req,

  // ---------------------------------------------------------- DFI 5.0 子集
  output logic [CH-1:0]        dfi_cs_n,
  output logic [CH-1:0]        dfi_act_n,
  output logic [CH-1:0]        dfi_ras_n,
  output logic [CH-1:0]        dfi_cas_n,
  output logic [CH-1:0]        dfi_we_n,
  output logic [CH-1:0][3:0]   dfi_bank,
  output logic [CH-1:0][13:0]  dfi_address,
  output logic [CH-1:0]        dfi_wrdata_en,
  output logic [CH-1:0][511:0] dfi_wrdata,
  output logic [CH-1:0][63:0]  dfi_wrdata_mask,
  output logic [CH-1:0]        dfi_rddata_en,
  input  logic [CH-1:0]        dfi_rddata_valid,
  input  logic [CH-1:0][511:0] dfi_rddata,
  input  logic                 dfi_init_done,

  // ---------------------------------------------------------- 调试
  output logic [31:0]          dbg_act_cnt,
  output logic [31:0]          dbg_rd_cnt,
  output logic [31:0]          dbg_wr_cnt
);

  localparam int QIW = (QD <= 1) ? 1 : $clog2(QD);
  localparam int PW  = QIW + 1;

  // ---------------------------------------------------------------- 通道队列
  // d=0 读，d=1 写
  logic [31:0]   q_addr [CH][2][QD];
  logic [3:0]    q_len  [CH][2][QD];
  logic [3:0]    q_tag  [CH][2][QD];
  logic [PW-1:0] q_rd   [CH][2];
  logic [PW-1:0] q_wr   [CH][2];

  logic [1:0]    ch_in;
  logic          empty_q [CH][2];
  logic          full_q  [CH][2];

  assign ch_in = req_addr[9:8];

  always_comb begin
    for (int c = 0; c < CH; c++) begin
      for (int d = 0; d < 2; d++) begin
        empty_q[c][d] = (q_rd[c][d] == q_wr[c][d]);
        full_q[c][d]  = ((q_wr[c][d] - q_rd[c][d]) == PW'(QD));
      end
    end
  end

  assign req_ready = req_valid ? !full_q[ch_in][req_write] : 1'b1;

  // ---------------------------------------------------------------- 通道状态
  typedef enum logic [3:0] {
    H_INIT, H_IDLE,
    H_RACT, H_RCMD, H_RWAIT, H_ROUT,
    H_WACC, H_WACT, H_WCMD, H_WFIN
  } hst_t;

  hst_t          hst   [CH];
  logic [31:0]   cur_addr [CH];
  logic [3:0]    cur_len  [CH];
  logic [3:0]    cur_pos  [CH];
  logic [3:0]    cur_tag  [CH];

  // 当前 flit 的有效地址：line 粒度 1 KB，故第 pos 个 flit 地址 +pos*1KB
  logic [31:0]   eff_addr [CH];
  always_comb begin
    for (int c = 0; c < CH; c++)
      eff_addr[c] = cur_addr[c] + ({28'd0, cur_pos[c]} << 10);
  end

  // 写数据锁存
  logic [511:0]  wlat_data [CH];
  logic [63:0]   wlat_strb [CH];
  logic          wlat_last [CH];

  // 读返回寄存器
  logic [CH-1:0]  ro_valid;
  logic [511:0]   ro_data [CH];
  logic [4:0]     ro_tag  [CH];
  logic           ro_last [CH];

  logic [15:0]   ch_req_cnt [CH];

  // 调试计数增量（组合统计，避免同一拍多通道互相覆盖）
  logic [3:0]    act_inc, rd_cmd_inc, wr_cmd_inc;

  // ---------------------------------------------------------------- 授权
  logic [CH-1:0] rd_gnt, wr_gnt;
  logic [1:0]    rd_sel, wr_sel;
  logic [1:0]    rd_ptr, wr_ptr;

  always_comb begin
    logic [1:0] idx;
    rd_gnt = '0;
    rd_sel = 2'd0;
    for (int k = 0; k < CH; k++) begin
      idx = 2'((int'(rd_ptr) + k) % CH);
      if ((rd_gnt == '0) && ro_valid[idx]) begin
        rd_gnt[idx] = 1'b1;
        rd_sel     = idx;
      end
    end
  end

  always_comb begin
    logic [1:0] idx;
    wr_gnt = '0;
    wr_sel = 2'd0;
    for (int k = 0; k < CH; k++) begin
      idx = 2'((int'(wr_ptr) + k) % CH);
      if ((wr_gnt == '0) && (hst[idx] == H_WACC)) begin
        wr_gnt[idx] = 1'b1;
        wr_sel     = idx;
      end
    end
  end

  always_comb begin
    act_inc    = 4'd0;
    rd_cmd_inc = 4'd0;
    wr_cmd_inc = 4'd0;
    for (int c = 0; c < CH; c++) begin
      if (hst[c] == H_RACT || hst[c] == H_WACT) act_inc    = act_inc + 4'd1;
      if (hst[c] == H_RCMD)                     rd_cmd_inc = rd_cmd_inc + 4'd1;
      if (hst[c] == H_WCMD)                     wr_cmd_inc = wr_cmd_inc + 4'd1;
    end
  end

  // ---------------------------------------------------------------- 外部数据口
  assign rd_valid = |ro_valid;
  assign rd_data  = ro_data[rd_sel];
  assign rd_tag   = ro_tag[rd_sel][3:0];
  assign rd_last  = ro_last[rd_sel];
  assign wr_ready = |wr_gnt;

  always_comb begin
    for (int c = 0; c < CH; c++)
      ch_busy[c] = (hst[c] != H_IDLE) || !empty_q[c][0] || !empty_q[c][1];
    for (int c = 0; c < CH; c++)
      ch_req[c*16 +: 16] = ch_req_cnt[c];
  end

  // ---------------------------------------------------------------- DFI 命令
  always_comb begin
    for (int c = 0; c < CH; c++) begin
      dfi_cs_n[c]        = 1'b1;
      dfi_act_n[c]       = 1'b1;
      dfi_ras_n[c]       = 1'b1;
      dfi_cas_n[c]       = 1'b1;
      dfi_we_n[c]        = 1'b1;
      dfi_bank[c]        = eff_addr[c][13:10];
      dfi_address[c]     = 14'd0;
      dfi_wrdata_en[c]   = 1'b0;
      dfi_wrdata[c]      = wlat_data[c];
      dfi_wrdata_mask[c] = ~wlat_strb[c];
      dfi_rddata_en[c]   = 1'b0;

      case (hst[c])
        H_RACT, H_WACT: begin
          dfi_cs_n[c]    = 1'b0;
          dfi_act_n[c]   = 1'b0;
          dfi_ras_n[c]   = 1'b0;
          dfi_cas_n[c]   = 1'b1;
          dfi_we_n[c]    = 1'b1;
          dfi_bank[c]    = eff_addr[c][13:10];
          dfi_address[c] = eff_addr[c][27:14];
        end
        H_RCMD: begin
          dfi_cs_n[c]      = 1'b0;
          dfi_act_n[c]     = 1'b1;
          dfi_ras_n[c]     = 1'b1;
          dfi_cas_n[c]     = 1'b0;
          dfi_we_n[c]      = 1'b1;
          dfi_bank[c]      = eff_addr[c][13:10];
          dfi_rddata_en[c] = 1'b1;
        end
        H_WCMD: begin
          dfi_cs_n[c]        = 1'b0;
          dfi_act_n[c]       = 1'b1;
          dfi_ras_n[c]       = 1'b1;
          dfi_cas_n[c]       = 1'b0;
          dfi_we_n[c]        = 1'b0;
          dfi_bank[c]        = eff_addr[c][13:10];
          dfi_wrdata_en[c]   = 1'b1;
          dfi_wrdata[c]      = wlat_data[c];
          dfi_wrdata_mask[c] = ~wlat_strb[c];
        end
        default: ;
      endcase
    end
  end

  // ---------------------------------------------------------------- 时序
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rd_bytes <= 64'd0;
      wr_bytes <= 64'd0;
      wr_done  <= 1'b0;
      wr_resp  <= 2'b00;
      rd_ptr   <= 2'd0;
      wr_ptr   <= 2'd0;
      ro_valid <= '0;
      dbg_act_cnt <= 32'd0;
      dbg_rd_cnt  <= 32'd0;
      dbg_wr_cnt  <= 32'd0;
      for (int c = 0; c < CH; c++) begin
        hst[c]        <= H_INIT;
        cur_addr[c]   <= 32'd0;
        cur_len[c]    <= 4'd1;
        cur_pos[c]    <= 4'd0;
        cur_tag[c]    <= 4'd0;
        wlat_data[c]  <= 512'd0;
        wlat_strb[c]  <= 64'd0;
        wlat_last[c]  <= 1'b0;
        ro_data[c]    <= 512'd0;
        ro_tag[c]     <= 5'd0;
        ro_last[c]    <= 1'b0;
        ch_req_cnt[c] <= 16'd0;
        q_rd[c][0]    <= '0;
        q_wr[c][0]    <= '0;
        q_rd[c][1]    <= '0;
        q_wr[c][1]    <= '0;
      end
    end else begin
      wr_done <= 1'b0;

      // ------------------------------------------------ 请求入队
      if (req_valid && req_ready) begin
        q_addr[ch_in][req_write][q_wr[ch_in][req_write][QIW-1:0]] <= req_addr;
        q_len [ch_in][req_write][q_wr[ch_in][req_write][QIW-1:0]] <= req_len;
        q_tag [ch_in][req_write][q_wr[ch_in][req_write][QIW-1:0]] <= req_tag;
        q_wr[ch_in][req_write] <= q_wr[ch_in][req_write] + PW'(1);
        ch_req_cnt[ch_in] <= ch_req_cnt[ch_in] + 16'd1;
      end

      // ------------------------------------------------ 读数据输出
      if (|ro_valid && rd_ready) begin
        rd_bytes <= rd_bytes + 64'd64;
        ro_valid[rd_sel] <= 1'b0;
        rd_ptr <= 2'((int'(rd_sel) + 1) % CH);
        if (ro_last[rd_sel]) begin
          q_rd[rd_sel][0] <= q_rd[rd_sel][0] + PW'(1);
          hst[rd_sel]     <= H_IDLE;
        end else begin
          cur_pos[rd_sel] <= cur_pos[rd_sel] + 4'd1;
          hst[rd_sel]     <= H_RACT;
        end
      end

      // ------------------------------------------------ 每通道状态机
      for (int c = 0; c < CH; c++) begin
        case (hst[c])
          H_INIT: begin
            if (dfi_init_done) hst[c] <= H_IDLE;
          end

          H_IDLE: begin
            // 只 peek 队头，完成时再出队，使 full_q 反映"在飞+排队"深度
            if (!empty_q[c][0]) begin
              cur_addr[c] <= q_addr[c][0][q_rd[c][0][QIW-1:0]];
              cur_len[c]  <= q_len[c][0][q_rd[c][0][QIW-1:0]];
              cur_tag[c]  <= q_tag[c][0][q_rd[c][0][QIW-1:0]];
              cur_pos[c]  <= 4'd0;
              hst[c]      <= H_RACT;
            end else if (!empty_q[c][1]) begin
              cur_addr[c] <= q_addr[c][1][q_rd[c][1][QIW-1:0]];
              cur_len[c]  <= q_len[c][1][q_rd[c][1][QIW-1:0]];
              cur_tag[c]  <= q_tag[c][1][q_rd[c][1][QIW-1:0]];
              cur_pos[c]  <= 4'd0;
              hst[c]      <= H_WACC;
            end
          end

          H_RACT: begin
            hst[c] <= H_RCMD;
          end

          H_RCMD: begin
            hst[c] <= H_RWAIT;
          end

          H_RWAIT: begin
            if (dfi_rddata_valid[c]) begin
              ro_data[c]  <= dfi_rddata[c];
              ro_tag[c]   <= {1'b0, cur_tag[c]};
              ro_last[c]  <= (cur_pos[c] + 4'd1 >= cur_len[c]);
              ro_valid[c] <= 1'b1;
              hst[c]      <= H_ROUT;
            end
          end

          H_ROUT: begin
            // 读数据在外部握手处统一清除（见上方全局块）
          end

          H_WACC: begin
            if (wr_valid && wr_gnt[c]) begin
              wlat_data[c] <= wr_data;
              wlat_strb[c] <= wr_strb;
              wlat_last[c] <= wr_last;
              wr_bytes     <= wr_bytes + 64'd64;
              hst[c]       <= H_WACT;
            end
          end

          H_WACT: begin
            hst[c] <= H_WCMD;
          end

          H_WCMD: begin
            hst[c] <= H_WFIN;
          end

          H_WFIN: begin
            if (wlat_last[c] || (cur_pos[c] + 4'd1 >= cur_len[c])) begin
              q_rd[c][1] <= q_rd[c][1] + PW'(1);
              wr_done    <= 1'b1;
              hst[c]     <= H_IDLE;
            end else begin
              cur_pos[c] <= cur_pos[c] + 4'd1;
              hst[c]     <= H_WACC;
            end
          end

          default: hst[c] <= H_IDLE;
        endcase
      end

      // 写授权轮转指针
      if (|wr_gnt) wr_ptr <= 2'((int'(wr_sel) + 1) % CH);

      // 调试计数
      dbg_act_cnt <= dbg_act_cnt + 32'(act_inc);
      dbg_rd_cnt  <= dbg_rd_cnt  + 32'(rd_cmd_inc);
      dbg_wr_cnt  <= dbg_wr_cnt  + 32'(wr_cmd_inc);
    end
  end

endmodule
