//=============================================================================
// tpu_mxu.sv -- 8 列 x 64 深精确整数点积阵列 + fp32 epilogue（WPB=2）
//
// V2 起每拍处理 2 个权重块（WPB=2）：int8/fp8/bf16 的 64 B 权重块成对读取
// （第二权重读口 + 第二 ACT 读口），8 列 × 128 = 1024 MAC/cycle；int4/tern、
// group 量化与 2:4 稀疏仍走单块路径（标度字布局按块独立，后续再配对）。
//
// epilogue 与 MAC 解耦（P0-2）：每个 (col, jg) 完成时把累加器快照进 ping-pong
// 双 bank 之一，主状态机只需等目标 bank 空出即可继续下一个 (col, jg) 的 MAC；
// 独立 epilogue 进程按元素顺序读 bank，经“发射 → ×Sw → ×scale → relu →
// +C_old”五级流水每拍写回一个输出。关键路径从 359 级降到 149 级（f_add），
// F_ACC 的 C_old 在 p3 发起 TMEM 读、p4 寄存，不与 f_add 同拍叠加。
//
// 与模型的一致性：所有浮点都走 tpu_pkg 的 f_mul/f_add/f_i2f48/f_scale_pow2；
// WPB=2 只是把相邻两个块的精确整数和/浮点顺序累加合并到一拍，数值契约不变。
//=============================================================================
module tpu_mxu
  import tpu_pkg::*;
#(
  // DRAM 读延迟（拍）。0 = 组合读，与 V1 基线逐周期一致。
  parameter int RD_LATENCY = 0
)
(
  input  logic         clk,
  input  logic         rst_n,
  // 命令
  input  logic         start,
  input  logic [6:0]   d_m,
  input  logic [15:0]  d_n,
  input  logic [15:0]  d_k,
  input  logic [1:0]   d_prec,
  input  logic [1:0]   d_group,     // 00=off 01=G32 10=G64 11=G128（仅 int4）
  input  logic [1:0]   d_fmt,       // fp8 格式：00=E4M3 01=E5M2 10=bf16
  input  logic         d_sparse,    // 2:4 结构化稀疏（仅 int8）
  input  logic [7:0]   d_flags,
  input  logic [31:0]  d_a_addr,
  input  logic [31:0]  d_scale_addr,
  input  logic [15:0]  d_srs,
  input  logic [15:0]  d_k0,
  input  logic [31:0]  d_lda,
  input  logic [31:0]  d_ldc,
  input  logic [31:0]  d_c_addr,
  input  logic [31:0]  d_b_addr,
  output logic         done,
  output logic         err_ovf,
  output logic [63:0]  mac_count,
  output logic         stall_mem,
  // 权重块读口（DRAM）
  output logic [31:0]  w_raddr,
  input  logic [511:0] w_rdata,
  output logic [31:0]  w_raddr1,     // WPB=2 第二块
  input  logic [511:0] w_rdata1,
  // scale 读口（DRAM，4 B 窗口）
  output logic [31:0]  s_raddr,
  input  logic [31:0]  s_rdata,
  // ACT 读口（两组，WPB=2 时同拍读相邻两个 block）
  output logic [10:0]  act_idx [MCOLS],
  input  logic [511:0] act_dat [MCOLS],
  input  logic [63:0]  act_scl [MCOLS],
  output logic [10:0]  act_idx1 [MCOLS],
  input  logic [511:0] act_dat1 [MCOLS],
  input  logic [63:0]  act_scl1 [MCOLS],
  // TMEM
  output logic [13:0]  tm_raddr0,
  input  logic [31:0]  tm_rdata0,
  output logic         tm_we,
  output logic [13:0]  tm_waddr,
  output logic [31:0]  tm_wdata,
  // 调试
  output logic [31:0]  dbg_acc0,
  output logic [31:0]  dbg_acc1
);

  // ---------------------------------------------------------------- 状态
  typedef enum logic [3:0] {
    MX_IDLE, MX_SW, MX_WR, MX_CALC, MX_DONE,
    MX_GFEED, MX_GSW, MX_JEND, MX_FIN
  } mx_state_t;

  mx_state_t           state;
  logic [15:0]         cfg_n;
  logic [6:0]          cfg_m;
  logic [15:0]         cfg_k, cfg_kb;
  logic [1:0]          cfg_prec;
  logic [1:0]          cfg_fmt;        // 00=E4M3 01=E5M2 10=bf16
  logic                cfg_sparse;     // 2:4 稀疏（int8 权重）
  logic [7:0]          cfg_flags;
  logic [31:0]         cfg_a, cfg_sc;
  logic [15:0]         cfg_srs, cfg_k0;
  logic [31:0]         cfg_lda, cfg_ldc, cfg_c, cfg_b;
  logic [15:0]         col;
  logic [2:0]          jg;
  logic [5:0]          kb_i;
  logic [2:0]          rwait;          // DRAM 读等待计数
  logic signed [63:0]  acc [MCOLS];
  logic [31:0]         acc_f32 [MCOLS];  // fp8/bf16：逐元素 fp32 顺序累加器
  logic [31:0]         sw_reg;
  logic [31:0]         sa_reg [MCOLS];

  // group 量化模式（int4，group∈{32,64,128}）：组内精确整数、组间 fp32 累加
  logic [1:0]          cfg_group;      // 00=off，其余为 G 码
  logic [6:0]          cfg_ngrp;       // ceil(K/G)
  logic [3:0]          cfg_nsub;       // G/16（每组的 16 元子块数）
  logic signed [23:0]  sbuf [MCOLS][4];// 当前 block 的 4 个 16 元子块和
  logic signed [31:0]  gsub [MCOLS];   // 未关闭组的整数部分和
  logic [3:0]          gsub_n;         // 已并入的 16 元子块数
  logic [1:0]          sub_i;          // 当前 block 内的子块号 0..3
  logic [6:0]          g_gi;           // 当前组号
  logic [31:0]         g_acc [MCOLS];  // 组间 fp32 累加器

  // ---------------------------------------------------------------- epilogue 快照
  // P0-2：算完的 (col,jg) 快照进 ping-pong 双 bank，epilogue 进程按元素
  // 顺序读出（每拍 1 个），主状态机只需在目标 bank 空出后即可推进，不必
  // 等整批写回完成。写回路径被拆成 4 级流水，最深一级是一次 f_add。
  logic signed [63:0]  epi_acc  [2][MCOLS];
  logic [31:0]         epi_accf [2][MCOLS];
  logic [31:0]         epi_gacc [2][MCOLS];
  logic [31:0]         epi_sa   [2][MCOLS];
  logic [31:0]         epi_sw   [2];
  logic [1:0]          epi_prec [2];
  logic                epi_grp  [2];
  logic [15:0]         epi_col  [2];
  logic [2:0]          epi_jg   [2];
  logic                bank_has_data [2];
  logic                wr_bank;        // 主状态机下次推入的 bank
  logic                push_bank;      // 本拍推入的 bank
  logic                push_pulse;
  logic                epi_bank;       // 当前正在发射的 bank（最早未服务）
  logic [2:0]          epi_cnt;        // 当前 bank 内元素号 0..7
  // epilogue 流水（p1..p4 为寄存器级，p5 为组合输出级）
  logic [31:0]         p1_v, p1_sc, p1_sw;
  logic                p1_grp, p1_dw, p1_vld;
  logic [13:0]         p1_addr;
  logic [31:0]         p2_v, p2_sc;
  logic                p2_grp, p2_dw, p2_vld;
  logic [13:0]         p2_addr;
  logic [31:0]         p3_v;
  logic                p3_dw, p3_vld;
  logic [13:0]         p3_addr;
  logic [31:0]         p4_v, p4_cold;
  logic                p4_dw, p4_vld;
  logic [13:0]         p4_addr;
  // 发射级组合量
  logic                iss_en;
  logic [2:0]          iss_c;
  logic [31:0]         ln_v, ln_sc, ln_sw;
  logic                ln_grp, ln_dw;
  logic [13:0]         ln_addr;
  logic                bank_free;

  // ---------------------------------------------------------------- 组合地址
  logic [31:0] blk_b, srs_eff;
  logic [6:0]  blk_cnt;
  logic [6:0]  cnt_a, cnt_b;
  logic        bf16_blk;
  logic        wpb2_run;

  assign bf16_blk = (cfg_prec == 2'd3) && (cfg_fmt == 2'd2);
  assign wpb2_run = (WPB >= 2) && ((cfg_prec == 2'd0) || (cfg_prec == 2'd3)) &&
                    (cfg_group == 2'd0) && !cfg_sparse;

  // srs = 0 表示紧凑排列（行内只有实际用到的 block）
  always_comb begin
    if (cfg_srs != 16'd0)
      srs_eff = 32'(cfg_srs);
    else if ((cfg_prec == 2'd0) || (cfg_prec == 2'd3))
      srs_eff = 32'd4 + 32'(cfg_kb);
    else
      srs_eff = 32'd8 + 32'd4 * 32'(cfg_kb);
  end

  // 末块可能的不足一个整块（bf16 每块 32 元素，其余 64；不足按 0 参与）
  always_comb begin
    if (kb_i == 6'(cfg_kb - 16'd1)) begin
      if (bf16_blk)
        blk_cnt = 7'(cfg_k - (16'(kb_i) << 5));
      else
        blk_cnt = 7'(cfg_k - (16'(kb_i) << 6));
    end else begin
      blk_cnt = bf16_blk ? 7'd32 : 7'd64;
    end
    // WPB=2：当前块（A）与相邻块（B）的元素数
    cnt_a = blk_cnt;
    if ((16'(kb_i) + 16'd1) >= cfg_kb) begin
      cnt_b = 7'd0;
    end else if ((16'(kb_i) + 16'd1) == (cfg_kb - 16'd1)) begin
      if (bf16_blk)
        cnt_b = 7'(cfg_k - ((16'(kb_i) + 16'd1) << 5));
      else
        cnt_b = 7'(cfg_k - ((16'(kb_i) + 16'd1) << 6));
    end else begin
      cnt_b = bf16_blk ? 7'd32 : 7'd64;
    end
  end

  always_comb begin
    blk_b = 32'(blk_bytes(cfg_prec));
    w_raddr  = 32'(cfg_a) + 32'(col) * cfg_lda + 32'(kb_i) * blk_b;
    w_raddr1 = 32'(cfg_a) + 32'(col) * cfg_lda + (32'(kb_i) + 32'd1) * blk_b;
    if (state == MX_GSW)
      // group 模式：每列 ngrp 个连续 fp32 组尺度
      s_raddr = 32'(cfg_sc) + 32'(col) * 32'(cfg_ngrp) * 32'd4 + 32'(g_gi) * 32'd4;
    else if (cfg_group != 2'd0)
      s_raddr = 32'(cfg_sc) + 32'(col) * 32'(cfg_ngrp) * 32'd4;
    else if (state == MX_SW)
      s_raddr = 32'(cfg_sc) + 32'(col) * srs_eff;
    else if ((cfg_prec == 2'd0) || (cfg_prec == 2'd3))
      s_raddr = 32'(cfg_sc) + 32'(col) * srs_eff + 32'd4 + 32'(cfg_k0) + 32'(kb_i);
    else
      s_raddr = 32'(cfg_sc) + 32'(col) * srs_eff + 32'd8 + 32'd4 * (32'(cfg_k0) + 32'(kb_i));
  end

  always_comb begin
    for (int c = 0; c < MCOLS; c++) begin
      act_idx[c]  = 11'(cfg_b + 32'((jg * MCOLS + c) * ACT_BLOCKS + kb_i));
      act_idx1[c] = 11'(cfg_b + 32'((jg * MCOLS + c) * ACT_BLOCKS) + 32'(kb_i) + 32'd1);
    end
  end

  // ---------------------------------------------------------------- group 求和
  function automatic logic signed [23:0] grp_sum(
    input logic [511:0] ab,
    input logic [511:0] wb,
    input logic [1:0]   prec,
    input int           g,
    input int           cnt
  );
    logic signed [15:0] a, w, p;
    logic signed [23:0] s;
    logic [7:0]         byt;
    logic [3:0]         nib;
    logic [1:0]         code;
    int                 i, e;
    s = 24'sd0;
    for (i = 0; i < GROUP; i++) begin
      e = g * GROUP + i;
      if (e < cnt) begin
        a = $signed({{8{ab[e*8 + 7]}}, ab[e*8 +: 8]});
        if (prec == 2'd0) begin
          w = $signed({{8{wb[e*8 + 7]}}, wb[e*8 +: 8]});
        end else if (prec == 2'd1) begin
          byt = wb[(e/2)*8 +: 8];
          nib = 4'((byt >> (4 * (e % 2))) & 8'h0F);
          w   = $signed({{12{nib[3]}}, nib});
        end else begin
          byt  = wb[(e/4)*8 +: 8];
          code = 2'(byt >> (2 * (e % 4)));
          w    = (code == 2'd1) ? 16'sd1 : (code == 2'd2) ? -16'sd1 : 16'sd0;
        end
        p = 16'(a * w);
        s = s + {{8{p[15]}}, p};
      end
    end
    return s;
  endfunction

  // int8 单个权重块的精确贡献（4 个 group，mul=1，块内与块间均为整数精确和）
  function automatic logic signed [63:0] i8_block(
    input logic [511:0] ab,
    input logic [511:0] wb,
    input logic [63:0]  ascl,
    input logic [7:0]   dw,
    input int           cnt
  );
    logic signed [63:0] s;
    logic signed [23:0] gs;
    int                 sh;
    s = 64'sd0;
    for (int g = 0; g < NGROUP; g++) begin
      sh = w_shift(2'd0) - int'(dw) - int'(ascl[(4+g)*8 +: 8]);
      if (sh >= 0) begin
        gs = grp_sum(ab, wb, 2'd0, g, cnt);
        s  = s + ({{40{gs[23]}}, gs} <<< sh);
      end
    end
    return s;
  endfunction

  // ---------------------------------------------------------------- fp8 累加
  // 块内按元素升序做 fp32 顺序累加：acc = f_add(acc, f_mul(a, w))。
  // WPB=2 时先算 A 块再算 B 块，保持全局元素升序（与参考模型同序）。
  function automatic logic [31:0] fp8_dot(
    input logic [31:0]  init,
    input logic [511:0] ab,
    input logic [511:0] wb,
    input logic         e5m2,
    input int           cnt
  );
    logic [31:0] s;
    s = init;
    for (int e = 0; e < D; e++) begin
      if (e < cnt)
        s = f_add(s, f_mul(f_p8tof32(ab[e*8 +: 8], e5m2),
                           f_p8tof32(wb[e*8 +: 8], e5m2)));
    end
    return s;
  endfunction

  // ---------------------------------------------------------------- bf16 累加
  // 每块 32 个 bf16（64 B，2 B/元素），块内按元素升序 fp32 顺序累加。
  function automatic logic [31:0] bf16_dot(
    input logic [31:0]  init,
    input logic [511:0] ab,
    input logic [511:0] wb,
    input int           cnt
  );
    logic [31:0] s;
    s = init;
    for (int e = 0; e < D/2; e++) begin
      if (e < cnt)
        s = f_add(s, f_mul(f_bf16tof32(ab[e*16 +: 16]),
                           f_bf16tof32(wb[e*16 +: 16])));
    end
    return s;
  endfunction

  // ---------------------------------------------------------------- 2:4 稀疏解码
  // 权重块（int8，64 B）：[0:31] 为压缩数据（每组 4 元保留 2 个非零，按组序、组内升序），
  // [32:39] 为 64-bit 元数据（16 组，每组 4-bit 位置掩码，bit p=1 表示位置 p 非零）。
  function automatic logic signed [7:0] sparse_w8(
    input logic [511:0] wb,
    input int           e
  );
    logic [63:0] meta;
    logic [3:0]  mask, low;
    int          g, p, idx;
    g    = e >> 2;
    p    = e & 3;
    meta = wb[32*8 +: 64];
    mask = 4'((meta >> (4 * g)) & 64'hF);
    if (!mask[p]) return 8'sd0;
    low  = mask & ((4'd1 << p) - 4'd1);
    idx  = g * 2 + $countones(low);
    return $signed(wb[idx*8 +: 8]);
  endfunction

  // 把一个稀疏权重块展开成 64 个 int8 的稠密块（剪枝位置补 0）
  function automatic logic [511:0] sparse_expand(input logic [511:0] wb);
    logic [511:0] out;
    for (int e = 0; e < D; e++)
      out[e*8 +: 8] = 8'(sparse_w8(wb, e));
    return out;
  endfunction

  // ---------------------------------------------------------------- 派生
  logic [31:0] nxt_jg;
  assign nxt_jg = 32'(jg + 3'd1) * 32'(MCOLS);
  assign dbg_acc0  = acc[0][31:0];
  assign dbg_acc1  = acc[1][31:0];

  // ---------------------------------------------------------------- epilogue 发射
  // 每个 bank 的 8 个元素按 epi_cnt 顺序读出；元素值 / i2f48 / scale 在发射
  // 级组合求值（与 i2f48 并行），随后进入 p1..p4 流水，最深一级是一次 f_add。
  assign iss_en = bank_has_data[epi_bank] ||
                  (push_pulse && (push_bank == epi_bank));
  assign iss_c  = epi_cnt;

  always_comb begin
    ln_v  = epi_grp[epi_bank] ? epi_gacc[epi_bank][iss_c] :
            ((epi_prec[epi_bank] == 2'd3) ? epi_accf[epi_bank][iss_c]
                                          : f_i2f48(48'(epi_acc[epi_bank][iss_c])));
    ln_sw = epi_sw[epi_bank];
    if (epi_grp[epi_bank])
      ln_sc = 32'h0;
    else if (epi_prec[epi_bank] == 2'd3)
      ln_sc = epi_sa[epi_bank][iss_c];
    else
      ln_sc = f_scale_pow2(epi_sa[epi_bank][iss_c], -w_shift(epi_prec[epi_bank]));
    ln_grp  = epi_grp[epi_bank];
    ln_dw   = (32'(epi_jg[epi_bank]) * 32'(MCOLS) + 32'(iss_c) < 32'(cfg_m));
    ln_addr = 14'(32'(cfg_c) + (32'(epi_jg[epi_bank]) * 32'(MCOLS) + 32'(iss_c)) *
                     (cfg_ldc >> 2) + 32'(epi_col[epi_bank]));
  end

  // 目标 bank 可用：空，或本拍正好发射完它的最后一个元素（同拍覆盖安全）
  assign bank_free = (!bank_has_data[wr_bank] &&
                      !(push_pulse && (push_bank == wr_bank))) ||
                     (iss_en && (epi_bank == wr_bank) && (epi_cnt == 3'd7));

  // TMEM：F_ACC 的 C_old 在 p3 级发起读、p4 级寄存结果，使 SRAM 读不落在
  // f_add 的同一条组合路径上；写数据在 p4 -> p5 组合级求出。
  assign tm_raddr0 = (cfg_flags[F_ACC] && p3_vld && p3_dw) ? p3_addr : 14'd0;
  assign tm_we     = p4_vld && p4_dw;
  assign tm_waddr  = p4_addr;
  assign tm_wdata  = cfg_flags[F_ACC] ? f_add(p4_cold, p4_v) : p4_v;

  // 下一个 (col,jg) 开始 K 循环的入口状态（WPB=2 且零延迟时直接进 MX_CALC）
  function automatic mx_state_t job_entry_state();
    if (cfg_group != 2'd0) return MX_WR;
    if (wpb2_run && (RD_LATENCY == 0)) return MX_CALC;
    return MX_WR;
  endfunction

  // 提交一个 (col,jg) 作业：快照累加器进 wr_bank，并推进到下一个作业
  task automatic push_job();
    epi_sw[wr_bank]   <= sw_reg;
    epi_prec[wr_bank] <= cfg_prec;
    epi_grp[wr_bank]  <= (cfg_group != 2'd0);
    epi_col[wr_bank]  <= col;
    epi_jg[wr_bank]   <= jg;
    for (int c = 0; c < MCOLS; c++) begin
      epi_acc[wr_bank][c]  <= acc[c];
      epi_accf[wr_bank][c] <= acc_f32[c];
      epi_gacc[wr_bank][c] <= g_acc[c];
      epi_sa[wr_bank][c]   <= sa_reg[c];
    end
    push_bank  <= wr_bank;
    push_pulse <= 1'b1;
    wr_bank    <= ~wr_bank;
    kb_i   <= 6'd0;
    sub_i  <= 2'd0;
    gsub_n <= 4'd0;
    g_gi   <= 7'd0;
    for (int c = 0; c < MCOLS; c++) begin
      gsub[c]  <= 32'sd0;
      g_acc[c] <= 32'h0;
    end
    if (nxt_jg < 32'(cfg_m)) begin
      jg    <= jg + 3'd1;
      state <= job_entry_state();
    end else if (32'(col) + 32'd1 < 32'(cfg_n)) begin
      col   <= col + 16'd1;
      jg    <= 3'd0;
      state <= (cfg_group != 2'd0) ? MX_WR : MX_SW;
    end else begin
      state <= MX_FIN;
    end
  endtask

  // 读延迟等待：MX_SW（Sw）与 MX_WR（权重/scale/ACT 地址）各需 RD_LATENCY 拍
  assign stall_mem = ((state == MX_SW) && (int'(rwait) < RD_LATENCY)) ||
                     ((state == MX_GSW) && (int'(rwait) < RD_LATENCY)) ||
                     ((state == MX_WR) && (int'(rwait) + 1 < RD_LATENCY));

  // ---------------------------------------------------------------- epilogue 进程
  // 发射：从 epi_bank 顺序读 8 个元素，每拍 1 个填入 p1。
  // 流水：p1(操作数) -> p2(x Sw) -> p3(x scale) -> p4(relu + 寄存 C_old) -> 写回。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      bank_has_data[0] <= 1'b0;
      bank_has_data[1] <= 1'b0;
      epi_bank <= 1'b0;
      epi_cnt  <= 3'd0;
      p1_vld   <= 1'b0;
      p2_vld   <= 1'b0;
      p3_vld   <= 1'b0;
      p4_vld   <= 1'b0;
      p4_dw    <= 1'b0;
      p4_addr  <= 14'd0;
      p4_v     <= 32'h0;
      p4_cold  <= 32'h0;
    end else begin
      // ---- 发射级
      if (iss_en) begin
        p1_v    <= ln_v;
        p1_sc   <= ln_sc;
        p1_sw   <= ln_sw;
        p1_grp  <= ln_grp;
        p1_dw   <= ln_dw;
        p1_addr <= ln_addr;
        p1_vld  <= 1'b1;
        if (epi_cnt == 3'd7) begin
          epi_cnt  <= 3'd0;
          epi_bank <= ~epi_bank;
        end else begin
          epi_cnt <= epi_cnt + 3'd1;
        end
      end else begin
        p1_vld <= 1'b0;
      end

      // ---- 流水级
      p2_v    <= p1_grp ? p1_v : f_mul(p1_v, p1_sw);
      p2_sc   <= p1_sc;
      p2_grp  <= p1_grp;
      p2_addr <= p1_addr;
      p2_dw   <= p1_dw;
      p2_vld  <= p1_vld;

      p3_v    <= p2_grp ? p2_v : f_mul(p2_v, p2_sc);
      p3_addr <= p2_addr;
      p3_dw   <= p2_dw;
      p3_vld  <= p2_vld;

      p4_v    <= (cfg_flags[F_RELU] && p3_v[31] && (p3_v[30:0] != 31'd0))
                 ? 32'h0 : p3_v;
      p4_cold <= tm_rdata0;
      p4_addr <= p3_addr;
      p4_dw   <= p3_dw;
      p4_vld  <= p3_vld;

      // ---- bank 占用/释放（同拍推入同一 bank 时以推入为准）
      if (iss_en && (epi_cnt == 3'd7))
        bank_has_data[epi_bank] <= 1'b0;
      if (push_pulse)
        bank_has_data[push_bank] <= 1'b1;
    end
  end

  // ---------------------------------------------------------------- 主状态机
  /* verilator lint_off BLKSEQ */
  always_ff @(posedge clk or negedge rst_n) begin
    logic signed [63:0] sum_tmp [MCOLS];
    logic signed [63:0] term;
    logic signed [35:0] mg_prod;      // mul_g(<=32) * gs(24b) 的精确积
    logic signed [23:0] gs;
    logic [5:0]         mul_g;
    int                 sh_g;
    logic [31:0]        sc_word;
    logic [7:0]         dw_g;
    logic [31:0]        fs;
    logic [31:0]        fs_arr [MCOLS];
    logic               last_pair;
    logic [31:0]        sg_word;
    logic [511:0]       wb_eff;
    logic               last_sub;
    if (!rst_n) begin
      state     <= MX_IDLE;
      done      <= 1'b0;
      err_ovf   <= 1'b0;
      mac_count <= 64'd0;
      col       <= 16'd0;
      jg        <= 3'd0;
      kb_i      <= 6'd0;
      rwait     <= 3'd0;
      sw_reg    <= 32'h0;
      push_pulse<= 1'b0;
      cfg_group <= 2'd0;
      cfg_fmt   <= 2'd0;
      cfg_sparse<= 1'b0;
      cfg_m     <= 7'd0;
      cfg_n     <= 16'd0;
      cfg_k     <= 16'd0;
      cfg_kb    <= 16'd0;
      cfg_prec  <= 2'd0;
      cfg_flags <= 8'd0;
      cfg_a     <= 32'd0;
      cfg_sc    <= 32'd0;
      cfg_srs   <= 16'd0;
      cfg_k0    <= 16'd0;
      cfg_lda   <= 32'd0;
      cfg_ldc   <= 32'd0;
      cfg_c     <= 32'd0;
      cfg_b     <= 32'd0;
      cfg_ngrp  <= 7'd0;
      cfg_nsub  <= 4'd0;
      gsub_n    <= 4'd0;
      sub_i     <= 2'd0;
      g_gi      <= 7'd0;
      wr_bank   <= 1'b0;
      push_bank <= 1'b0;
      for (int b = 0; b < 2; b++) begin
        epi_sw[b]   <= 32'h0;
        epi_prec[b] <= 2'd0;
        epi_grp[b]  <= 1'b0;
        epi_col[b]  <= 16'd0;
        epi_jg[b]   <= 3'd0;
      end
      for (int c = 0; c < MCOLS; c++) begin
        acc[c]     <= 64'sd0;
        acc_f32[c] <= 32'h0;
        sa_reg[c]  <= 32'h0;
        gsub[c]    <= 32'sd0;
        g_acc[c]   <= 32'h0;
        epi_acc[0][c]  <= 64'sd0;
        epi_acc[1][c]  <= 64'sd0;
        epi_accf[0][c] <= 32'h0;
        epi_accf[1][c] <= 32'h0;
        epi_gacc[0][c] <= 32'h0;
        epi_gacc[1][c] <= 32'h0;
        epi_sa[0][c]   <= 32'h0;
        epi_sa[1][c]   <= 32'h0;
        for (int t = 0; t < 4; t++) sbuf[c][t] <= 24'sd0;
      end
    end else begin
      done       <= 1'b0;
      push_pulse <= 1'b0;

      case (state)
        // ---------------------------------------------------------- 启动
        MX_IDLE: begin
          if (start) begin
            cfg_m     <= d_m;
            cfg_n     <= d_n;
            cfg_k     <= d_k;
            // bf16（prec=3,fmt=2）每块 32 元素；其余每块 64 元素
            cfg_kb    <= ((d_prec == 2'd3) && (d_fmt == 2'd2))
                         ? ((d_k + 16'd31) >> 5) : ((d_k + 16'd63) >> 6);
            cfg_prec  <= d_prec;
            cfg_fmt   <= d_fmt;
            cfg_sparse<= d_sparse;
            cfg_flags <= d_flags;
            cfg_a     <= d_a_addr;
            cfg_sc    <= d_scale_addr;
            cfg_srs   <= d_srs;
            cfg_k0    <= d_k0;
            cfg_lda   <= d_lda;
            cfg_ldc   <= d_ldc;
            cfg_c     <= d_c_addr;
            cfg_b     <= d_b_addr;
            cfg_group <= d_group;
            if (d_group == 2'd1) begin            // G = 32
              cfg_ngrp <= 7'((d_k + 16'd31) >> 5);
              cfg_nsub <= 4'd2;
            end else if (d_group == 2'd2) begin   // G = 64
              cfg_ngrp <= 7'((d_k + 16'd63) >> 6);
              cfg_nsub <= 4'd4;
            end else begin                        // G = 128（或 off，不用）
              cfg_ngrp <= 7'((d_k + 16'd127) >> 7);
              cfg_nsub <= 4'd8;
            end
            col       <= 16'd0;
            jg        <= 3'd0;
            kb_i      <= 6'd0;
            rwait     <= 3'd0;
            gsub_n    <= 4'd0;
            sub_i     <= 2'd0;
            g_gi      <= 7'd0;
            err_ovf   <= 1'b0;
            for (int c = 0; c < MCOLS; c++) begin
              acc[c]     <= 64'sd0;
              acc_f32[c] <= 32'h0;
              gsub[c]    <= 32'sd0;
              g_acc[c]   <= 32'h0;
            end
            state     <= (d_group != 2'd0) ? MX_WR : MX_SW;
          end
        end
        // ---------------------------------------------------------- 读 Sw
        MX_SW: begin
          if (int'(rwait) >= RD_LATENCY) begin
            sw_reg <= s_rdata[31:0];
            rwait  <= 3'd0;
            state  <= job_entry_state();
          end else begin
            rwait <= rwait + 3'd1;
          end
        end
        // ---------------------------------------------------------- 发块地址
        MX_WR: begin
          if (int'(rwait) + 1 >= RD_LATENCY) begin
            rwait <= 3'd0;
            state <= MX_CALC;
          end else begin
            rwait <= rwait + 3'd1;
          end
        end
        // ---------------------------------------------------------- 精确累加
        MX_CALC: begin
          if (cfg_group != 2'd0) begin
            // 组模式：先算本 block 的 4 个 16 元子块精确和
            for (int c = 0; c < MCOLS; c++)
              for (int g = 0; g < 4; g++)
                sbuf[c][g] <= grp_sum(act_dat[c], w_rdata, cfg_prec, g,
                                      int'(blk_cnt));
            state  <= MX_GFEED;
          end else if (wpb2_run) begin
            // WPB=2：同拍处理相邻两个权重块（1024 MAC/cycle）
            last_pair = ((16'(kb_i) + 16'd2) >= cfg_kb);
            for (int c = 0; c < MCOLS; c++) begin
              fs_arr[c] = 32'h0;
              if (32'(jg * MCOLS + c) < 32'(cfg_m)) begin
                // 用阻塞赋值，使同一拍收尾时 push_job 能看到本拍结果
                if (kb_i == 6'd0) sa_reg[c] = act_scl[c][31:0];
                if (cfg_prec == 2'd3) begin
                  if (cfg_fmt == 2'd2) begin
                    fs = bf16_dot((kb_i == 6'd0) ? 32'h0 : acc_f32[c],
                                  act_dat[c], w_rdata, int'(cnt_a));
                    if (cnt_b != 7'd0)
                      fs = bf16_dot(fs, act_dat1[c], w_rdata1, int'(cnt_b));
                  end else begin
                    fs = fp8_dot((kb_i == 6'd0) ? 32'h0 : acc_f32[c],
                                 act_dat[c], w_rdata, (cfg_fmt == 2'd1),
                                 int'(cnt_a));
                    if (cnt_b != 7'd0)
                      fs = fp8_dot(fs, act_dat1[c], w_rdata1, (cfg_fmt == 2'd1),
                                   int'(cnt_b));
                  end
                  fs_arr[c] = fs;
                end else begin
                  sum_tmp[c] = (kb_i == 6'd0) ? 64'sd0 : acc[c];
                  sum_tmp[c] = sum_tmp[c] +
                               i8_block(act_dat[c], w_rdata, act_scl[c],
                                        s_rdata[7:0], int'(cnt_a));
                  if (cnt_b != 7'd0)
                    sum_tmp[c] = sum_tmp[c] +
                                 i8_block(act_dat1[c], w_rdata1, act_scl1[c],
                                          s_rdata[15:8], int'(cnt_b));
                  if (sum_tmp[c] >= 64'sd140737488355328 ||
                      sum_tmp[c] < -64'sd140737488355328)
                    err_ovf <= 1'b1;
                end
              end
            end
            if (last_pair) begin
              // 收尾：把本拍结果落到 acc/acc_f32，再快照给 epilogue。
              // 目标 bank 仍被 epilogue 占用时多等一拍（K 较大时不会发生）。
              for (int c = 0; c < MCOLS; c++) begin
                if (cfg_prec == 2'd3) acc_f32[c] = fs_arr[c];
                else                  acc[c]     = sum_tmp[c];
              end
              if (bank_free) begin
                push_job();
              end else begin
                rwait <= 3'd0;
                state <= MX_JEND;
              end
            end else begin
              for (int c = 0; c < MCOLS; c++) begin
                if (cfg_prec == 2'd3) acc_f32[c] <= fs_arr[c];
                else                  acc[c]     <= sum_tmp[c];
              end
              kb_i  <= kb_i + 6'd2;
              state <= (RD_LATENCY == 0) ? MX_CALC : MX_WR;
            end
          end else begin
            // 单块路径：int4/tern、2:4 稀疏
            sc_word = s_rdata[31:0];
            dw_g    = (cfg_prec == 2'd0) ? s_rdata[7:0] : sc_word[7:0];
            wb_eff  = cfg_sparse ? sparse_expand(w_rdata) : w_rdata;
            for (int c = 0; c < MCOLS; c++) begin
              if (32'(jg * MCOLS + c) < 32'(cfg_m)) begin
                if (kb_i == 6'd0) sa_reg[c] <= act_scl[c][31:0];
                // 每个 (col, jg) 的累加器从 0 开始（kb_i==0 即新一列的起点）
                sum_tmp[c] = (kb_i == 6'd0) ? 64'sd0 : acc[c];
                for (int g = 0; g < NGROUP; g++) begin
                  sh_g  = w_shift(cfg_prec) - int'(dw_g) - int'(act_scl[c][(4+g)*8 +: 8]);
                  mul_g = (cfg_prec == 2'd0) ? 6'd1 : 6'(sc_word[8 + 6*g +: 6]);
                  if (sh_g >= 0) begin
                    gs   = grp_sum(act_dat[c], wb_eff, cfg_prec, g, int'(blk_cnt));
                    // 先做 30x8 的小乘法再移位，避免综合出 64x64 乘法器
                    mg_prod = $signed({{6{gs[23]}}, gs}) * $signed({2'b00, mul_g});
                    term = {{28{mg_prod[35]}}, mg_prod} <<< sh_g;
                    sum_tmp[c] = sum_tmp[c] + term;
                  end
                end
                acc[c] <= sum_tmp[c];
                if (sum_tmp[c] >= 64'sd140737488355328 ||
                    sum_tmp[c] < -64'sd140737488355328)
                  err_ovf <= 1'b1;
              end
            end
            if (kb_i == 6'(cfg_kb - 16'd1)) begin
              kb_i  <= 6'd0;
              rwait <= 3'd0;
              state <= MX_JEND;
            end else begin
              kb_i  <= kb_i + 6'd1;
              state <= MX_WR;
            end
          end
        end
        // ---------------------------------------------------------- 组喂入
        // 每个子块把当前 block 的一个 16 元子块和并入未关闭组；组满或到末尾
        // 则进入 MX_GSW 读该组尺度并做一次 fp32 累加。
        MX_GFEED: begin
          for (int c = 0; c < MCOLS; c++)
            gsub[c] <= gsub[c] + {{8{sbuf[c][sub_i][23]}}, sbuf[c][sub_i]};
          last_sub = (kb_i == 6'(cfg_kb - 16'd1)) && (sub_i == 2'd3);
          if (((gsub_n + 4'd1) == cfg_nsub) || last_sub) begin
            gsub_n <= 4'd0;
            if (g_gi < cfg_ngrp)
              state <= MX_GSW;                       // 读尺度并累加
            else begin
              g_gi <= g_gi + 7'd1;
              if (last_sub) begin
                rwait <= 3'd0;
                state <= MX_JEND;
              end else begin
                sub_i <= (sub_i == 2'd3) ? 2'd0 : sub_i + 2'd1;
                if (sub_i == 2'd3) begin
                  kb_i  <= kb_i + 6'd1;
                  state <= MX_WR;
                end else
                  state <= MX_GFEED;
              end
            end
          end else begin
            gsub_n <= gsub_n + 4'd1;
            if (sub_i == 2'd3) begin
              kb_i  <= kb_i + 6'd1;
              sub_i <= 2'd0;
              state <= MX_WR;                        // 取下一 block
            end else begin
              sub_i <= sub_i + 2'd1;
              state <= MX_GFEED;
            end
          end
        end
        // ---------------------------------------------------------- 组尺度
        MX_GSW: begin
          if (int'(rwait) >= RD_LATENCY) begin
            sg_word = s_rdata[31:0];
            for (int c = 0; c < MCOLS; c++) begin
              if (32'(jg * MCOLS + c) < 32'(cfg_m))
                g_acc[c] <= f_add(g_acc[c],
                                  f_mul(f_i2f48(48'(gsub[c])), sg_word));
            end
            rwait <= 3'd0;
            for (int c = 0; c < MCOLS; c++) gsub[c] <= 32'sd0;
            g_gi  <= g_gi + 7'd1;
            last_sub = (kb_i == 6'(cfg_kb - 16'd1)) && (sub_i == 2'd3);
            if (last_sub) begin
              state <= MX_JEND;
            end else if (sub_i == 2'd3) begin
              kb_i  <= kb_i + 6'd1;
              sub_i <= 2'd0;
              state <= MX_WR;
            end else begin
              sub_i <= sub_i + 2'd1;
              state <= MX_GFEED;
            end
          end else begin
            rwait <= rwait + 3'd1;
          end
        end
        // ---------------------------------------------------------- 作业结束
        // 把累加器快照进空闲 bank（双 bank 轮流），随后立即开始下一个
        // (col,jg) 的 MAC，实现写回与计算重叠。
        MX_JEND: begin
          if (bank_free) push_job();
        end
        // ---------------------------------------------------------- 等待排空
        // 等 epilogue 把两个 bank 和 p1..p4 流水全部排空。
        MX_FIN: begin
          if (!bank_has_data[0] && !bank_has_data[1] &&
              !p1_vld && !p2_vld && !p3_vld && !p4_vld && !push_pulse)
            state <= MX_DONE;
        end
        // ---------------------------------------------------------- 收尾
        MX_DONE: begin
          if ((cfg_prec == 2'd3) && (cfg_fmt == 2'd2))
            mac_count <= 64'(cfg_m) * 64'(cfg_n) * 64'(cfg_kb) * 64'(D/2);
          else
            mac_count <= 64'(cfg_m) * 64'(cfg_n) * 64'(cfg_kb) * 64'(D);
          done      <= 1'b1;
          state     <= MX_IDLE;
        end
        default: state <= MX_IDLE;
      endcase
    end
  end
  /* verilator lint_on BLKSEQ */

endmodule
