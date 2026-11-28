//=============================================================================
// tpu_tile_adapter.sv -- V1.5 → V1 tile 引擎适配层
//
// 职责：把 tpu_cmd_proc 送来的 512 bit 描述符（V2 描述符前 64 B）注入 V1
// tpu_top，驱动其内部 CSR 完成一次单描述符执行，并把结果映射回
// done/status/mac_ops。
//
// 关键点：
//   * V1 top 仍从 mem_raddr 取描述符；本层在 S_FETCH/S_FETCH2 直接把 desc
//     注入 mem_rdata，因此描述符只存在于 V1.5 队列侧，无需重复存放。
//   * 注入时强制 w11(next)=0，关闭 V1 内部描述符链：一次 tile 只执行一条。
//   * V1 的 ACT/TMEM/DRAM 侧端口原样引出，后续接 L2/DMA；当前由仿真外壳
//     接 tpu_mem_model 作为过渡。
//   * 每条命令前写 CS_ERROR=1 清除 V1 粘滞错误，保证 S_ERR 能回到 S_IDLE。
//=============================================================================
module tpu_tile_adapter
  import tpu_pkg::*;
(
  input  logic         clk,
  input  logic         rst_n,
  // ---------------------------------------------------------- 来自 cmd_proc
  input  logic         start,
  input  logic [511:0] desc,
  output logic         done,
  output logic [7:0]   status,
  output logic         busy,
  output logic [63:0]  mac_ops,
  // ---------------------------------------------------------- V1 DRAM 侧
  output logic [31:0]  mem_raddr,
  input  logic [511:0] mem_rdata,
  output logic [31:0]  mem_raddr1,       // WPB=2 第二权重读口
  input  logic [511:0] mem_rdata1,
  output logic [31:0]  mem_s_raddr,
  input  logic [31:0]  mem_s_rdata,
  output logic         mem_we,
  output logic [31:0]  mem_waddr,
  output logic [511:0] mem_wdata,
  output logic [63:0]  mem_wstrb,
  // ---------------------------------------------------------- 后门
  input  logic         act_h_we,
  input  logic [10:0]  act_h_idx,
  input  logic [3:0]   act_h_off,
  input  logic [63:0]  act_h_data,
  input  logic         tm_h_we,
  input  logic [13:0]  tm_h_addr,
  input  logic [31:0]  tm_h_data,
  output logic [31:0]  tm_h_rdata,
  // ---------------------------------------------------------- 调试
  output logic [3:0]   dbg_state
);

  // ---------------------------------------------------------------- 状态编码
  typedef enum logic [3:0] {
    A_IDLE, A_CLRERR, A_SETHEAD, A_START,
    A_WAIT, A_ERR, A_MAC0, A_MAC1, A_FIN
  } a_state_t;

  localparam logic [31:0] WAIT_MAX = 32'd2_000_000;

  // V1 STATUS 位（见 tpu_csr 读口）
  localparam int ST_BUSY = 0;
  localparam int ST_HALT = 1;
  localparam int ST_ERR  = 2;
  localparam int ST_TMO  = 5;

  a_state_t     state;
  logic [511:0] desc_r;
  logic         marker_sel;
  logic [31:0]  marker;
  logic [31:0]  wait_cnt;
  logic         run_seen;
  logic [31:0]  mac_lo, mac_hi;

  // V1 top 内部 CSR 总线
  logic         v1_cfg_we, v1_cfg_re;
  logic [11:0]  v1_cfg_addr;
  logic [31:0]  v1_cfg_wdata, v1_cfg_rdata;
  /* verilator lint_off UNUSEDSIGNAL */
  logic         v1_irq;
  /* verilator lint_on UNUSEDSIGNAL */
  logic [511:0] v1_mem_rdata;
  logic [3:0]   v1_state;

  assign marker   = marker_sel ? 32'h0000_0200 : 32'h0000_0100;
  assign busy     = (state != A_IDLE);
  assign done     = (state == A_FIN);
  assign mac_ops  = {mac_hi, mac_lo};
  assign dbg_state= v1_state;

  // 描述符注入：仅取指两拍覆盖读数据
  assign v1_mem_rdata =
      ((v1_state == S_FETCH) || (v1_state == S_FETCH2)) ? desc_r : mem_rdata;

  // ---------------------------------------------------------------- 内部 CSR
  always_comb begin
    v1_cfg_we    = 1'b0;
    v1_cfg_re    = 1'b0;
    v1_cfg_addr  = 12'd0;
    v1_cfg_wdata = 32'd0;
    case (state)
      A_CLRERR: begin
        v1_cfg_we    = 1'b1;
        v1_cfg_addr  = CS_ERROR;
        v1_cfg_wdata = 32'd1;
      end
      A_SETHEAD: begin
        v1_cfg_we    = 1'b1;
        v1_cfg_addr  = CS_DQ_HEAD;
        v1_cfg_wdata = marker;
      end
      A_START: begin
        v1_cfg_we    = 1'b1;
        v1_cfg_addr  = CS_CTRL;
        v1_cfg_wdata = 32'd1;
      end
      A_WAIT: begin
        v1_cfg_re   = 1'b1;
        v1_cfg_addr = CS_STATUS;
      end
      A_ERR: begin
        v1_cfg_re   = 1'b1;
        v1_cfg_addr = CS_ERROR;
      end
      A_MAC0: begin
        v1_cfg_re   = 1'b1;
        v1_cfg_addr = CS_MAC_LO;
      end
      A_MAC1: begin
        v1_cfg_re   = 1'b1;
        v1_cfg_addr = CS_MAC_HI;
      end
      default: ;
    endcase
  end

  // ---------------------------------------------------------------- 主状态机
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state      <= A_IDLE;
      desc_r     <= 512'd0;
      marker_sel <= 1'b0;
      wait_cnt   <= 32'd0;
      run_seen   <= 1'b0;
      status     <= 8'd0;
      mac_lo     <= 32'd0;
      mac_hi     <= 32'd0;
    end else begin
      case (state)
        A_IDLE: begin
          if (start) begin
            desc_r          <= desc;
            desc_r[383:352] <= 32'd0;      // 关闭 V1 内部 next 链
            marker_sel      <= ~marker_sel;
            wait_cnt        <= 32'd0;
            run_seen        <= 1'b0;
            status          <= 8'd0;
            state           <= A_CLRERR;
          end
        end
        A_CLRERR:  state <= A_SETHEAD;
        A_SETHEAD: state <= A_START;
        A_START:   state <= A_WAIT;
        A_WAIT: begin
          if (v1_cfg_rdata[ST_ERR]) begin
            state <= A_ERR;
          end else if (v1_cfg_rdata[ST_BUSY]) begin
            run_seen <= 1'b1;
            if (wait_cnt != WAIT_MAX) wait_cnt <= wait_cnt + 32'd1;
          end else if (run_seen && v1_cfg_rdata[ST_HALT]) begin
            status <= 8'd0;
            state  <= A_MAC0;
          end else if (v1_cfg_rdata[ST_TMO] || (wait_cnt == WAIT_MAX)) begin
            status <= E_TIMEOUT;
            state  <= A_MAC0;
          end else begin
            if (wait_cnt != WAIT_MAX) wait_cnt <= wait_cnt + 32'd1;
          end
        end
        A_ERR: begin
          status <= v1_cfg_rdata[7:0];
          state  <= A_MAC0;
        end
        A_MAC0: begin
          mac_lo <= v1_cfg_rdata;
          state  <= A_MAC1;
        end
        A_MAC1: begin
          mac_hi <= v1_cfg_rdata;
          state  <= A_FIN;
        end
        A_FIN: state <= A_IDLE;
        default: state <= A_IDLE;
      endcase
    end
  end

  // ---------------------------------------------------------------- V1 tile
  tpu_top u_tile (
    .clk          (clk),
    .rst_n        (rst_n),
    .cfg_we       (v1_cfg_we),
    .cfg_re       (v1_cfg_re),
    .cfg_addr     (v1_cfg_addr),
    .cfg_wdata    (v1_cfg_wdata),
    .cfg_rdata    (v1_cfg_rdata),
    .irq          (v1_irq),
    .mem_raddr    (mem_raddr),
    .mem_rdata    (v1_mem_rdata),
    .mem_raddr1   (mem_raddr1),
    .mem_rdata1   (mem_rdata1),
    .mem_s_raddr  (mem_s_raddr),
    .mem_s_rdata  (mem_s_rdata),
    .mem_we       (mem_we),
    .mem_waddr    (mem_waddr),
    .mem_wdata    (mem_wdata),
    .mem_wstrb    (mem_wstrb),
    .act_h_we     (act_h_we),
    .act_h_idx    (act_h_idx),
    .act_h_off    (act_h_off),
    .act_h_data   (act_h_data),
    .tm_h_we      (tm_h_we),
    .tm_h_addr    (tm_h_addr),
    .tm_h_data    (tm_h_data),
    .tm_h_rdata   (tm_h_rdata),
    .dbg_state    (v1_state)
  );

endmodule
