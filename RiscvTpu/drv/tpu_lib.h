//=============================================================================
// tpu_lib.h -- V1.5 主机驱动库（后端无关）
//
// 设计目标：同一份驱动逻辑既可在真实 PCIe 卡上运行（BAR0 映射 + 主机内存），
// 也可在 Verilator 仿真中运行（后门访问仿真主机内存）。二者只通过
// tpu_backend_t 的 4 个回调区分：
//   rd32/wr32      -- 访问 BAR0 CSR 窗口（偏移见 tpu_uapi.h）
//   mem_write/read -- 访问主机内存（SQ/CQ/描述符；PCIe 设备按 PA 读取）
// 另有一个可选 step()，仅仿真后端用于推进时间。
//
// 典型用法：
//   tpu_dev_t dev;
//   tpu_open(&dev, &be);
//   tpu_queue_setup(&dev, 0, sq_host, 16, cq_host, 16);
//   tpu_enable(&dev, 1);
//   tpu_submit_ptr(&dev, desc_host, 128, cookie, seq);
//   tpu_wait(&dev, &cq, 100000);
//=============================================================================
#ifndef TPU_LIB_H
#define TPU_LIB_H

#include <stddef.h>
#include <stdint.h>

#include "tpu_uapi.h"

#ifdef __cplusplus
extern "C" {
#endif

// ---------------------------------------------------------------- 返回码
#define TPU_OK              0
#define TPU_ERR_PARAM      (-1)   // 参数非法
#define TPU_ERR_NODEV      (-2)   // 设备身份不符
#define TPU_ERR_STATE      (-3)   // 状态不允许（未使能/重复 setup）
#define TPU_ERR_QUEUE_FULL (-4)   // SQ 满
#define TPU_ERR_EMPTY      (-5)   // CQ 空
#define TPU_ERR_TIMEOUT    (-6)   // 等待完成超时

// ---------------------------------------------------------------- 后端接口
typedef struct tpu_backend {
  void     *ctx;
  uint32_t (*rd32)(void *ctx, uint32_t off);
  void     (*wr32)(void *ctx, uint32_t off, uint32_t val);
  void     (*mem_write)(void *ctx, uint64_t addr, const void *buf, size_t len);
  void     (*mem_read)(void *ctx, uint64_t addr, void *buf, size_t len);
  void     (*step)(void *ctx, uint32_t n);   // 可选：仿真推进 n 拍
} tpu_backend_t;

// ---------------------------------------------------------------- 设备信息
typedef struct {
  uint32_t id;
  uint32_t version;
  uint32_t caps;
  uint32_t pcie_cap;
  uint32_t dma_cap;
  uint32_t desc_v2;
  uint32_t nqueues;
  uint32_t addr_width;
} tpu_info_t;

// ---------------------------------------------------------------- 队列状态
// 每个队列独立维护主机地址、深度与软件影子头尾指针。
typedef struct {
  uint32_t qid;
  uint64_t sq_host;
  uint64_t cq_host;
  uint32_t sq_depth;
  uint32_t cq_depth;
  uint32_t sq_tail_shadow;   // 软件视角的 SQ 尾指针
  uint32_t cq_head_shadow;   // 软件视角的 CQ 头指针
  uint32_t setup;
} tpu_queue_t;

// ---------------------------------------------------------------- 设备句柄
typedef struct {
  tpu_backend_t be;
  tpu_info_t    info;
  tpu_queue_t   q[TPU_NQUEUES];
  uint32_t      qid;       // 默认队列（最近一次 queue_setup 的 qid）
  uint32_t      enabled;
} tpu_dev_t;

// ---------------------------------------------------------------- 生命周期
// 读身份寄存器并校验；成功后 dev->info 可用。
int  tpu_open(tpu_dev_t *dev, const tpu_backend_t *be);
void tpu_close(tpu_dev_t *dev);

// 配置一个队列：编程 SQ/CQ 基址与深度，清零头尾。要求设备当前未使能。
int  tpu_queue_setup(tpu_dev_t *dev, uint32_t qid,
                     uint64_t sq_host, uint32_t sq_depth,
                     uint64_t cq_host, uint32_t cq_depth);

int  tpu_enable(tpu_dev_t *dev, int en);

// ---------------------------------------------------------------- 提交/完成
// 提交一条 32 B SQ 条目：写入 sq_host[tail]，推进尾指针并写 doorbell。
// _q 版本显式指定队列；无后缀版本作用于 dev->qid（默认队列）。
int  tpu_submit_q(tpu_dev_t *dev, uint32_t qid, const tpu_sq_entry_t *e);
int  tpu_submit(tpu_dev_t *dev, const tpu_sq_entry_t *e);

// 便捷接口：构造指针模式 SQ 条目并提交。
int  tpu_submit_ptr_q(tpu_dev_t *dev, uint32_t qid, uint64_t desc_addr,
                      uint32_t size, uint32_t cookie, uint32_t seq);
int  tpu_submit_ptr(tpu_dev_t *dev, uint64_t desc_addr, uint32_t size,
                    uint32_t cookie, uint32_t seq);

// 把生成好的描述符写入 desc_host，再以指针模式提交（一次调用完成"生成→提交"）。
// size 只能为 64 或 128；desc_host 须 64 B 对齐。
int  tpu_submit_desc_q(tpu_dev_t *dev, uint32_t qid, uint64_t desc_host,
                       const tpu_desc_v2_t *d, uint32_t size,
                       uint32_t cookie, uint32_t seq);
int  tpu_submit_desc(tpu_dev_t *dev, uint64_t desc_host,
                     const tpu_desc_v2_t *d, uint32_t size,
                     uint32_t cookie, uint32_t seq);

// 非阻塞取一条完成：有则填入 *out、推进 CQ 头指针并返回 1；无则返回 0。
// 出错返回负值（仅参数/状态错误；命令错误体现在 cq.status）。
int  tpu_poll_q(tpu_dev_t *dev, uint32_t qid, tpu_cq_entry_t *out);
int  tpu_poll(tpu_dev_t *dev, tpu_cq_entry_t *out);

// 阻塞等待指定队列的一条完成；max_iters 为轮询次数上限。
int  tpu_wait_q(tpu_dev_t *dev, uint32_t qid, tpu_cq_entry_t *out, int max_iters);
int  tpu_wait(tpu_dev_t *dev, tpu_cq_entry_t *out, int max_iters);

// ---------------------------------------------------------------- 中断/错误
void tpu_irq_enable(tpu_dev_t *dev, int en);
void tpu_irq_mask(tpu_dev_t *dev, uint32_t mask);
void tpu_irq_ack(tpu_dev_t *dev);      // 清所有队列中断并保持使能状态
uint32_t tpu_get_error(tpu_dev_t *dev);
void tpu_clear_error(tpu_dev_t *dev);
uint32_t tpu_get_status(tpu_dev_t *dev);

// ---------------------------------------------------------------- 遥测
typedef struct {
  uint32_t status;
  uint32_t error;
  uint32_t icount;
  uint32_t ecc;          // [15:0] 可纠计数，[31:16] 不可纠计数（相对清零后）
  uint64_t cycles;
} tpu_telemetry_t;

void tpu_telemetry(tpu_dev_t *dev, tpu_telemetry_t *t);
void tpu_clear_ecc(tpu_dev_t *dev);    // 把 ECC 计数基线抬到当前值（W1C 相对清零）

#ifdef __cplusplus
}
#endif

#endif // TPU_LIB_H
