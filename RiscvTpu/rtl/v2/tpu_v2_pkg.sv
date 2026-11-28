//=============================================================================
// tpu_v2_pkg.sv -- V2 多 tile 阵列参数与 CSR 偏移
//
// 本文件是 V2 增量（WP5.1 多 tile 骨架）的唯一常量来源：
//   * tile 阵列规模与每 tile 私有 L2 分片容量；
//   * V2 新增 CSR（TILE_NUM / TILE_STATUS / TILE_PERF / NOC_STATUS）；
//   * 描述符邮箱寄存器（0x400 起，避开 ar/08 §8.2 规划到 0x354 的区间）。
//
// 说明：每个 tile 独占一片 L2（1 MiB），合计 4 MiB，与 V1.5 单块 L2 容量
// 一致；WP5.2 增量在顶层增加一片 1 MiB 共享 L2，并由简化 NoC（4 条命令
// 虚通道 + 轮转仲裁 + XY 风格节点寻址）承担 tile ↔ tile / tile ↔ 共享 L2
// 的 64 B flit 搬运。
//=============================================================================
package tpu_v2_pkg;

  // ---------------------------------------------------------------- 阵列参数
  localparam int TPU_V2_TILE_NUM = 4;        // 本增量：4 tile
  localparam int TPU_V2_L2_LINES = 16384;    // 每 tile 私有 L2：16384 行 = 1 MiB
  localparam int TPU_V2_L2_BANKS = 4;        // 每 tile L2 的 bank 数

  // ---------------------------------------------------------------- NoC 参数
  // 节点号：0..TILE_NUM-1 = 各 tile 私有 L2，TILE_NUM = 共享 L2。
  localparam int TPU_V2_NOC_SLOTS    = 4;                  // 命令虚通道/槽位数
  localparam int TPU_V2_SHARED_LINES = 16384;              // 共享 L2：16384 行 = 1 MiB
  localparam int TPU_V2_SHARED_NODE  = TPU_V2_TILE_NUM;    // 共享 L2 的节点号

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
  localparam logic [11:0] CS2_NOC_STATUS = 12'h320;   // RO：[3:0]active [7:4]done [11:8]err [12]busy

  // ---------------------------------------------------------------- 描述符邮箱
  // 主机/测试把一条 64 B 描述符写入暂存区后置 CMD 启动对应 tile。
  localparam logic [11:0] CS2_DESC_ADDR = 12'h400;   // WO：[5:4]=tile, [3:0]=word
  localparam logic [11:0] CS2_DESC_DATA = 12'h404;   // RW：暂存字（读回便于调试）
  localparam logic [11:0] CS2_CMD       = 12'h408;   // WO：bit i=1 启动 tile i
  localparam logic [11:0] CS2_DONE      = 12'h40C;   // RO：bit i=1 表示 tile i 已完成
  localparam logic [11:0] CS2_TILE_ERR  = 12'h410;   // RO：CS2_TILE_ERR + 4*i = tile i 状态码

  // ---------------------------------------------------------------- NoC 命令邮箱
  // 每个槽位保存一条搬运命令：从 src_node 的 src_addr 起，搬运 len 个 64 B
  // flit 到 dst_node 的 dst_addr。槽位由 CFG[1:0] 选择，GO 按位启动。
  localparam logic [11:0] CS2_NOC_CFG  = 12'h420;   // RW：[1:0]=slot, [6:4]=src_node,
                                                    //     [10:8]=dst_node, [31:16]=len(flit)
  localparam logic [11:0] CS2_NOC_SRC  = 12'h424;   // RW：源字节地址（64 B 对齐）
  localparam logic [11:0] CS2_NOC_DST  = 12'h428;   // RW：目的字节地址（64 B 对齐）
  localparam logic [11:0] CS2_NOC_GO   = 12'h42C;   // WO：bit i=1 启动槽位 i
  localparam logic [11:0] CS2_NOC_DONE = 12'h430;   // RO：bit i=1 表示槽位 i 已完成
  localparam logic [11:0] CS2_NOC_ERR  = 12'h434;   // RO：bit i=1 表示槽位 i 参数非法

endpackage
