//=============================================================================
// tpu_v2_noc.sv -- V2 简化 NoC（节点寻址 + 虚通道缓冲 + 轮转仲裁）
//
// 拓扑：星型共享介质的一维化简（与 ar/08 §5 的 2D mesh 同构于"维序"语义）：
//   * 节点 0..TILE_NUM-1 为各 tile 的私有 L2，节点 TILE_NUM 为共享 L2；
//   * 每个节点含一个 64 B 行读口（组合）与一个 64 B 行写口（同步）；
//   * 每个命令槽位 = 一条虚通道，含 1 条 64 B flit 缓冲，互不头阻塞。
//
// 仲裁：读（每拍最多 1 个 flit）按轮转（round-robin）在有待读槽位间选择，
// 保证无饥饿；写排空每拍最多 1 个槽位（先读后写的两级节拍，每 flit 2 拍）。
// 目的节点写与另一槽位的源节点读可在同一拍并行（不同访问口）。
//
// 命令语义：槽位 i 在 cmd_valid[i] 单拍有效时锁存 src/dst 节点与行号、len，
// 之后按 flit 递减；搬完置 slot_done[i]。参数非法（节点越界、行越界、
// 对齐错误、len=0、槽位忙时重复启动）置 slot_err[i] 且不搬数据。
//
// 顺序性：仅保证同一槽位内 flit 顺序；不同槽位之间不保证全局顺序，跨槽位
// 存在同址读写时应由上层调度器用事件/barrier 串行化（WP5.3/WP5.4）。
//=============================================================================
module tpu_v2_noc
  import tpu_v2_pkg::*;
#(
  parameter int NODES = TPU_V2_TILE_NUM + 1,
  parameter int SLOTS = TPU_V2_NOC_SLOTS,
  parameter int LINES = TPU_V2_SHARED_LINES
)(
  input  logic         clk,
  input  logic         rst_n,
  // ---------------------------------------------------------- 命令（CSR 侧）
  input  logic [SLOTS-1:0]     cmd_valid,      // 单拍启动脉冲
  input  logic [SLOTS-1:0]     cmd_bad,        // 高层已判定的对齐/越界错误
  input  logic [SLOTS*4-1:0]   cmd_src_node,
  input  logic [SLOTS*4-1:0]   cmd_dst_node,
  input  logic [SLOTS*32-1:0]  cmd_src_line,
  input  logic [SLOTS*32-1:0]  cmd_dst_line,
  input  logic [SLOTS*16-1:0]  cmd_len,
  output logic [SLOTS-1:0]     slot_done,
  output logic [SLOTS-1:0]     slot_err,
  output logic [SLOTS-1:0]     slot_active,
  // ---------------------------------------------------------- 节点存储端口
  output logic [NODES-1:0]     node_rd_en,
  output logic [NODES*32-1:0]  node_rd_line,
  input  logic [NODES*512-1:0] node_rd_data,
  output logic [NODES-1:0]     node_wr_en,
  output logic [NODES*32-1:0]  node_wr_line,
  output logic [NODES*512-1:0] node_wr_data
);

  localparam int SW = $clog2(SLOTS);
  localparam int NW = $clog2(NODES);
  localparam int LW = $clog2(LINES);

  typedef enum logic [1:0] {
    N_IDLE, N_PEND, N_WRT
  } n_state_t;

  // ---------------------------------------------------------------- 槽位状态
  n_state_t        st     [SLOTS];
  logic [NW-1:0]   s_src_n[SLOTS];
  logic [NW-1:0]   s_dst_n[SLOTS];
  logic [LW-1:0]   s_src_l[SLOTS];
  logic [LW-1:0]   s_dst_l[SLOTS];
  logic [15:0]     s_rem  [SLOTS];
  logic [511:0]    s_buf  [SLOTS];
  logic [SLOTS-1:0] done_r, err_r;

  assign slot_done = done_r;
  assign slot_err  = err_r;

  always_comb begin
    slot_active = '0;
    for (int i = 0; i < SLOTS; i++)
      slot_active[i] = (st[i] != N_IDLE);
  end

  // ---------------------------------------------------------------- 参数检查
  logic [SLOTS-1:0] chk_ok;
  always_comb begin
    for (int i = 0; i < SLOTS; i++) begin
      chk_ok[i] =
          (int'(cmd_src_node[i*4 +: 4]) < NODES) &&
          (int'(cmd_dst_node[i*4 +: 4]) < NODES) &&
          (cmd_len[i*16 +: 16] != 16'd0) &&
          ({16'd0, cmd_len[i*16 +: 16]} <= 32'(LINES)) &&
          (cmd_src_line[i*32 +: 32] < 32'(LINES)) &&
          (cmd_dst_line[i*32 +: 32] < 32'(LINES)) &&
          ((cmd_src_line[i*32 +: 32] + {16'd0, cmd_len[i*16 +: 16]}) <= 32'(LINES)) &&
          ((cmd_dst_line[i*32 +: 32] + {16'd0, cmd_len[i*16 +: 16]}) <= 32'(LINES)) &&
          !cmd_bad[i];
    end
  end

  // ---------------------------------------------------------------- 读仲裁（轮转）
  logic [SLOTS-1:0] want_rd;
  logic [SW-1:0]    rr;
  logic             rd_grant;
  logic [SW-1:0]    rd_sel;

  always_comb begin
    for (int i = 0; i < SLOTS; i++)
      want_rd[i] = (st[i] == N_PEND);
  end

  always_comb begin
    int sel;
    rd_grant = 1'b0;
    rd_sel   = '0;
    for (int k = 0; k < SLOTS; k++) begin
      sel = int'(rr) + k;
      if (sel >= SLOTS) sel = sel - SLOTS;
      if (!rd_grant && want_rd[sel]) begin
        rd_grant = 1'b1;
        rd_sel   = SW'(sel);
      end
    end
  end

  // ---------------------------------------------------------------- 节点端口驱动
  always_comb begin
    node_rd_en   = '0;
    node_rd_line = '0;
    node_wr_en   = '0;
    node_wr_line = '0;
    node_wr_data = '0;
    if (rd_grant) begin
      node_rd_en[s_src_n[rd_sel]] = 1'b1;
      node_rd_line[s_src_n[rd_sel]*32 +: 32] = 32'(s_src_l[rd_sel]);
    end
    // 任一拍至多一个槽位处于 N_WRT（读授权每拍最多一个），故不会写冲突
    for (int i = 0; i < SLOTS; i++) begin
      if (st[i] == N_WRT) begin
        node_wr_en[s_dst_n[i]] = 1'b1;
        node_wr_line[s_dst_n[i]*32 +: 32] = 32'(s_dst_l[i]);
        node_wr_data[s_dst_n[i]*512 +: 512] = s_buf[i];
      end
    end
  end

  // ---------------------------------------------------------------- 主状态机
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rr <= '0;
      for (int i = 0; i < SLOTS; i++) begin
        st[i]      <= N_IDLE;
        s_src_n[i] <= '0;
        s_dst_n[i] <= '0;
        s_src_l[i] <= '0;
        s_dst_l[i] <= '0;
        s_rem[i]   <= 16'd0;
        s_buf[i]   <= 512'd0;
        done_r[i]  <= 1'b0;
        err_r[i]   <= 1'b0;
      end
    end else begin
      // ---------------- 启动/校验
      for (int i = 0; i < SLOTS; i++) begin
        if (cmd_valid[i]) begin
          done_r[i] <= 1'b0;
          if (st[i] == N_IDLE) begin
            if (!chk_ok[i]) begin
              err_r[i]  <= 1'b1;
              done_r[i] <= 1'b1;
            end else begin
              err_r[i]   <= 1'b0;
              s_src_n[i] <= NW'(cmd_src_node[i*4 +: 4]);
              s_dst_n[i] <= NW'(cmd_dst_node[i*4 +: 4]);
              s_src_l[i] <= LW'(cmd_src_line[i*32 +: 32]);
              s_dst_l[i] <= LW'(cmd_dst_line[i*32 +: 32]);
              s_rem[i]   <= cmd_len[i*16 +: 16];
              st[i]      <= N_PEND;
            end
          end else begin
            err_r[i] <= 1'b1;      // 槽位忙时重复启动
          end
        end
      end

      // ---------------- 读：锁存 flit 并推进源行号
      if (rd_grant) begin
        s_buf[rd_sel]   <= node_rd_data[s_src_n[rd_sel]*512 +: 512];
        s_src_l[rd_sel] <= s_src_l[rd_sel] + 1'b1;
        st[rd_sel]      <= N_WRT;
        rr              <= (rd_sel == SW'(SLOTS - 1)) ? '0 : rd_sel + 1'b1;
      end

      // ---------------- 写：排空 flit 并推进目的行号
      for (int i = 0; i < SLOTS; i++) begin
        if (st[i] == N_WRT) begin
          s_dst_l[i] <= s_dst_l[i] + 1'b1;
          if (s_rem[i] == 16'd1) begin
            st[i]     <= N_IDLE;
            s_rem[i]  <= 16'd0;
            done_r[i] <= 1'b1;
          end else begin
            s_rem[i] <= s_rem[i] - 16'd1;
            st[i]    <= N_PEND;
          end
        end
      end
    end
  end

endmodule
