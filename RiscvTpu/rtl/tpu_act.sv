//=============================================================================
// tpu_act.sv -- 激活 RAM：ACT_ROWS x ACT_BLOCKS x 64 B + 每 (row,block) 8 B scale
//
// 写口：QUANT（或仿真预装载）按 8 B 写，偏移 0..7 = 数据，8 = scale 记录。
// 读口：NRD 个组合读口，返回 64 B 激活 + 8 B scale（Sa + 4xda）；
//       另有一组同样宽度的第二读口（WPB=2 时同时取相邻两个 block）。
//
// 2026-12-26：memory 改成「字数组」（每块一个 512-bit 字），读口一次读整字。
//   原先是按字节索引的循环（dat[b64+i]），Yosys 会把它拆成每口 64 个 $memrd
//   （全设计 276 个），memory_libmap 的 SAT 资源共享分析变成 O(n^2) 而爆炸（>1h）。
//   改成字数组后每个读口只有 1 个 $memrd。
//=============================================================================
module tpu_act #(
  parameter int ROWS   = 64,
  parameter int BLOCKS = 32,
  parameter int NRD    = 8
) (
  input  logic         clk,
  // 读口
  input  logic [10:0]  rd_idx  [NRD],
  output logic [511:0] rd_dat  [NRD],
  output logic [63:0]  rd_scl  [NRD],
  // 第二读口（WPB=2）
  input  logic [10:0]  rd1_idx [NRD],
  output logic [511:0] rd1_dat [NRD],
  output logic [63:0]  rd1_scl [NRD],
  // 写口（8 B）
  input  logic         we,
  input  logic [10:0]  w_idx,
  input  logic [3:0]   w_off,
  input  logic [63:0]  w_data
);

  localparam int NBLK = ROWS * BLOCKS;

  logic [511:0] dat [NBLK];   // 每块 64 B
  logic [63:0]  scl [NBLK];   // 每块 8 B

  // 同步读（1 拍延迟）：BRAM 需要同步读才能映射。MXU 侧已做 1 拍 prefetch。
  always_ff @(posedge clk) begin
    for (int p = 0; p < NRD; p++) begin
      rd_dat[p]  <= dat[rd_idx[p]];
      rd_scl[p]  <= scl[rd_idx[p]];
      rd1_dat[p] <= dat[rd1_idx[p]];
      rd1_scl[p] <= scl[rd1_idx[p]];
    end
  end

  always_ff @(posedge clk) begin
    if (we) begin
      case (w_off)
        4'd0: dat[w_idx][ 63:  0] <= w_data;
        4'd1: dat[w_idx][127: 64] <= w_data;
        4'd2: dat[w_idx][191:128] <= w_data;
        4'd3: dat[w_idx][255:192] <= w_data;
        4'd4: dat[w_idx][319:256] <= w_data;
        4'd5: dat[w_idx][383:320] <= w_data;
        4'd6: dat[w_idx][447:384] <= w_data;
        4'd7: dat[w_idx][511:448] <= w_data;
        default: scl[w_idx] <= w_data;
      endcase
    end
  end

endmodule
