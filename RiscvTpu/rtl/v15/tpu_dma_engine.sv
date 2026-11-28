//=============================================================================
// tpu_dma_engine.sv -- V1.5 DMA（基于 tpu_mem_if 的 AXI4 主口）
//
// 命令：dir=0 主机→L2（读 AXI，写 L2）；dir=1 L2→主机（读 L2，写 AXI）。
// 每次搬运 64 B 一行；len_bytes 必须为 64 的倍数，按行循环。
//
// 读方向通过 tpu_mem_if 一次提交多个读突发（outstanding），再按拍从 L2 写口
// 落地；写方向按突发串行，L2 组合读直接驱动 W 数据。单次突发最多 256 拍，
// 更长的搬运自动拆分为多次突发。
//=============================================================================
module tpu_dma_engine (
  input  logic          clk,
  input  logic          rst_n,

  // ---------------------------------------------------------- 命令
  input  logic          start,
  input  logic          dir,          // 0: 主机→L2, 1: L2→主机
  input  logic [31:0]   host_addr,
  input  logic [1:0]    qid,
  input  logic [31:0]   l2_line,
  input  logic [31:0]   len_bytes,
  output logic          busy,
  output logic          done,
  output logic          err,
  output logic [7:0]    err_code,     // err 有效拍给出错误码（与 tpu_v15_pkg 对齐）

  // ---------------------------------------------------------- AXI4 读主口
  output logic [31:0]   m_araddr,
  output logic [7:0]    m_arlen,
  output logic          m_arvalid,
  input  logic          m_arready,
  input  logic [511:0]  m_rdata,
  input  logic [1:0]    m_rresp,
  input  logic          m_rlast,
  input  logic          m_rvalid,
  output logic          m_rready,

  // ---------------------------------------------------------- AXI4 写主口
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
  output logic          m_bready,

  // ---------------------------------------------------------- L2 写口
  output logic          l2_wr_en,
  output logic [1:0]    l2_wr_qid,
  output logic [31:0]   l2_wr_line,
  output logic [511:0]  l2_wr_data,
  input  logic          l2_wr_ovf,

  // ---------------------------------------------------------- L2 读口
  output logic          l2_rd_en,
  output logic [1:0]    l2_rd_qid,
  output logic [31:0]   l2_rd_line,
  input  logic [511:0]  l2_rd_data
);

  localparam int OUTSTANDING = 4;

  // 错误码（数值与 tpu_v15_pkg 的 E_* 一致；此处不依赖包以免增加编译顺序约束）
  localparam logic [7:0] EC_NONE = 8'h00;
  localparam logic [7:0] EC_DEC  = 8'h07;   // AXI DECERR
  localparam logic [7:0] EC_AXI  = 8'h08;   // AXI SLVERR
  localparam logic [7:0] EC_DMA  = 8'h0D;   // 非法长度
  localparam logic [7:0] EC_OVF  = 8'h10;   // L2 越界

  typedef enum logic [2:0] {
    D_IDLE, D_R, D_W_REQ, D_W_DATA, D_W_B
  } dstate_t;

  dstate_t      state;
  logic [1:0]   qid_r;
  logic [31:0]  host_cur;      // 下一个待提交的主机地址
  logic [31:0]  line_r;        // 当前 L2 行号
  logic [31:0]  beats_issue;   // 读：尚未提交给 mem_if 的拍数
  logic [31:0]  beats_rx;      // 读：尚未从 mem_if 收回的拍数
  logic [31:0]  beats_rem;     // 写：剩余总拍数
  logic [8:0]   brem;          // 写：当前突发剩余拍数
  logic [7:0]   ec_r;          // 首次错误码

  // ---------------------------------------------------------------- mem_if 互联
  logic         mif_req_valid, mif_req_ready, mif_req_write;
  logic [31:0]  mif_req_addr;
  logic [8:0]   mif_req_beats;
  logic [511:0] mif_rd_data;
  logic         mif_rd_valid, mif_rd_ready;
  logic [1:0]   mif_rd_resp;
  logic [511:0] mif_wr_data;
  logic [63:0]  mif_wr_strb;
  logic         mif_wr_last, mif_wr_valid, mif_wr_ready;
  logic         mif_wr_done;
  logic [1:0]   mif_wr_resp;

  // 当前请求的突发拍数：min(剩余, 256)
  logic [8:0] req_beats_rd, req_beats_wr;
  assign req_beats_rd = (beats_issue > 32'd256) ? 9'd256 : beats_issue[8:0];
  assign req_beats_wr = (beats_rem   > 32'd256) ? 9'd256 : beats_rem[8:0];

  assign mif_req_valid = ((state == D_R) && (beats_issue != 32'd0)) ||
                         (state == D_W_REQ);
  assign mif_req_write = (state == D_W_REQ);
  assign mif_req_addr  = host_cur;
  assign mif_req_beats = (state == D_R) ? req_beats_rd : req_beats_wr;

  assign mif_rd_ready  = (state == D_R);

  // 读返回数据写入 L2；响应错误或越界的拍不落地
  assign l2_wr_en   = (state == D_R) && mif_rd_valid && (mif_rd_resp == 2'b00);
  assign l2_wr_qid  = qid_r;
  assign l2_wr_line = line_r;
  assign l2_wr_data = mif_rd_data;

  // 写方向：L2 组合读直接驱动 W 数据
  assign mif_wr_valid = (state == D_W_DATA) && (brem != 9'd0);
  assign mif_wr_data  = l2_rd_data;
  assign mif_wr_strb  = {64{1'b1}};
  assign mif_wr_last  = (brem == 9'd1);

  assign l2_rd_en   = mif_wr_valid && mif_wr_ready;
  assign l2_rd_qid  = qid_r;
  assign l2_rd_line = line_r;

  assign busy     = (state != D_IDLE);
  assign err_code = ec_r;

  /* verilator lint_off PINCONNECTEMPTY */   // rd_last 由拍计数替代，不参与控制
  tpu_mem_if #(.OUTSTANDING (OUTSTANDING)) u_mif (
    .clk          (clk),
    .rst_n        (rst_n),
    .req_valid    (mif_req_valid),
    .req_ready    (mif_req_ready),
    .req_write    (mif_req_write),
    .req_addr     (mif_req_addr),
    .req_beats    (mif_req_beats),
    .rd_data      (mif_rd_data),
    .rd_valid     (mif_rd_valid),
    .rd_ready     (mif_rd_ready),
    .rd_last      (),
    .rd_resp      (mif_rd_resp),
    .wr_data      (mif_wr_data),
    .wr_strb      (mif_wr_strb),
    .wr_last      (mif_wr_last),
    .wr_valid     (mif_wr_valid),
    .wr_ready     (mif_wr_ready),
    .wr_done      (mif_wr_done),
    .wr_resp      (mif_wr_resp),
    .m_araddr     (m_araddr),
    .m_arlen      (m_arlen),
    .m_arvalid    (m_arvalid),
    .m_arready    (m_arready),
    .m_rdata      (m_rdata),
    .m_rresp      (m_rresp),
    .m_rlast      (m_rlast),
    .m_rvalid     (m_rvalid),
    .m_rready     (m_rready),
    .m_awaddr     (m_awaddr),
    .m_awlen      (m_awlen),
    .m_awvalid    (m_awvalid),
    .m_awready    (m_awready),
    .m_wdata      (m_wdata),
    .m_wstrb      (m_wstrb),
    .m_wlast      (m_wlast),
    .m_wvalid     (m_wvalid),
    .m_wready     (m_wready),
    .m_bresp      (m_bresp),
    .m_bvalid     (m_bvalid),
    .m_bready     (m_bready)
  );
  /* verilator lint_on PINCONNECTEMPTY */

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state       <= D_IDLE;
      qid_r       <= 2'd0;
      host_cur    <= 32'd0;
      line_r      <= 32'd0;
      beats_issue <= 32'd0;
      beats_rx    <= 32'd0;
      beats_rem   <= 32'd0;
      brem        <= 9'd0;
      ec_r        <= EC_NONE;
      done        <= 1'b0;
      err         <= 1'b0;
    end else begin
      done <= 1'b0;
      err  <= 1'b0;

      case (state)
        D_IDLE: begin
          if (start) begin
            qid_r     <= qid;
            host_cur  <= host_addr;
            line_r    <= l2_line;
            beats_rem <= len_bytes >> 6;
            brem      <= 9'd0;
            ec_r      <= EC_NONE;
            if ((len_bytes == 32'd0) || ((len_bytes & 32'h3F) != 32'd0)) begin
              ec_r <= EC_DMA;
              err  <= 1'b1;
            end else if (dir) begin
              state <= D_W_REQ;
            end else begin
              beats_issue <= len_bytes >> 6;
              beats_rx    <= len_bytes >> 6;
              state       <= D_R;
            end
          end
        end

        // -------------------------------------------------- 主机→L2
        D_R: begin
          // 提交读突发（mem_if 内部按 outstanding 排队）
          if (mif_req_valid && mif_req_ready) begin
            beats_issue <= beats_issue - 32'(req_beats_rd);
            host_cur    <= host_cur + (32'(req_beats_rd) << 6);
          end

          // 收回读数据并写 L2
          if (mif_rd_valid && mif_rd_ready) begin
            if ((mif_rd_resp != 2'b00) && (ec_r == EC_NONE))
              ec_r <= (mif_rd_resp == 2'b11) ? EC_DEC : EC_AXI;
            else if (l2_wr_ovf && (ec_r == EC_NONE))
              ec_r <= EC_OVF;

            line_r    <= line_r + 32'd1;
            beats_rx  <= beats_rx - 32'd1;

            if ((beats_rx == 32'd1) && (beats_issue == 32'd0)) begin
              if ((ec_r == EC_NONE) && (mif_rd_resp == 2'b00) && !l2_wr_ovf)
                done <= 1'b1;
              else
                err <= 1'b1;
              state <= D_IDLE;
            end
          end
        end

        // -------------------------------------------------- L2→主机
        D_W_REQ: begin
          if (mif_req_valid && mif_req_ready) begin
            brem  <= req_beats_wr;
            state <= D_W_DATA;
          end
        end
        D_W_DATA: begin
          if (mif_wr_valid && mif_wr_ready) begin
            line_r    <= line_r + 32'd1;
            host_cur  <= host_cur + 32'd64;
            brem      <= brem - 9'd1;
            beats_rem <= beats_rem - 32'd1;
            if (brem == 9'd1) state <= D_W_B;
          end
        end
        D_W_B: begin
          if (mif_wr_done) begin
            if (mif_wr_resp != 2'b00) begin
              ec_r <= (mif_wr_resp == 2'b11) ? EC_DEC : EC_AXI;
              err  <= 1'b1;
              state <= D_IDLE;
            end else if (beats_rem == 32'd0) begin
              done  <= 1'b1;
              state <= D_IDLE;
            end else begin
              state <= D_W_REQ;
            end
          end
        end

        default: state <= D_IDLE;
      endcase
    end
  end

endmodule
