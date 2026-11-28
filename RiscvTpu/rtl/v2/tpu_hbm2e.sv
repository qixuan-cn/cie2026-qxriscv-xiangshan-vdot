//=============================================================================
// tpu_hbm2e.sv -- HBM2e 简化接口（4 通道 / 64 B flit / 读优先 / 带宽计数）
//
// 对应 ar/08 §6.2：L2 侧发出 64 B flit 级读写请求，本模块把地址按
//   line = addr[19:10], chan = addr[9:8], offset = addr[7:0]（须 0）
// 交织到 4 个通道；每通道独立读写队列（深度 QD），读优先调度；读返回与
// 写数据两条外部端口在 4 个通道间做轮转仲裁。
//
// 这不是 HBM PHY，而是"控制器数字接口 + 行为模型"：每通道内置 1024 条
// 64 B 行的存储，读有固定 LAT 延迟后逐拍流出 len 个 flit，写逐拍接收并按
// wr_strb 落盘；统计 rd_bytes/wr_bytes 与每通道已接收请求数，供自检脚本
// 校核交织与带宽口径（每 flit = 64 B）。
//
// 简化点：地址交织粒度为 256 B（addr[9:8]），无 refresh/时序参数、无 ECC、
// 无跨通道重排；这些在真实 HBM 控制器 IP 内实现，本模块只固定接口契约。
//=============================================================================
module tpu_hbm2e #(
  parameter int CH    = 4,      // 通道数
  parameter int LINES = 1024,   // 每通道 64 B 行数（默认 64 KiB/通道）
  parameter int QD    = 4,      // 每通道每方向队列深度
  parameter int LAT   = 6       // 读延迟（拍）
) (
  input  logic          clk,
  input  logic          rst_n,

  // ---------------------------------------------------------- 请求口（64 B flit 级）
  input  logic          req_valid,
  output logic          req_ready,
  input  logic          req_write,     // 0=读，1=写
  input  logic [31:0]   req_addr,      // 64 B 对齐
  input  logic [3:0]    req_len,       // 1..8 个 flit
  input  logic [3:0]    req_tag,       // 读返回时标识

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
  output logic [CH*16-1:0] ch_req
);

  localparam int QIW  = (QD <= 1) ? 1 : $clog2(QD);
  localparam int PW   = QIW + 1;
  localparam int LINW = (LINES <= 2) ? 1 : $clog2(LINES);

  // ---------------------------------------------------------------- 通道内队列
  // d=0 读，d=1 写；每通道独立，队头指针 q_rd，入队指针 q_wr。
  logic [31:0]     q_addr [CH][2][QD];
  logic [3:0]      q_len  [CH][2][QD];
  logic [3:0]      q_tag  [CH][2][QD];
  logic [PW-1:0]   q_rd   [CH][2];
  logic [PW-1:0]   q_wr   [CH][2];

  logic [1:0]      ch_in;
  logic            empty_q [CH][2];
  logic            full_q  [CH][2];

  assign ch_in = req_addr[9:8];

  always_comb begin
    for (int c = 0; c < CH; c++) begin
      for (int d = 0; d < 2; d++) begin
        empty_q[c][d] = (q_rd[c][d] == q_wr[c][d]);
        full_q[c][d]  = ((q_wr[c][d] - q_rd[c][d]) == PW'(QD));
      end
    end
  end

  // 读请求进读队列、写请求进写队列；目标队列满则反压
  assign req_ready = req_valid ? !full_q[ch_in][req_write] : 1'b1;

  // ---------------------------------------------------------------- 通道引擎状态
  typedef enum logic [2:0] {
    C_IDLE, C_RWAIT, C_RDATA, C_WDATA
  } cst_t;

  cst_t            cst   [CH];
  logic [7:0]      lat_cnt [CH];
  logic [3:0]      flit_i  [CH];
  logic [LINW-1:0] cur_line[CH];
  logic [3:0]      cur_len [CH];
  logic [3:0]      cur_tag [CH];

  // 通道内部存储（行为模型）
  logic [511:0]    mem [CH][LINES];

  // ---------------------------------------------------------------- 读写仲裁
  logic [CH-1:0] r_want, r_gnt;
  logic [1:0]    r_gsel, r_ptr;
  logic [CH-1:0] w_want, w_gnt;
  logic [1:0]    w_gsel, w_ptr;

  always_comb begin
    for (int c = 0; c < CH; c++) begin
      r_want[c] = (cst[c] == C_RDATA);
      w_want[c] = (cst[c] == C_WDATA);
    end
  end

  // 轮转授权（每类读/写各一个）
  always_comb begin
    logic [1:0] idx;
    r_gnt  = '0;
    r_gsel = 2'd0;
    for (int k = 0; k < CH; k++) begin
      idx = 2'((int'(r_ptr) + k) % CH);
      if ((r_gnt == '0) && r_want[idx]) begin
        r_gnt[idx]  = 1'b1;
        r_gsel      = 2'(idx);
      end
    end
  end

  always_comb begin
    logic [1:0] idx;
    w_gnt  = '0;
    w_gsel = 2'd0;
    for (int k = 0; k < CH; k++) begin
      idx = 2'((int'(w_ptr) + k) % CH);
      if ((w_gnt == '0) && w_want[idx]) begin
        w_gnt[idx]  = 1'b1;
        w_gsel      = 2'(idx);
      end
    end
  end

  // ---------------------------------------------------------------- 输出
  logic [LINW-1:0] rd_line, wr_line;

  assign rd_line = cur_line[r_gsel] + LINW'(flit_i[r_gsel]);
  assign wr_line = cur_line[w_gsel] + LINW'(flit_i[w_gsel]);

  assign rd_data  = mem[r_gsel][rd_line];
  assign rd_valid = |r_gnt;
  assign rd_last  = (|r_gnt) && (flit_i[r_gsel] == (cur_len[r_gsel] - 4'd1));
  assign rd_tag   = cur_tag[r_gsel];

  assign wr_ready = |w_gnt;

  always_comb begin
    for (int c = 0; c < CH; c++)
      ch_busy[c] = (cst[c] != C_IDLE) || !empty_q[c][0] || !empty_q[c][1];
  end

  logic [15:0] ch_req_cnt [CH];
  always_comb begin
    for (int c = 0; c < CH; c++)
      ch_req[c*16 +: 16] = ch_req_cnt[c];
  end

  // ---------------------------------------------------------------- 时序
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rd_bytes <= 64'd0;
      wr_bytes <= 64'd0;
      wr_done  <= 1'b0;
      wr_resp  <= 2'b00;
      r_ptr    <= 2'd0;
      w_ptr    <= 2'd0;
      for (int c = 0; c < CH; c++) begin
        cst[c]        <= C_IDLE;
        lat_cnt[c]    <= 8'd0;
        flit_i[c]     <= 4'd0;
        cur_line[c]   <= '0;
        cur_len[c]    <= 4'd1;
        cur_tag[c]    <= 4'd0;
        q_rd[c][0]    <= '0;
        q_wr[c][0]    <= '0;
        q_rd[c][1]    <= '0;
        q_wr[c][1]    <= '0;
        ch_req_cnt[c] <= 16'd0;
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

      // ------------------------------------------------ 每通道状态机
      for (int c = 0; c < CH; c++) begin
        case (cst[c])
          C_IDLE: begin
            if (!empty_q[c][0]) begin
              // 读优先
              cur_line[c] <= LINW'(q_addr[c][0][q_rd[c][0][QIW-1:0]] >> 10);
              cur_len[c]  <= q_len[c][0][q_rd[c][0][QIW-1:0]];
              cur_tag[c]  <= q_tag[c][0][q_rd[c][0][QIW-1:0]];
              lat_cnt[c]  <= 8'(LAT);
              cst[c]      <= C_RWAIT;
            end else if (!empty_q[c][1]) begin
              cur_line[c] <= LINW'(q_addr[c][1][q_rd[c][1][QIW-1:0]] >> 10);
              cur_len[c]  <= q_len[c][1][q_rd[c][1][QIW-1:0]];
              cur_tag[c]  <= 4'd0;
              flit_i[c]   <= 4'd0;
              cst[c]      <= C_WDATA;
            end
          end

          C_RWAIT: begin
            if (lat_cnt[c] <= 8'd1) begin
              flit_i[c] <= 4'd0;
              cst[c]    <= C_RDATA;
            end else begin
              lat_cnt[c] <= lat_cnt[c] - 8'd1;
            end
          end

          C_RDATA: begin
            if (r_gnt[c] && rd_ready) begin
              rd_bytes <= rd_bytes + 64'd64;
              if (flit_i[c] == (cur_len[c] - 4'd1)) begin
                q_rd[c][0] <= q_rd[c][0] + PW'(1);
                cst[c]     <= C_IDLE;
                r_ptr      <= 2'((c + 1) % CH);
              end else begin
                flit_i[c] <= flit_i[c] + 4'd1;
              end
            end
          end

          C_WDATA: begin
            if (w_gnt[c] && wr_valid) begin
              for (int b = 0; b < 64; b++) begin
                if (wr_strb[b])
                  mem[c][wr_line][b*8 +: 8] <= wr_data[b*8 +: 8];
              end
              wr_bytes <= wr_bytes + 64'd64;
              if (wr_last) begin
                q_rd[c][1] <= q_rd[c][1] + PW'(1);
                cst[c]     <= C_IDLE;
                w_ptr      <= 2'((c + 1) % CH);
                wr_done    <= 1'b1;
                wr_resp    <= 2'b00;
              end else begin
                flit_i[c] <= flit_i[c] + 4'd1;
              end
            end
          end

          default: cst[c] <= C_IDLE;
        endcase
      end
    end
  end

endmodule
