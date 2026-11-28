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

  localparam logic [31:0] V2_ID      = 32'h5254_5650;   // "RVTP"
  // [31:24]=2 家族 / [23:16]=0 次版本 / [15:8]=4 tile 数 / [7:0]=0x40 深度 D
  localparam logic [31:0] V2_VERSION = 32'h0200_0440;

  // ---------------------------------------------------------------- 兼容 CSR
  localparam logic [11:0] CS2_ID        = 12'h000;   // 与 V1/V1.5 同址
  localparam logic [11:0] CS2_VERSION   = 12'h004;

  // ---------------------------------------------------------------- V2 新增 CSR
  localparam logic [11:0] CS2_TILE_NUM    = 12'h300;   // RO：有效 tile 数
  localparam logic [11:0] CS2_TILE_STATUS = 12'h304;   // RO：每 tile 1 字节 {6'd0,err,busy}
  localparam logic [11:0] CS2_TILE_SHAPE  = 12'h308;   // RO：[15:0]=TILE_M [31:16]=TILE_N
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

  // ---------------------------------------------------------------- 调度器
  // 一条 GEMM(M,N,K) 按 TILE_M × TILE_N 切成 work item，轮转派发到空闲 tile。
  // WP2.4：阵列维度是编译期参数，同一 RTL 生成两种配置（ar/08 §3.1）：
  //   TPU_TILE_S = 32×64（入门卡），TPU_TILE_L = 64×64（高端卡）。
  // 本增量默认 L 配置；顶层 tpu_v2_top 的 TILE_M/TILE_N 可被 -G 覆盖。
  // S 配置（32×64）由顶层 -GTILE_M=32 覆盖得到，无需额外常量。
  localparam int TPU_V2_TILE_M = 64;   // L 配置（默认）：64×64
  localparam int TPU_V2_TILE_N = 64;
  localparam logic [7:0] EV_NONE = 8'hFF;           // 事件号 0x00/0xFF = 无依赖/不置事件

  // 调度器错误码（V1 用 0x01–0x0F，0x90 起为 V2 调度层）
  localparam logic [7:0] E_SCH_OP     = 8'h90;      // 不支持的操作码
  localparam logic [7:0] E_SCH_SHAPE  = 8'h91;      // M/N/K 为 0 或 work item 数溢出
  localparam logic [7:0] E_SCH_BUSY   = 8'h92;      // 调度器忙时重复提交
  localparam logic [7:0] E_SCH_ACT    = 8'h93;      // M 超出本 tile ACT 容量（需 V2 ACT 扩容）

  localparam logic [11:0] CS2_SCH_ADDR   = 12'h440; // RW：[3:0]=word（16 字作业描述符邮箱）
  localparam logic [11:0] CS2_SCH_DATA   = 12'h444; // RW：暂存字
  localparam logic [11:0] CS2_SCH_CMD    = 12'h448; // WO：bit0=1 提交作业
  localparam logic [11:0] CS2_SCH_STATUS = 12'h44C; // RO：[0]busy [1]done [2]err
                                                    //     [15:8]items_done [23:16]items_total
  localparam logic [11:0] CS2_SCH_ERR    = 12'h450; // RO：[7:0] 调度错误码
  localparam logic [11:0] CS2_SCH_ITEM   = 12'h458; // RO：[15:0]items_done [31:16]items_total
  localparam logic [11:0] CS2_EVENT      = 12'h454; // RW：[31:0] 事件位图（调度器完成时置位）

  // ---------------------------------------------------------------- 多作业队列（WP5.4）
  // CS2_SCH_PUSH 把当前 16 字作业邮箱快照压入深度 JOBQ_DEPTH 的队列，调度器空闲时
  // 依次出队执行；CS2_SCH_CMD 仍是"立即提交"（忙时 E_SCH_BUSY 语义不变）。
  localparam int JOBQ_DEPTH = 4;
  localparam logic [11:0] CS2_SCH_QSTAT = 12'h45C; // RO：[7:0]count [8]full_err
                                                   //     [15:9]depth [23:16]jobs_done [24]busy
  localparam logic [11:0] CS2_SCH_PUSH  = 12'h460; // WO：bit0=1 入队（快照作业邮箱）

  // ---------------------------------------------------------------- 跨 cluster 同步（WP5.4）
  // 硬件 barrier：主机把参与 tile 集合写入 mask，各 tile 逐一 arrive；mask 内全部
  // 到达即 satisfied，并（可选）置 event_id 对应事件供另一簇作业等待。适用于把
  // TILE_NUM 个 tile 划分为多个逻辑 cluster（如 {0,1}/{2,3}）后做簇内/簇间同步。
  localparam logic [11:0] CS2_SYNC_CFG  = 12'h464; // RW：[TILE_NUM-1:0]mask [15:8]event_id
  localparam logic [11:0] CS2_SYNC_ARR  = 12'h468; // WO：bit i=1 表示 tile i 到达
  localparam logic [11:0] CS2_SYNC_STAT = 12'h46C; // RO：[TILE_NUM-1:0]arrived [8]satisfied
                                                   //     [9]released [23:16]event_id
  localparam logic [11:0] CS2_SYNC_REL  = 12'h470; // WO：bit0=1 释放（清 arrived/satisfied）

endpackage
