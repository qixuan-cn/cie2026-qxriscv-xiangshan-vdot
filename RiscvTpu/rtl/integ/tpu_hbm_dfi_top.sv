//=============================================================================
// tpu_hbm_dfi_top.sv -- HBM2e 控制器 + DFI PHY 行为模型（可替换 tpu_hbm2e）
//
// 端口 1..6 段与 rtl/v2/tpu_hbm2e.sv 完全一致，可直接替换：
//   * 4 通道 / 64 B flit / 读写队列 / 读优先 / 反压 / 带宽与通道计数；
//   * 内部把请求翻译成 DFI 5.0 子集命令，经 tpu_hbm_dfi_model 行为 PHY 落盘。
// 末尾额外给出 DFI 初始化与命令计数，供集成测试观测。
//
// 真实芯片上把 tpu_hbm_dfi_model 换成厂商 HBM2e PHY 硬 IP（DFI 兼容）即可，
// 控制器前端与 L2 侧接口不变。
//=============================================================================
module tpu_hbm_dfi_top #(
  parameter int CH    = 4,
  parameter int LINES = 1024,
  parameter int QD    = 4,
  parameter int LAT   = 4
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

  // ---------------------------------------------------------- 调试（DFI）
  output logic             dfi_init_done,
  output logic [31:0]      dbg_act_cnt,
  output logic [31:0]      dbg_rd_cnt,
  output logic [31:0]      dbg_wr_cnt
);

  // ---------------------------------------------------------------- DFI 内部线
  logic [CH-1:0]        dfi_cs_n;
  logic [CH-1:0]        dfi_act_n;
  logic [CH-1:0]        dfi_ras_n;
  logic [CH-1:0]        dfi_cas_n;
  logic [CH-1:0]        dfi_we_n;
  logic [CH-1:0][3:0]   dfi_bank;
  logic [CH-1:0][13:0]  dfi_address;
  logic [CH-1:0]        dfi_wrdata_en;
  logic [CH-1:0][511:0] dfi_wrdata;
  logic [CH-1:0][63:0]  dfi_wrdata_mask;
  logic [CH-1:0]        dfi_rddata_en;
  logic [CH-1:0]        dfi_rddata_valid;
  logic [CH-1:0][511:0] dfi_rddata;

  tpu_hbm_dfi_ctrl #(
    .CH (CH),
    .QD (QD)
  ) u_ctrl (
    .clk              (clk),
    .rst_n            (rst_n),
    .req_valid        (req_valid),
    .req_ready        (req_ready),
    .req_write        (req_write),
    .req_addr         (req_addr),
    .req_len          (req_len),
    .req_tag          (req_tag),
    .rd_data          (rd_data),
    .rd_valid         (rd_valid),
    .rd_ready         (rd_ready),
    .rd_last          (rd_last),
    .rd_tag           (rd_tag),
    .wr_data          (wr_data),
    .wr_strb          (wr_strb),
    .wr_last          (wr_last),
    .wr_valid         (wr_valid),
    .wr_ready         (wr_ready),
    .wr_done          (wr_done),
    .wr_resp          (wr_resp),
    .ch_busy          (ch_busy),
    .rd_bytes         (rd_bytes),
    .wr_bytes         (wr_bytes),
    .ch_req           (ch_req),
    .dfi_cs_n         (dfi_cs_n),
    .dfi_act_n        (dfi_act_n),
    .dfi_ras_n        (dfi_ras_n),
    .dfi_cas_n        (dfi_cas_n),
    .dfi_we_n         (dfi_we_n),
    .dfi_bank         (dfi_bank),
    .dfi_address      (dfi_address),
    .dfi_wrdata_en    (dfi_wrdata_en),
    .dfi_wrdata       (dfi_wrdata),
    .dfi_wrdata_mask  (dfi_wrdata_mask),
    .dfi_rddata_en    (dfi_rddata_en),
    .dfi_rddata_valid (dfi_rddata_valid),
    .dfi_rddata       (dfi_rddata),
    .dfi_init_done    (dfi_init_done),
    .dbg_act_cnt      (dbg_act_cnt),
    .dbg_rd_cnt       (dbg_rd_cnt),
    .dbg_wr_cnt       (dbg_wr_cnt)
  );

  tpu_hbm_dfi_model #(
    .CH    (CH),
    .LINES (LINES),
    .LAT   (LAT)
  ) u_phy (
    .clk              (clk),
    .rst_n            (rst_n),
    .dfi_cs_n         (dfi_cs_n),
    .dfi_act_n        (dfi_act_n),
    .dfi_ras_n        (dfi_ras_n),
    .dfi_cas_n        (dfi_cas_n),
    .dfi_we_n         (dfi_we_n),
    .dfi_bank         (dfi_bank),
    .dfi_address      (dfi_address),
    .dfi_wrdata_en    (dfi_wrdata_en),
    .dfi_wrdata       (dfi_wrdata),
    .dfi_wrdata_mask  (dfi_wrdata_mask),
    .dfi_rddata_en    (dfi_rddata_en),
    .dfi_rddata_valid (dfi_rddata_valid),
    .dfi_rddata       (dfi_rddata),
    .dfi_init_done    (dfi_init_done)
  );

endmodule
