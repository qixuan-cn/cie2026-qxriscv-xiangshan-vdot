//=============================================================================
// tpu_l2_cache.sv -- L2 缓存层简化实现（分区 / 预取 / 写回）
//
// 对应 ar/08 §6.1：在 L2 存储（tpu_l2_smem，按行 ECC）之上加一层缓存语义，
// 提供"分区 + 预取 + 写回"三件事的**可验证最小实现**（不是 16 slice 8-way
// 完整设计，而是 4 分区直接映射）：
//   * 地址划分：off=addr[5:0]，part=addr[7:6]（PART=4），set=addr[13:8]
//     （SETS=64），tag=addr[31:14]；缓存容量 4×64×64 B = 16 KiB。
//   * 写回：命中写只改数据并置 dirty；淘汰 dirty 行时写回后备存储；
//     flush 遍历全表写回并失效。
//   * 预取：pf_mode=0 关；1=顺序（+64 B/行）；2=步长（+pf_stride/行），
//     深度 pf_depth（1..4），只填入空闲行（不淘汰，保证可预测）。
//   * 统计：hit/miss/wb/pf 计数与每分区访问数，供自检脚本校核。
//
// 简化点：直接映射；行 64 B（设计目标 128 B/8-way 由后续 slice 化替换）；
// 预取不淘汰、不合并请求；无多核一致性（设备侧无 coherence，主机 cbo 维护）。
//=============================================================================
module tpu_l2_cache (
  input  logic          clk,
  input  logic          rst_n,

  // ---------------------------------------------------------- 行访问口（64 B）
  input  logic          req_valid,
  output logic          req_ready,
  input  logic          req_write,
  input  logic [31:0]   req_addr,
  input  logic [511:0]  req_wdata,

  // ---------------------------------------------------------- 读返回
  output logic [511:0]  rd_data,
  output logic          rd_valid,

  // ---------------------------------------------------------- 控制
  input  logic [1:0]    pf_mode,     // 0=关 1=顺序 2=步长
  input  logic [2:0]    pf_depth,    // 0..4 行
  input  logic [31:0]   pf_stride,   // 步长预取的字节步长
  input  logic          flush,       // 写回全部 dirty 并失效

  // ---------------------------------------------------------- 统计
  output logic [31:0]   hit_cnt,
  output logic [31:0]   miss_cnt,
  output logic [31:0]   wb_cnt,
  output logic [31:0]   pf_cnt,
  output logic [63:0]   part_acc,    // 每分区 16 bit

  // ---------------------------------------------------------- 后备存储后门
  input  logic          bb_we,
  input  logic [9:0]    bb_line,
  input  logic [511:0]  bb_wdata,
  output logic [511:0]  bb_rdata
);

  localparam int PART   = 4;
  localparam int SETS   = 64;
  localparam int BLINES = 1024;
  localparam int PW     = 2;    // log2(PART)
  localparam int SW     = 6;    // log2(SETS)
  localparam int BW     = 10;   // log2(BLINES)
  localparam int TW     = 18;   // 32-6-SW-PW

  // ---------------------------------------------------------------- 缓存阵列
  logic [511:0] data_arr  [PART][SETS];
  logic [TW-1:0] tag_arr  [PART][SETS];
  logic         valid_arr [PART][SETS];
  logic         dirty_arr [PART][SETS];

  // 后备存储（行为模型）
  logic [511:0] bdata [BLINES];
  assign bb_rdata = bdata[bb_line];

  // ---------------------------------------------------------------- 状态
  typedef enum logic [2:0] {
    S_IDLE, S_WB, S_FILL, S_SERVE, S_PF, S_FLUSH
  } st_t;

  st_t          state;
  logic         cur_write;
  logic [31:0]  cur_addr;
  logic [511:0] cur_wdata;
  logic [2:0]   pf_i;
  logic [7:0]   fl_idx;

  // ---------------------------------------------------------------- 地址译码
  // 入站地址（接收请求当拍使用）——必须独立于 cur_addr，否则在 S_IDLE 接收时
  // 会用到上一笔地址的译码结果。
  logic [PW-1:0] a_part;
  logic [SW-1:0] a_set;
  logic [TW-1:0] a_tag;

  // 当前请求地址（cur_addr，供 S_WB/S_FILL/S_SERVE/S_PF 使用）
  logic [PW-1:0] c_part;
  logic [SW-1:0] c_set;
  logic [TW-1:0] c_tag;
  logic [BW-1:0] c_bl;

  always_comb begin
    a_part = PW'(req_addr[7:6]);
    a_set  = SW'(req_addr[13:8]);
    a_tag  = TW'(req_addr[31:14]);
  end

  always_comb begin
    c_part = PW'(cur_addr[7:6]);
    c_set  = SW'(cur_addr[13:8]);
    c_tag  = TW'(cur_addr[31:14]);
    c_bl   = BW'(cur_addr >> 6);
  end

  // 入站命中的判定（接收请求当拍使用）
  logic hit;
  assign hit = valid_arr[a_part][a_set] && (tag_arr[a_part][a_set] == a_tag);

  assign req_ready = (state == S_IDLE) && !flush;

  // 被淘汰行写回的后备行号 = {旧 tag[1:0], set, part}
  logic [BW-1:0] old_bl;
  assign old_bl = {tag_arr[c_part][c_set][1:0], c_set, c_part};

  // ---------------------------------------------------------------- 时序
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state     <= S_IDLE;
      cur_write <= 1'b0;
      cur_addr  <= 32'd0;
      cur_wdata <= '0;
      pf_i      <= 3'd0;
      fl_idx    <= 8'd0;
      rd_data   <= '0;
      rd_valid  <= 1'b0;
      hit_cnt   <= 32'd0;
      miss_cnt  <= 32'd0;
      wb_cnt    <= 32'd0;
      pf_cnt    <= 32'd0;
      part_acc  <= 64'd0;
      for (int p = 0; p < PART; p++) begin
        for (int s = 0; s < SETS; s++) begin
          valid_arr[p][s] <= 1'b0;
          dirty_arr[p][s] <= 1'b0;
          tag_arr[p][s]   <= '0;
        end
      end
    end else begin
      rd_valid <= 1'b0;

      // 后备存储后门写
      if (bb_we)
        bdata[bb_line] <= bb_wdata;

      case (state)
        // -------------------------------------------------- 访存入口
        S_IDLE: begin
          pf_i <= 3'd0;
          if (flush) begin
            fl_idx <= 8'd0;
            state  <= S_FLUSH;
          end else if (req_valid && req_ready) begin
            cur_write <= req_write;
            cur_addr  <= req_addr;
            cur_wdata <= req_wdata;
            part_acc[a_part*16 +: 16] <= part_acc[a_part*16 +: 16] + 16'd1;
            if (hit) begin
              hit_cnt <= hit_cnt + 32'd1;
              if (req_write) begin
                data_arr[a_part][a_set]  <= req_wdata;
                dirty_arr[a_part][a_set] <= 1'b1;
                state <= S_IDLE;
              end else begin
                rd_data  <= data_arr[a_part][a_set];
                rd_valid <= 1'b1;
                state    <= S_PF;
              end
            end else begin
              miss_cnt <= miss_cnt + 32'd1;
              if (valid_arr[a_part][a_set] && dirty_arr[a_part][a_set])
                state <= S_WB;
              else
                state <= S_FILL;
            end
          end
        end

        // -------------------------------------------------- 淘汰写回
        S_WB: begin
          bdata[old_bl]            <= data_arr[c_part][c_set];
          dirty_arr[c_part][c_set] <= 1'b0;
          wb_cnt                   <= wb_cnt + 32'd1;
          state                    <= S_FILL;
        end

        // -------------------------------------------------- 填充
        S_FILL: begin
          data_arr[c_part][c_set]  <= bdata[c_bl];
          tag_arr[c_part][c_set]   <= c_tag;
          valid_arr[c_part][c_set] <= 1'b1;
          dirty_arr[c_part][c_set] <= 1'b0;
          state                    <= S_SERVE;
        end

        // -------------------------------------------------- 服务请求
        S_SERVE: begin
          if (cur_write) begin
            data_arr[c_part][c_set]  <= cur_wdata;
            dirty_arr[c_part][c_set] <= 1'b1;
            state                    <= S_IDLE;
          end else begin
            rd_data  <= data_arr[c_part][c_set];
            rd_valid <= 1'b1;
            state    <= S_PF;
          end
        end

        // -------------------------------------------------- 预取（只填空闲行）
        S_PF: begin
          if ((pf_mode != 2'd0) && (pf_i < pf_depth)) begin
            logic [31:0] pfa;
            logic [PW-1:0] pp;
            logic [SW-1:0] ps;
            logic [TW-1:0] pt;
            logic [BW-1:0] pb;
            pfa = cur_addr + ((pf_mode == 2'd1) ? 32'd64 : pf_stride) *
                             (32'(pf_i) + 32'd1);
            pp = PW'(pfa[7:6]);
            ps = SW'(pfa[13:8]);
            pt = TW'(pfa[31:14]);
            pb = BW'(pfa >> 6);
            if (!valid_arr[pp][ps]) begin
              data_arr[pp][ps]  <= bdata[pb];
              tag_arr[pp][ps]   <= pt;
              valid_arr[pp][ps] <= 1'b1;
              dirty_arr[pp][ps] <= 1'b0;
              pf_cnt            <= pf_cnt + 32'd1;
            end
            pf_i <= pf_i + 3'd1;
            if ((pf_i + 3'd1) >= pf_depth)
              state <= S_IDLE;
          end else begin
            state <= S_IDLE;
          end
        end

        // -------------------------------------------------- Flush：写回+失效
        S_FLUSH: begin
          logic [PW-1:0] fp;
          logic [SW-1:0] fs;
          fp = PW'(fl_idx[1:0]);
          fs = SW'(fl_idx[7:2]);
          if (valid_arr[fp][fs] && dirty_arr[fp][fs]) begin
            bdata[{tag_arr[fp][fs][1:0], fs, fp}] <= data_arr[fp][fs];
            wb_cnt <= wb_cnt + 32'd1;
          end
          valid_arr[fp][fs] <= 1'b0;
          dirty_arr[fp][fs] <= 1'b0;
          fl_idx <= fl_idx + 8'd1;
          if (fl_idx == 8'(PART*SETS - 1))
            state <= S_IDLE;
        end

        default: state <= S_IDLE;
      endcase
    end
  end

endmodule
