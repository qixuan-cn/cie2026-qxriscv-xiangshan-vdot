//=============================================================================
// tpu_v2_pkg.sv -- V2 多 tile 阵列参数与 CSR 偏移
//
// 本文件是 V2 增量（WP5.1 多 tile 骨架）的唯一常量来源：
//   * tile 阵列规模与每 tile 私有 L2 分片容量；
//   * V2 新增 CSR（TILE_NUM / TILE_STATUS / TILE_PERF / NOC_STATUS）；
//   * 描述符邮箱寄存器（0x400 起，避开 ar/08 §8.2 规划到 0x354 的区间）。
//
// 说明：本增量每个 tile 独占一片 L2（1 MiB），合计 4 MiB，与 V1.5 单块
// L2 容量一致；跨 tile 共享 L2 与 NoC 在 WP5.2 增量接入。
//=============================================================================
package tpu_v2_pkg;

  // ---------------------------------------------------------------- 阵列参数
  localparam int TPU_V2_TILE_NUM = 4;        // 本增量：4 tile
  localparam int TPU_V2_L2_LINES = 16384;    // 每 tile 私有 L2：16384 行 = 1 MiB
  localparam int TPU_V2_L2_BANKS = 4;        // 每 tile L2 的 bank 数

  localparam logic [31:0] V2_ID      = 32'h5254_5650;   // "RVTP"
  // [31:24]=2 家族 / [23:16]=0 次版本 / [15:8]=4 tile 数 / [7:0]=0x40 深度 D
  localparam logic [31:0] V2_VERSION = 32'h0200_0440;

  // ---------------------------------------------------------------- 兼容 CSR
  localparam logic [11:0] CS2_ID        = 12'h000;   // 与 V1/V1.5 同址
  localparam logic [11:0] CS2_VERSION   = 12'h004;

  // ---------------------------------------------------------------- V2 新增 CSR
  localparam logic [11:0] CS2_TILE_NUM    = 12'h300;   // RO：有效 tile 数
  localparam logic [11:0] CS2_TILE_STATUS = 12'h304;   // RO：每 tile 1 字节 {6'd0,err,busy}
  localparam logic [11:0] CS2_TILE_PERF   = 12'h310;   // RO：TILE_PERF[i] = MAC 计数低 32 位
  localparam logic [11:0] CS2_NOC_STATUS  = 12'h320;   // RO：本增量无 NoC，读 0

  // ---------------------------------------------------------------- 描述符邮箱
  // 主机/测试把一条 64 B 描述符写入暂存区后置 CMD 启动对应 tile。
  localparam logic [11:0] CS2_DESC_ADDR = 12'h400;   // WO：[5:4]=tile, [3:0]=word
  localparam logic [11:0] CS2_DESC_DATA = 12'h404;   // RW：暂存字（读回便于调试）
  localparam logic [11:0] CS2_CMD       = 12'h408;   // WO：bit i=1 启动 tile i
  localparam logic [11:0] CS2_DONE      = 12'h40C;   // RO：bit i=1 表示 tile i 已完成
  localparam logic [11:0] CS2_TILE_ERR  = 12'h410;   // RO：CS2_TILE_ERR + 4*i = tile i 状态码

endpackage
