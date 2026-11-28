//=============================================================================
// tpu_uapi.h -- V1.5 主机驱动/测试共享的 ABI 定义
//
// 唯一定义来源：rtl/v15/tpu_v15_pkg.sv 与 ar/07_V1.5_详细设计.md §4/§5/§6。
// 这里只放"主机侧可见"的常量与结构，RTL 内部状态/信号不暴露。
// 任何 CSR 偏移、队列布局、描述符字段的改动都必须同步本文件与 RTL。
//=============================================================================
#ifndef TPU_UAPI_H
#define TPU_UAPI_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// ---------------------------------------------------------------- 设备身份
#define TPU_ID_RVTP        0x52545650u   // "RVTP"
#define TPU_VERSION_V15    0x01510840u   // family1 / v1.5 / WPB1 / 8 列 / D64
#define TPU_CAPS_V15       0x00000827u
#define TPU_PCIE_CAP_V15   0x00000101u   // rate=Gen4, width=16
#define TPU_DMA_CAP_V15    0x00300004u   // 4 队列, 48 bit 地址
#define TPU_DESC_V2_V15    0x00000001u

// CAPS 位（与 V1 tpu_pkg 对齐，bit11 为 V1.5 新增多队列）
#define TPU_CAP_GEMM       (1u << 0)
#define TPU_CAP_QUANT      (1u << 1)
#define TPU_CAP_COPY       (1u << 2)
#define TPU_CAP_BAR        (1u << 5)
#define TPU_CAP_MULTI_Q    (1u << 11)

// DMA_CAP 字段
#define TPU_DMA_CAP_NQ(c)       ((c) & 0xFFu)          // [7:0]   队列数
#define TPU_DMA_CAP_AW(c)       (((c) >> 16) & 0xFFu)  // [23:16] 地址位宽

// ---------------------------------------------------------------- 队列参数
#define TPU_NQUEUES        4
#define TPU_SQ_ENTRY_BYTES 32
#define TPU_CQ_ENTRY_BYTES 16
#define TPU_DESC_MIN_BYTES 64
#define TPU_DESC_MAX_BYTES 128

// ---------------------------------------------------------------- CSR 偏移
#define TPU_CSR_ID          0x000u
#define TPU_CSR_VERSION     0x004u
#define TPU_CSR_CTRL        0x008u
#define TPU_CSR_STATUS      0x00Cu
#define TPU_CSR_CYCLES_LO   0x01Cu
#define TPU_CSR_CYCLES_HI   0x020u
#define TPU_CSR_ICOUNT      0x024u
#define TPU_CSR_CAPS        0x040u
#define TPU_CSR_ERROR       0x044u
#define TPU_CSR_PCIE_CAP    0x100u
#define TPU_CSR_PCIE_CTRL   0x104u
#define TPU_CSR_DMA_CAP     0x110u
#define TPU_CSR_DMA_CTRL    0x120u
#define TPU_CSR_DMA_SRC     0x124u   // DMA 主机源/目的地址
#define TPU_CSR_DMA_DST     0x128u   // DMA L2 起始行号
#define TPU_CSR_DMA_LEN     0x12Cu   // DMA 字节数（64 的倍数）
#define TPU_CSR_SQ_BASE     0x130u   // + q*0x10
#define TPU_CSR_CQ_BASE     0x1B0u   // + q*0x10
#define TPU_CSR_IRQ_CFG     0x200u
#define TPU_CSR_IRQ_MASK    0x204u
#define TPU_CSR_IRQ_STATUS  0x208u   // RO：[3:0] 各队列挂起，[4] 错误向量挂起
#define TPU_CSR_IRQ_VEC     0x20Cu   // RO：[2:0] 选中向量，[3] 有效
#define TPU_CSR_ECC_STATUS  0x220u   // [15:0] 可纠计数，[31:16] 不可纠计数；W1C 相对清零
#define TPU_CSR_L2_CTRL     0x230u   // RO：[7:0] L2 分区数（V1.5 预取在描述符级）
#define TPU_ECC_CLR_ALL     0x00010001u   // ECC_STATUS 写：同时清可纠/不可纠基线
#define TPU_CSR_DESC_V2     0x240u


// 队列内子偏移（SQ/CQ 相同布局；SQ.TAIL 只写、CQ.TAIL 只读）
#define TPU_Q_BASE          0x0u
#define TPU_Q_HEAD          0x4u
#define TPU_Q_TAIL          0x8u
#define TPU_Q_SIZE          0xCu
#define TPU_Q_STRIDE        0x10u

#define TPU_SQ_REG(q, sub)  (TPU_CSR_SQ_BASE + (uint32_t)(q) * TPU_Q_STRIDE + (sub))
#define TPU_CQ_REG(q, sub)  (TPU_CSR_CQ_BASE + (uint32_t)(q) * TPU_Q_STRIDE + (sub))

// ---------------------------------------------------------------- 控制/状态
#define TPU_CTRL_ENABLE     (1u << 0)
#define TPU_IRQCFG_ENABLE   (1u << 0)
#define TPU_IRQCFG_CLEAR    (1u << 1)
#define TPU_IRQCFG_ERR_VEC  (1u << 2)   // 错误向量使能（每队列 + 1 错误向量）
#define TPU_IRQ_VEC_ERR     4u          // 错误向量号 = 队列数
#define TPU_ERR_CLEAR       (1u << 0)

#define TPU_STATUS_BUSY     (1u << 0)
#define TPU_STATUS_ERROR    (1u << 1)
#define TPU_STATUS_IRQ      (1u << 4)
#define TPU_STATUS_READY    (1u << 8)

// ---------------------------------------------------------------- 错误码
#define TPU_E_NONE          0x00u
#define TPU_E_DESC_ALIGN    0x01u
#define TPU_E_DESC_RANGE    0x02u
#define TPU_E_DESC_OP       0x03u
#define TPU_E_DESC_FLAGS    0x04u
#define TPU_E_SHAPE         0x05u
#define TPU_E_ADDR_ALIGN    0x06u
#define TPU_E_AXI_DECERR    0x07u
#define TPU_E_AXI_SLVERR    0x08u
#define TPU_E_TIMEOUT       0x09u
#define TPU_E_ACC_OVF       0x0Au
#define TPU_E_SBUF          0x0Bu
#define TPU_E_PCIE          0x0Cu
#define TPU_E_DMA           0x0Du
#define TPU_E_ECC_UNC       0x0Eu
#define TPU_E_ECC_COR       0x0Fu
#define TPU_E_SMEM_OVF      0x10u

// ---------------------------------------------------------------- 描述符 op
#define TPU_OP_GEMM         0x01u
#define TPU_OP_COPY         0x02u
#define TPU_OP_QUANT        0x03u
#define TPU_OP_BAR          0x04u
#define TPU_OP_NOP          0x05u
#define TPU_OP_END          0x06u
#define TPU_OP_DMA          0x07u
// OP_DMA 描述符字段（64 B）：
//   w[0][7:0]=op，w[0][8]=dir（0 主机→L2，1 L2→主机）
//   w[1]=host_addr（64 B 对齐），w[2]=l2_byte_addr（64 B 对齐），w[3]=len_bytes（64 的倍数）
#define TPU_DMA_DESC_DIR_SHIFT 8u

// ---------------------------------------------------------------- 精度与 flags
// prec：0=int8 / 1=int4 / 2=三值 / 3=保留（RTL 报 DESC_FLAGS）
#define TPU_PREC_INT8       0u
#define TPU_PREC_INT4       1u
#define TPU_PREC_TERN       2u
// flags 位（与 V1 tpu_pkg F_ACC/F_RELU/F_ZP 对齐）
#define TPU_FLAG_ACC        (1u << 0)
#define TPU_FLAG_RELU       (1u << 3)
#define TPU_FLAG_ZP         (1u << 5)
#define TPU_FLAGS_V1_MASK   (TPU_FLAG_ACC | TPU_FLAG_RELU | TPU_FLAG_ZP)

// SQ 条目 op：0=指针模式（V1.5 唯一模式），1=inline（V1.6）
#define TPU_SQ_OP_PTR       0u

// ---------------------------------------------------------------- SQ 条目
// 32 B 布局（小端）：
//   +0x00 [7:0]=op [15:8]=flags [23:16]=qid
//   +0x04 desc_addr_lo
//   +0x08 desc_addr_hi（低 16 位有效）
//   +0x0C 描述符长度（64 或 128）
//   +0x10 cookie
//   +0x14 seq[23:0]
//   +0x18/+0x1C 保留
typedef struct {
  uint32_t w0;        // op | flags | qid
  uint32_t desc_lo;
  uint32_t desc_hi;
  uint32_t size;
  uint32_t cookie;
  uint32_t seq;
  uint32_t rsvd0;
  uint32_t rsvd1;
} tpu_sq_entry_t;

static inline void tpu_sq_init_ptr(tpu_sq_entry_t *e, uint64_t desc_addr,
                                   uint32_t size, uint32_t cookie,
                                   uint32_t seq, uint32_t qid) {
  e->w0       = ((qid & 0xFFu) << 16) | (0u << 8) | TPU_SQ_OP_PTR;
  e->desc_lo  = (uint32_t)(desc_addr & 0xFFFFFFFFu);
  e->desc_hi  = (uint32_t)((desc_addr >> 32) & 0xFFFFu);
  e->size     = size;
  e->cookie   = cookie;
  e->seq      = seq & 0xFFFFFFu;
  e->rsvd0    = 0;
  e->rsvd1    = 0;
}

// ---------------------------------------------------------------- CQ 条目
// 16 B 布局（小端）：
//   [31:0]   cookie
//   [39:32]  status
//   [71:40]  cycles
//   [95:72]  seq[23:0]
//   [103:96] qid[7:0]
//   [127:104] 保留
typedef struct {
  uint32_t w0;
  uint32_t w1;
  uint32_t w2;
  uint32_t w3;
} tpu_cq_entry_t;

static inline uint32_t tpu_cq_cookie(const tpu_cq_entry_t *e) { return e->w0; }
static inline uint32_t tpu_cq_status(const tpu_cq_entry_t *e) { return e->w1 & 0xFFu; }
static inline uint64_t tpu_cq_cycles(const tpu_cq_entry_t *e) {
  return (uint64_t)(e->w1 >> 8) | ((uint64_t)(e->w2 & 0xFFu) << 24);
}
static inline uint32_t tpu_cq_seq(const tpu_cq_entry_t *e) {
  return (e->w2 >> 8) & 0xFFFFFFu;
}
static inline uint32_t tpu_cq_qid(const tpu_cq_entry_t *e) { return e->w3 & 0xFFu; }

// ---------------------------------------------------------------- 描述符 V2
// 128 B：前 64 B 与 V1 兼容（每字一个字段），后 64 B 为 x0/x1/x2 扩展。
typedef struct {
  uint32_t w[TPU_DESC_MAX_BYTES / 4];
} tpu_desc_v2_t;

static inline void tpu_desc_v2_zero(tpu_desc_v2_t *d) {
  int i;
  for (i = 0; i < (int)(TPU_DESC_MAX_BYTES / 4); i++) d->w[i] = 0;
}

// w[0]=op | flags | sbuf | prec；w[1..3]=m/n/k；w[4..6]=A/B/C；
// w[7..9]=lda/ldb/ldc；w[16]=x0.tile_mask；w[17]=x1.fmt/group；w[18]=x2.sparse
static inline void tpu_desc_v2_gemm(tpu_desc_v2_t *d,
                                    uint32_t m, uint32_t n, uint32_t k,
                                    uint32_t a, uint32_t b, uint32_t c,
                                    uint32_t lda, uint32_t ldb, uint32_t ldc,
                                    uint32_t tile_mask) {
  tpu_desc_v2_zero(d);
  d->w[0]  = TPU_OP_GEMM;
  d->w[1]  = m;
  d->w[2]  = n;
  d->w[3]  = k;
  d->w[4]  = a;
  d->w[5]  = b;
  d->w[6]  = c;
  d->w[7]  = lda;
  d->w[8]  = ldb;
  d->w[9]  = ldc;
  d->w[16] = tile_mask;
}

// GEMM 扩展：显式 flags/prec/sbuf（sbuf[0] 对 COPY 表示 TMEM 源模式）。
static inline void tpu_desc_v2_gemm_ex(tpu_desc_v2_t *d,
                                       uint32_t m, uint32_t n, uint32_t k,
                                       uint32_t a, uint32_t b, uint32_t c,
                                       uint32_t lda, uint32_t ldb, uint32_t ldc,
                                       uint32_t flags, uint32_t prec,
                                       uint32_t sbuf, uint32_t tile_mask) {
  tpu_desc_v2_zero(d);
  d->w[0]  = TPU_OP_GEMM | ((flags & 0xFFu) << 8) |
             ((sbuf & 0x3u) << 16) | ((prec & 0x3u) << 20);
  d->w[1]  = m;
  d->w[2]  = n;
  d->w[3]  = k;
  d->w[4]  = a;
  d->w[5]  = b;
  d->w[6]  = c;
  d->w[7]  = lda;
  d->w[8]  = ldb;
  d->w[9]  = ldc;
  d->w[16] = tile_mask;
}

// 每个 64 元素 block 的紧凑字节数（与 V1 tpu_pkg.blk_bytes 一致）
static inline uint32_t tpu_prec_blk_bytes(uint32_t prec) {
  return (prec == TPU_PREC_INT8) ? 64u
       : (prec == TPU_PREC_INT4) ? 32u : 16u;
}

// 一行 K 个元素的紧凑字节数（按 64 元素 block 向上取整）
static inline uint32_t tpu_prec_row_bytes(uint32_t k, uint32_t prec) {
  return ((k + 63u) / 64u) * tpu_prec_blk_bytes(prec);
}

// 由张量形状生成 GEMM 描述符：行步长按紧凑布局，C 行步长按 TMEM 字（n*4 字节）。
// A 为权重 [N][K] 基址，B 为激活块号，C 为 TMEM 字地址。
static inline void tpu_desc_v2_gemm_shape(tpu_desc_v2_t *d,
                                          uint32_t m, uint32_t n, uint32_t k,
                                          uint32_t a, uint32_t b, uint32_t c,
                                          uint32_t prec, uint32_t flags,
                                          uint32_t tile_mask) {
  uint32_t row = tpu_prec_row_bytes(k, prec);
  tpu_desc_v2_gemm_ex(d, m, n, k, a, b, c, row, row, n * 4u,
                      flags, prec, 0u, tile_mask);
}

// COPY：tmem_src=1 表示 TMEM→DRAM，0 表示 DRAM→DRAM。
static inline void tpu_desc_v2_copy(tpu_desc_v2_t *d, uint32_t m,
                                    uint32_t a, uint32_t c,
                                    uint32_t lda, uint32_t ldb, uint32_t ldc,
                                    uint32_t tmem_src) {
  tpu_desc_v2_zero(d);
  d->w[0] = TPU_OP_COPY | ((tmem_src & 0x1u) << 16);
  d->w[1] = m;
  d->w[2] = 1u;    // COPY 不使用 N/K，但 cmd_proc 要求非零
  d->w[3] = 1u;
  d->w[4] = a;
  d->w[6] = c;
  d->w[7] = lda;
  d->w[8] = ldb;
  d->w[9] = ldc;
}

// QUANT：A 源、B 目标 ACT 块、C 目标行、lda 源行步长。
static inline void tpu_desc_v2_quant(tpu_desc_v2_t *d, uint32_t m,
                                     uint32_t a, uint32_t b, uint32_t c,
                                     uint32_t lda, uint32_t prec) {
  tpu_desc_v2_zero(d);
  d->w[0] = TPU_OP_QUANT | ((prec & 0x3u) << 20);
  d->w[1] = m;
  d->w[2] = 1u;    // QUANT 不使用 N/K，但 cmd_proc 要求非零
  d->w[3] = 1u;
  d->w[4] = a;
  d->w[5] = b;
  d->w[6] = c;
  d->w[7] = lda;
}

// NOP：仅用于链路/中断验证。
static inline void tpu_desc_v2_nop(tpu_desc_v2_t *d) {
  tpu_desc_v2_zero(d);
  d->w[0] = TPU_OP_NOP;
}

// OP_DMA：dir=0 主机→L2，dir=1 L2→主机；host/l2_bytes 须 64 B 对齐，len 为 64 倍数。
static inline void tpu_desc_v2_dma(tpu_desc_v2_t *d, uint32_t dir,
                                   uint32_t host_addr, uint32_t l2_bytes,
                                   uint32_t len_bytes) {
  tpu_desc_v2_zero(d);
  d->w[0] = TPU_OP_DMA | ((dir & 0x1u) << TPU_DMA_DESC_DIR_SHIFT);
  d->w[1] = host_addr;
  d->w[2] = l2_bytes;
  d->w[3] = len_bytes;
}

#ifdef __cplusplus
}
#endif

#endif // TPU_UAPI_H
