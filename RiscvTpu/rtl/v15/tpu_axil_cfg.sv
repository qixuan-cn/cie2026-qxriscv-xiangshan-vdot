//=============================================================================
// tpu_axil_cfg.sv -- AXI4-Lite 从口 → CSR 寄存器总线桥
//
// PCIe 硬核/根复杂通过 BAR0 的 AXI4-Lite 访问 V1.5 寄存器窗口。本模块把
// AW/W/B、AR/R 两次握手转换成 csr 的 cfg_we/cfg_re 单拍脉冲，并在越界地址
// 或非整字写时返回 SLVERR。
//
// 约定：
//   * 只支持 32-bit 整字写（wstrb 必须为 4'hF），否则 SLVERR 且不写寄存器；
//   * 地址 < CSR_LIMIT 才映射到 CSR，其余返回 SLVERR、读数据为 0；
//   * 写通道与读通道独立握手，但执行拍互斥（写优先），共享 cfg_addr。
//=============================================================================
module tpu_axil_cfg #(
  parameter logic [31:0] CSR_LIMIT = 32'h0000_0400
) (
  input  logic        clk,
  input  logic        rst_n,

  // ---------------------------------------------------------- AXI4-Lite 从口
  input  logic [31:0] s_awaddr,
  input  logic        s_awvalid,
  output logic        s_awready,
  input  logic [31:0] s_wdata,
  input  logic [3:0]  s_wstrb,
  input  logic        s_wvalid,
  output logic        s_wready,
  output logic [1:0]  s_bresp,
  output logic        s_bvalid,
  input  logic        s_bready,
  input  logic [31:0] s_araddr,
  input  logic        s_arvalid,
  output logic        s_arready,
  output logic [31:0] s_rdata,
  output logic [1:0]  s_rresp,
  output logic        s_rvalid,
  input  logic        s_rready,

  // ---------------------------------------------------------- CSR 总线
  output logic        cfg_we,
  output logic        cfg_re,
  output logic [11:0] cfg_addr,
  output logic [31:0] cfg_wdata,
  input  logic [31:0] cfg_rdata
);

  localparam logic [1:0] RESP_OKAY   = 2'b00;
  localparam logic [1:0] RESP_SLVERR = 2'b10;

  typedef enum logic [1:0] { W_IDLE, W_EXEC, W_RESP } wstate_t;
  typedef enum logic [1:0] { R_IDLE, R_EXEC, R_RESP } rstate_t;

  wstate_t    wstate;
  rstate_t    rstate;
  logic       aw_have, w_have;
  logic [31:0] awaddr_r, wdata_r;
  logic [3:0]  wstrb_r;
  logic [1:0]  bresp_r;

  logic [31:0] araddr_r;
  logic [31:0] rdata_r;
  logic [1:0]  rresp_r;

  logic        wr_ok, rd_ok;

  assign s_awready = (wstate == W_IDLE) && !aw_have;
  assign s_wready  = (wstate == W_IDLE) && !w_have;
  assign s_bresp   = bresp_r;
  assign s_bvalid  = (wstate == W_RESP);
  assign s_arready = (rstate == R_IDLE);
  assign s_rdata   = rdata_r;
  assign s_rresp   = rresp_r;
  assign s_rvalid  = (rstate == R_RESP);

  // 写优先：写执行拍独占 cfg_addr；读执行拍让出一拍。
  assign cfg_we    = (wstate == W_EXEC) && wr_ok;
  assign cfg_re    = (rstate == R_EXEC) && (wstate != W_EXEC);
  assign cfg_addr  = (wstate == W_EXEC) ? awaddr_r[11:0] : araddr_r[11:0];
  assign cfg_wdata = wdata_r;

  assign wr_ok = (awaddr_r < CSR_LIMIT) && (wstrb_r == 4'hF);
  assign rd_ok = (araddr_r < CSR_LIMIT);

  // ---------------------------------------------------------------- 写通道
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      wstate  <= W_IDLE;
      aw_have <= 1'b0;
      w_have  <= 1'b0;
      awaddr_r <= 32'd0;
      wdata_r  <= 32'd0;
      wstrb_r  <= 4'd0;
      bresp_r  <= RESP_OKAY;
    end else begin
      case (wstate)
        W_IDLE: begin
          if (s_awvalid && s_awready) begin
            aw_have  <= 1'b1;
            awaddr_r <= s_awaddr;
          end
          if (s_wvalid && s_wready) begin
            w_have  <= 1'b1;
            wdata_r <= s_wdata;
            wstrb_r <= s_wstrb;
          end
          if ((aw_have || (s_awvalid && s_awready)) &&
              (w_have  || (s_wvalid && s_wready)))
            wstate <= W_EXEC;
        end
        W_EXEC: begin
          bresp_r <= wr_ok ? RESP_OKAY : RESP_SLVERR;
          aw_have <= 1'b0;
          w_have  <= 1'b0;
          wstate  <= W_RESP;
        end
        W_RESP: begin
          if (s_bready)
            wstate <= W_IDLE;
        end
        default: wstate <= W_IDLE;
      endcase
    end
  end

  // ---------------------------------------------------------------- 读通道
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rstate  <= R_IDLE;
      araddr_r <= 32'd0;
      rdata_r  <= 32'd0;
      rresp_r  <= RESP_OKAY;
    end else begin
      case (rstate)
        R_IDLE: begin
          if (s_arvalid && s_arready) begin
            araddr_r <= s_araddr;
            rstate   <= R_EXEC;
          end
        end
        R_EXEC: begin
          if (wstate != W_EXEC) begin
            rdata_r <= rd_ok ? cfg_rdata : 32'd0;
            rresp_r <= rd_ok ? RESP_OKAY : RESP_SLVERR;
            rstate  <= R_RESP;
          end
        end
        R_RESP: begin
          if (s_rready)
            rstate <= R_IDLE;
        end
        default: rstate <= R_IDLE;
      endcase
    end
  end

endmodule
