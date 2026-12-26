# RiscvTpu V1.5 / V2 新特性设计与实现进展

> 本文是 2026CIE「启煊Vdot」参赛材料的技术延伸篇。vdot 指令族解决的是「L1 向量层如何用一条指令完成一组点积」；RiscvTpu 解决的是「把这条数据通路继续向上做成 tile 级、可插卡的 TPU」。本文记录 V1.5（系统地基）与 V2（算力与数值）两个阶段的特性设计、RTL 落地、验证结果与已知局限。

| 项 | 值 |
|---|---|
| 文档版本 | v1.1，2026-12-26（新增第 8 章：系统集成、存储模型与综合收敛） |
| 适用范围 | RiscvTpu V1.5（A1–A29）、V2（WP2.3/2.4、WP4.3/4.4、WP5.1–5.4、WP6.1–6.4） |
| 代码位置 | `RiscvTpu/rtl/v15/`（17 个模块）、`RiscvTpu/rtl/v2/`（7 个模块） |
| 验证入口 | `scripts/lint.sh`、`scripts/v15_*.sh`、`scripts/v2_*.sh`、`tests/run_tpu_tests.py` |
| 数字口径 | Verilator 5.034 周期仿真；Yosys 0.52 通用综合（2 输入门计数 / 逻辑级数作代理）；2026-12-26 新增 Yosys 0.68 完整 tile 引擎综合 |
| 诚实性约定 | 未标「目标」的均为仿真实测值；「桩」「行为模型」「简化」表示尚未接真实 IP |

---

## 1. 背景：从 vdot 到 RiscvTpu

vdot 参赛成果在香山昆明湖 V2 的 VFEX0 上实现了三条无状态、3 级流水的向量点积指令：

| 指令 | 数值 | 单 uop 语义 | MAC/cycle |
|---|---|---|---:|
| `vdot.vv` | INT8 | 8 对乘加 + 归约 | 8 |
| `vdot4x2.vv` | INT4 打包 | 双结果、16 对乘加 | 16 |
| `vtdot.vv` | BitNet b1.58 三值 | 双结果、选择/取反/清零，零乘法器 | 16 |

单元回归 3047/3047、行覆盖 55/55、NEMU↔RTL 3032 用例 / 4551 结果字 0 mismatch、emu 实测 0.5075 cycle/点积（对标量 9.8×）。这是一条很强的「L1 向量层」基线，但它仍然是**核内 FU**：没有独立的命令队列、没有设备内存储层次、没有多 tile 并行，也无法作为一张卡插进主机。

RiscvTpu 因此把算力组织成三层计算塔：

```
L0  标量核（RISC-V）        —— 控制面：程序、描述符、CSR
L1  向量 + vdot 扩展        —— 8 / 16 / 16 MAC/cycle，复用 vdot FU
L2  tile 级 TPU（tpu_top）  —— 512 MAC/tile，整数精确 + fp32 epilogue
```

V1 已把 L2 做成可回归的 RTL：`tpu_pkg / tpu_top / tpu_mxu / tpu_act / tpu_tmem / tpu_quant / tpu_copy / tpu_csr` 八个模块，fp32 对拍 495,448 条 0 失败、tile 用例 41/41、设备级 difftest 28/28，单 tile 512 MAC @133 MHz ≈ 0.137 TOPS。V1 的定位是「SoC 内 MMIO 协处理器」，距离一张可用的加速卡还差四件事：

1. **主机接口**：没有 PCIe，只有 MMIO；
2. **数据搬运**：没有 DMA 引擎与多队列，命令靠单链描述符；
3. **片上存储**：没有 L2，权重/激活直连外部存储模型；
4. **算力与数值**：单 tile、512 MAC，只有 int8/int4/三值。

V1.5 与 V2 分别解决前三点与第四点。

---

## 2. 版本演进总览

### 2.1 能力矩阵

| 能力 | V1（已完成） | V1.5（本文件） | V2（本文件） | V3（规划） |
|---|---|---|---|---|
| 承载形态 | SoC MMIO 协处理器 | PCIe Gen4 x16 卡 | PCIe Gen4/5 卡 | Gen5 + SR-IOV |
| tile 数 | 1 | 1（NoC 预留） | 8–16（已落 4） | 8–16 多卡 |
| MAC/tile | 512 | 512 | 2048–4096（已落 1024） | 4096 |
| 主频 | 133 MHz | 250 MHz | 1.2–1.5 GHz | 1.5 GHz+ |
| int8 峰值 | 0.137 TOPS | 0.26 TOPS | 78.6–196 TOPS | 196 TOPS+ |
| 存储 | TMEM + ACT | + L2 4–8 MiB ECC | HBM2e 0.5–1 TB/s + L2 16–64 MiB | 同 V2 + 多卡 |
| 数值 | int8 / int4 / 三值 | 同 V1 | + int4 group + fp8 + bf16 | 同 V2 |
| 稀疏 | — | — | 2:4 结构化 | 2:4 |
| 命令模型 | 单链描述符 | SQ/CQ ×4 + doorbell | 多 tile 调度 + 多作业队列 | 静态时间表 |
| 软件栈 | 驱动 + 描述符生成器 | + 队列驱动 / 真卡后端 | + tile 库 + 图切分 | + MLIR/TVM 编译器 |

> 表中「已落」指 RTL 已实现并通过仿真；括号内为当前实现规模，非目标规模。峰值按 `tile 数 × MAC × 频率 × 2 ops` 计算。

### 2.2 各版本的可验收标准

| 版本 | 硬指标 | 验收方式 | 当前状态 |
|---|---|---|---|
| V1.5 | Gen4 x16（冒烟 x4）链路；SG-DMA ×4；512 MAC @250 MHz ≈ 0.26 TOPS；DMA/计算重叠 ≥80%；64 B 描述符 100% 兼容 | 端到端 GEMM；L5/L6 用例；PCIe/DMA 压测 | RTL 与桩级系统用例已通；真实 PHY/板卡未接 |
| V2 | 8–16 tile + NoC；单 tile 2048–4096 MAC；HBM2e 0.5–1 TB/s；int8 78.6–196 TOPS；int4 group；fp8/bf16；2:4 稀疏 | 多 tile 一致；典型 GEMM ≥ 标称 70%；roofline 复现 | 4 tile / 1024 MAC / 数字 HBM 接口已通；算力约为目标的 1/8 |

---

## 3. V1.5：系统地基

### 3.1 目标

把 V1 的 `tpu_top` 包成一张真正的 PCIe 卡，同时保持数据通路与描述符语义不变：

| 目标 | 量化 | 实现策略 |
|---|---|---|
| 主机接口 | PCIe Gen4 x16（可 x4 冒烟）、MSI-X | `tpu_pcie_ep` + `tpu_pcie_top` |
| 数据搬运 | SG-DMA ×4，读/写分离 | `tpu_dma_sched`（4×chan + arb + mem_if） |
| 命令模型 | 硬件多队列 SQ/CQ + doorbell | `tpu_cmd_proc` round-robin |
| 片上存储 | L2 SMEM 4–8 MiB，ECC，双缓冲 | `tpu_l2_smem` + `tpu_l2_window` |
| 重叠 | DMA 预取与计算重叠 ≥80% | 描述符级一深预取（`PREFETCH`） |
| 算力 | 512 MAC @250 MHz ≈ 0.26 TOPS | 复用 V1 数据通路，时钟目标提升 |
| 兼容 | 64 B 描述符、CSR 0x000–0x05C、`tpu_top` 端口不变 | `tpu_tile_adapter` 适配层 |

### 3.2 顶层架构

```
 Host (x86/ARM) ── PCIe Gen4 x16 ──┐
                                   ▼
 ┌───────────────────────────────────────────────────────────┐
 │ tpu_pcie_top                                              │
 │                                                           │
 │  ┌──────────┐   ┌──────────┐   ┌───────────────────────┐  │
 │  │ pcie_ep  │──▶│ axil_cfg │──▶│ csr (V1 + V1.5 扩展)   │  │
 │  │ EP+MSI-X │   │ BAR0 解码 │   └───────────┬───────────┘  │
 │  └────┬─────┘   └──────────┘               │              │
 │       │ AXI4                                │              │
 │  ┌────▼──────┐   ┌──────────────┐   ┌───────▼────────────┐ │
 │  │ dma_sched │◀─▶│  cmd_proc    │──▶│ tpu_top (V1 tile)  │ │
 │  │ 4 通道     │   │ SQ/CQ/FSM    │◀──│ MXU/ACT/TMEM/EPI   │ │
 │  └────┬──────┘   └──────┬───────┘   └───────┬────────────┘ │
 │       │                 │                   │              │
 │  ┌────▼─────────────────▼───────────────────▼────────────┐ │
 │  │              l2_smem (4 MiB, 4 bank, ECC)              │ │
 │  └──────────────────────────┬────────────────────────────┘ │
 │  ┌──────────────────────────▼────────────────────────────┐ │
 │  │            mem_if (AXI4 master, 512-bit)               │ │
 │  └───────────────────────────────────────────────────────┘ │
 └───────────────────────────────────────────────────────────┘
```

### 3.3 模块职责

| 模块 | 职责 | 来源 |
|---|---|---|
| `tpu_pcie_ep` | Type-0 配置空间、BAR0 尺寸探测、MSI-X 表 | 新增（仿真桩） |
| `tpu_axil_cfg` | AXI4-Lite → CSR 单拍总线，整字写、越界 SLVERR | 新增 |
| `tpu_v15_csr` | V1 CSR + V1.5 扩展（队列/中断/DMA/ECC/L2） | V1 扩展 |
| `tpu_cmd_proc` | SQ/CQ 多队列、描述符取指与校验、完成写回 | 新增 |
| `tpu_dma_chan` | 单通道 SG 读/写状态机 | 新增 |
| `tpu_dma_arb` | 4 路读请求轮询，读优先于写 | 新增 |
| `tpu_dma_sched` | 4×chan + arb + 1×mem_if，每通道绑定一个 L2 分区 | 新增 |
| `tpu_mem_if` | AXI4 512-bit 主口，读 outstanding = 4 | 新增 |
| `tpu_ecc_secded` | Hamming(38,32) + 总校验，单纠双检 | 新增 |
| `tpu_l2_smem` | 4 MiB、4 bank 行交错、逐字 ECC、分区 | 新增 |
| `tpu_l2_window` | DMA 行口 / tile 64 B 读 / 32-bit 读 / 掩码写合并 | 新增 |
| `tpu_tile_adapter` | 注入描述符、驱动 V1 `tpu_top`，端口语义不变 | 新增 |
| `tpu_top` | V1 tile 内核（MXU/ACT/TMEM/QUANT/COPY） | 原样复用 |

### 3.4 时钟、复位与地址映射

| 域 | 频率 | 用途 | 跨域 |
|---|---|---|---|
| `pcie_refclk` | 100 MHz | PCIe PHY/链路 | → `core_clk` 异步 FIFO |
| `core_clk` | 250 MHz（目标） | CSR、DMA、cmd、tile | 主域 |
| `mem_clk` | 533 MHz（DDR） | L2 / 外部存储接口 | `core_clk` ↔ `mem_clk` 异步 FIFO |
| `rst_n` | — | 硬复位 | 各域同步释放 |
| `soft_rst` | — | `CTRL.SOFT_RESET`，只清队列/计数器 | 保留 TMEM/L2 |

| 区域 | 示例地址 | 大小 | 访问 |
|---|---|---|---|
| BAR0：CSR | `0x4000_0000` | 4 KiB | MMIO 32-bit |
| BAR2：doorbell | `0x4000_1000` | 4 KiB | MMIO 写 |
| BAR4：队列寄存器 | `0x4000_2000` | 64 KiB | MMIO |
| 设备本地存储窗口 | `0x8000_0000` | 64 GiB | P2P DMA |
| 主机内存（DMA 目标） | 系统分配 | — | DMA 读写 |

### 3.5 CSR 扩展（BAR0）

V1 的 `0x000–0x05C` 全部保留，新增寄存器如下（节选，完整表见 `RiscvTpu/rtl/v15/tpu_v15_pkg.sv`）：

| 偏移 | 名称 | 属性 | 说明 |
|---|---|---|---|
| 0x02C | `OVERLAP_CYC` | RO | 预取 DMA 在飞且 tile 未完成的周期数 |
| 0x100 | `PCIE_CAP` | RO | 链路速率/宽度/max payload |
| 0x104 | `PCIE_CTRL` | RW | bus master、mem enable |
| 0x110 | `DMA_CAP` | RO | 队列数 / 最大 SG 段 / 地址位宽 |
| 0x120 | `DMA_CTRL` | RW | 读/写引擎使能、优先级、start 自清 |
| 0x124–0x12C | `DMA_SRC/DST/LEN` | RW | CSR 发起单次 DMA |
| 0x130+q×0x10 | `SQ_BASE/HEAD/TAIL/SIZE` | RW/RO | 每队列 4 个寄存器，写 TAIL 即 doorbell |
| 0x1B0+q×0x10 | `CQ_BASE/HEAD/TAIL/SIZE` | RW/RO | 完成队列 |
| 0x200 | `IRQ_CFG` | RW | MSI-X 使能、清中断、错误向量使能 |
| 0x204/0x208 | `IRQ_MASK` / `IRQ_STATUS` | RW/RO | 队列屏蔽、挂起状态 |
| 0x20C | `IRQ_VEC` | RO | 选中向量（错误优先，其次最小编号队列） |
| 0x220 | `ECC_STATUS` | RW1C | 可纠/不可纠计数，相对清零、饱和 |
| 0x230 | `L2_CTRL` | RO | 分区数；预取深度 V1.5 为 0 |
| 0x240 | `DESC_V2_CAP` | RO | bit0 = 支持 128 B 描述符 |

### 3.6 多队列与 doorbell

**SQ 条目（32 B）**

| 字 | 字段 | 说明 |
|---|---|---|
| 0 | `op[7:0]` / `flags[15:8]` / `qid[23:16]` | op：0 = 描述符指针，1 = 内联描述符 |
| 4 | `desc_addr_lo` | 描述符地址低 32 位 |
| 8 | `desc_addr_hi` | 描述符地址高 32 位 |
| 12 | `size` | 64 或 128 字节 |
| 16 | `cookie` | 软件完成标识 |
| 20 | `seq` | 序号 |
| 24 | `event_id` | 依赖事件，0 = 无 |
| 28 | 保留 | 必须 0 |

**CQ 条目（16 B）**

| 字 | 字段 | 说明 |
|---|---|---|
| 0 | `cookie` | 回传 SQ cookie |
| 4 | `status` | 0 = 成功，否则为 `ERROR_CODE` |
| 8 | `cycles_lo` | 该描述符 BUSY 周期 |
| 12 | `qid[7:0]` / `seq[31:8]` | 队列与序号 |

**提交流程**

1. 软件填 SQ 条目，`fence`，写 `SQ_TAIL[q]`（doorbell）；
2. `cmd_proc` 从 `SQ_HEAD[q]` 取条目，DMA 读描述符，解析并校验；
3. 描述符完成后写 CQ 条目、更新 `CQ_TAIL[q]`，按 `IRQ_MASK` 触发 MSI-X；
4. 软件读 CQ、回写 `CQ_HEAD[q]`；
5. `HEAD == TAIL` 表示队列空，与 V1 的 `DQ_HEAD/TAIL` 语义一致；
6. 4 条队列由 round-robin 仲裁，避免低编号队列长期独占（A10）。

### 3.7 DMA 子系统

- **通道化**：`tpu_dma_sched` 内含 4 个 `tpu_dma_chan`，每通道绑定一个 L2 分区（`qid = 通道号`），4 条队列可并发搬运。
- **突发**：AXI4 单突发最多 256 拍，超过自动拆分；读方向一次提交多个 AR 以隐藏延迟。
- **仲裁**：`tpu_dma_arb` 对 4 路读请求轮询，读优先于写；写突发一旦被接收即独占至 `wr_done`。
- **outstanding**：`tpu_mem_if` 读侧维护 4 个在途请求，R 通道按序返回并以 `rd_tag` 标识所属突发。
- **错误码**：AXI DECERR → `0x07`，SLVERR → `0x08`，非法长度 → `0x0D`，L2 越界 → `0x10`，地址非 64 B 对齐 → `0x06`。

### 3.8 L2 SMEM 与 ECC

| 项 | 实现 |
|---|---|
| 容量 | 65,536 行 × 64 B = 4 MiB（每队列 1 MiB） |
| 组织 | 4 bank，行号低位选 bank、高位为 bank 内行号 |
| 访问 | 64 B 行读写、32-bit 读、字节掩码写；tile 与后门经 64 KiB 窗口映射 |
| ECC | Hamming(38,32) + 总校验 = 39-bit 码字，单比特纠、双比特检 |
| 观测 | 可纠/不可纠计数，`ECC_STATUS` 相对清零 |
| 故障注入 | 后门按 qid/行/字/位注入，验证纠检能力 |

### 3.9 描述符级预取与计算/搬运重叠

`tpu_cmd_proc` 增加 `PREFETCH` 参数（默认 0，逐拍等价于原串行语义）。tile 操作进入 `C_WAIT` 后：

1. 若同队列下一条 SQ 存在且 CQ 至少 2 空位，预读该条描述符并独立校验；
2. 若其 `op == OP_DMA`，向 DMA 引擎发起预取，并在 tile 计算期间并发执行；
3. 完成阶段按「先当前、后预取」顺序写两条 CQ，`SQ_HEAD` 与 `ICOUNT` 各前进 2；
4. 预取错误只记入第二条 status，不影响当前描述符；
5. `CS_OVERLAP_CYC` 统计「预取 DMA 在飞且 tile 未完成」的周期数。

`tb_overlap` 用例（长 GEMM 后接同队列 `OP_DMA`）验证：`ICOUNT = 2`、`SQ_HEAD = 2`、两条 CQ 按序成功、`CS_OVERLAP_CYC = 11 > 0`、DMA 数据经 L2 后门核对全对。

> 说明：这是**机制级**验证，证明重叠真实发生；「系统级重叠率 ≥80%」是 V1.5 的验收目标，需要在真实主机 + 板卡的长负载下统计，当前尚未测得该百分比。

### 3.10 PCIe EP 与 MSI-X

- **配置空间**：最小 Type-0，覆盖 VID/DID、CLASS/REV、HEADER、BAR0（写全 1 回读 `0xFFFFF000`）、SUBSYS、`CAP_PTR = 0x40`、MSI-X 能力（表大小 5、表偏移 0x50、PBA 偏移 0xA0）。
- **MSI-X**：5 个向量 = 4 条队列 + 1 个错误向量；逐向量地址/数据/屏蔽位可读写。
- **触发条件**：`msix_valid = irq && irq_valid && 能力使能 && !全局掩码 && !向量掩码`。
- **向量选择**：`IRQ_VEC` 错误优先，其次最小编号队列。

> 诚实边界：该 EP 是**可仿真的数字桩**，用于打通「配置枚举 → BAR0 → 队列 → 中断」链路；尚未接厂商 Gen4 PHY/GT 硬核，也未做链路训练与电气一致性。

### 3.11 主机软件栈

| 组件 | 文件 | 职责 |
|---|---|---|
| 内核驱动 | `drv/kernel/tpu_pci.c`、`tpu_kdrv_uapi.h` | probe/remove、BAR0 映射、32-bit 一致性 DMA、MSI-X、`/dev/tpuN` ioctl/mmap |
| 用户态后端 | `drv/tpu_backend_pcie.c` | 把 BAR0 + DMA 区封装为 `tpu_lib` 后端 |
| 通用库 | `drv/tpu_lib.{h,c}` | open/queue_setup/submit/poll/wait/irq/error/telemetry |
| 描述符生成器 | `drv/tpu_uapi.h` | GEMM/COPY/QUANT/NOP/DMA 生成器、形状推导、128 B 扩展块 |
| 自检 | `tpu_pcie_selftest.c`、`scripts/kdrv_test.sh` | UAPI 偏移编译期校验；无卡时诚实 SKIP |

### 3.12 V1.5 实现进展（A1–A29）

| 编号 | 特性 | 关键实现 | 验证 |
|---|---|---|---|
| A1–A4 | 冒烟链路 | SQ → 描述符 → tile → CQ → 中断 | `v15_smoke.sh` PASS |
| A5 | 驱动骨架 | `tpu_lib` + 仿真后端 + `tb_drv` | `drv_test.sh` PASS |
| A6 | 真实 tile 适配 | `tpu_tile_adapter` 注入描述符、关闭 V1 内部链 | COPY/NOP/越界错误 PASS |
| A7 | GEMM 数值通路 | ACT/权重/scale 预装载，2×2×64 int8 | TMEM 4 字 = 64.0，逐位一致 |
| A8 | 多队列驱动 | 每队列独立影子指针，并发提交 | 完成序/qid/IRQ 屏蔽 PASS |
| A9 | 单一真实顶层 | 删除 stub tile/顶层 | 全回归无回退 |
| A10 | 队列公平调度 | round-robin 仲裁 | 抗饿死用例 PASS |
| A11 | BAR0 AXI4-Lite | `tpu_axil_cfg`，整字写、越界 SLVERR | `v15_axil_test.sh` PASS |
| A12 | BAR0 驱动真实 tile | `tpu_v15_axil_tile_top` | 端到端 NOP/错误 PASS |
| A13 | SECDED ECC | 39-bit 码字，单纠双检 | 2,496 单错 + 1,280 双错 PASS |
| A14 | L2 SMEM | qid 分区、64 B 行、逐字 ECC | 分区/ECC/越界 PASS |
| A15 | DMA 首版 | AXI4 单 beat 双向搬运 | `v15_dma_test.sh` PASS |
| A16 | DMA 突发 | 最多 256 拍，自动拆分 | 300 行跨突发 PASS |
| A17 | L2 接入 tile | L2 作 tile DRAM 后端 | `v15_l2_tile_test.sh` PASS |
| A18 | DMA 寄存器化 | CSR 发起、错误码落地 | CSR-DMA + 错误 PASS |
| A19 | `OP_DMA` 描述符 | 经 SQ 提交主机↔L2 搬运 | 双向 + 错误路径 PASS |
| A20 | 中断向量化 | 4 队列 + 1 错误向量 | `IRQ_STATUS/IRQ_VEC` PASS |
| A21 | PCIe EP + 顶层 | Type-0 + MSI-X 5 向量 + `tpu_pcie_top` | `v15_pcie_test.sh` PASS |
| A22 | 描述符生成器 | GEMM/COPY/QUANT/NOP/DMA + `tpu_submit_desc_q` | `v15_desc_test.sh` PASS |
| A23 | L5 系统级用例 | 配置枚举 → 4 队列 → MSI-X → DMA/COPY → 清错 → SLVERR | `v15_system_test.sh` PASS |
| A24 | L2 扩容/多 bank | 4 MiB、4 bank 交错、窗口 1 MiB | L2/ECC/DMA/tile/系统 PASS |
| A25 | `mem_if` AXI4 主口 | 512-bit、读 outstanding = 4 | `v15_mem_if_test.sh` PASS |
| A26 | SG-DMA ×4 | `dma_chan/arb/sched`，按 qid 路由 | `v15_dma4_test.sh` PASS |
| A27 | 描述符级预取 | `PREFETCH` + `CS_OVERLAP_CYC` | `v15_overlap_test.sh` PASS |
| A28 | 内核驱动/真卡后端 | PCIe probe、BAR0、MSI-X、DMA | `kdrv_test.sh`（无卡 SKIP） |
| A29 | 寄存器收尾 | `ECC_STATUS`、`L2_CTRL`、遥测 | 寄存器用例 PASS |

### 3.13 V1.5 验证结论与差距

- **已通**：14 个 V1.5 专项脚本全部 PASS；V1 回归 41/41 与 difftest 28/28 无回退；`lint.sh` 全部目标零告警。
- **已通（桩级）**：PCIe 配置空间、BAR0、MSI-X、4 队列、DMA、ECC、L2、系统级用例。
- **未做/未测**：真实 PCIe PHY 与链路训练；板卡与主机驱动实测；系统级重叠率百分比；250 MHz 时序签核。
- **结论**：V1.5 的「系统外壳」在 RTL/仿真层面闭环，可从「SoC 协处理器」升级为「可插卡设备」的数字原型；产品化仍依赖 PHY、板卡与时序收敛。

---

## 4. V2：算力与数值

### 4.1 量化目标

| 维度 | V1.5 | V2 目标 | 依据 |
|---|---|---|---|
| tile 数 | 1 | 8–16 | 算力扩展粒度 |
| 单 tile MAC | 512 | 2048–4096 | 阵列规模 |
| 主频 | 250 MHz | 1.2–1.5 GHz | 先进工艺 |
| int8 峰值 | 0.26 TOPS | 78.6–196 TOPS | tile × MAC × f × 2 |
| int4 | — | ≈2× int8 | 位宽减半 |
| fp8 | — | ≈int8 | E4M3/E5M2 |
| HBM 带宽 | — | 0.5–1 TB/s | HBM2e |
| 片上 L2 | 4–8 MiB | 16–64 MiB | 多 tile 共享 |
| 稀疏 | — | 2:4 | 权重稀疏 2× 有效吞吐 |

### 4.2 总体架构

```
 Host ── PCIe Gen4/5 x16 ──┐
                           ▼
 ┌────────────────────────────────────────────────────────────┐
 │ tpu_v2_top                                                 │
 │  pcie_ep → axil_cfg → csr（V1.5 + 调度寄存器）              │
 │  dma（8 队列） ↔ cmd_proc → tile_scheduler                 │
 │                                    │ work item / tile_mask │
 │  ┌─────────────────────────────────▼─────────────────────┐ │
 │  │ NoC（简化星型，4 槽位虚通道，64 B flit）               │ │
 │  │   tile0  tile1  tile2  tile3  + 共享 L2（1 MiB）       │ │
 │  └─────────────────────────────────┬─────────────────────┘ │
 │  ┌─────────────────────────────────▼─────────────────────┐ │
 │  │ L2 分片（每 tile 私有 1 MiB） / l2_cache（4 分区）      │ │
 │  └─────────────────────────────────┬─────────────────────┘ │
 │  ┌─────────────────────────────────▼─────────────────────┐ │
 │  │ tpu_hbm2e（4 通道 / 64 B flit / 256 B 交织 / 读优先）  │ │
 │  └───────────────────────────────────────────────────────┘ │
 └────────────────────────────────────────────────────────────┘
```

### 4.3 多 tile 阵列骨架（WP5.1）

| 项 | 实现 |
|---|---|
| tile 数 | 4（`TPU_V2_TILE_NUM` 参数，改参数可扩到 8/16） |
| 存储 | 每 tile 私有 1 MiB L2 分片（合计 4 MiB）+ 顶层 1 MiB 共享 L2 |
| 命令 | 命令邮箱 CSR `0x400–0x41C`，逐 tile 启动 |
| 状态 | `0x300 TILE_NUM`、`0x304 TILE_STATUS`、`0x310 TILE_PERF`、`0x320 NOC_STATUS` |
| 已验证 | 4 tile 锁步 GEMM 位精确、跨分片写隔离、单 tile 错误隔离（`E_DESC_RANGE` 不扩散）、`TILE_PERF` MAC 计数 |

### 4.4 tile 阵列参数化（WP2.4）

- `tpu_v2_top` 增加编译期参数 `TILE_M/TILE_N`，默认 64×64；`-GTILE_M=32` 即 32×64 入门配置。
- 参数透传到 `tpu_v2_sched` 作为 work item 切分粒度；`CS2_TILE_SHAPE(0x308)` 回报实际维度。
- 修复 `TILE_NUM=1` 单 tile 构建（`bd_tile` 位宽、共享节点号、VERSION 字段按参数派生）。
- 验证：`v2_tile_param_test.sh` 以 L4/S4/L1/S1 四种配置各构建一次并跑 GEMM(64×128×64)，TMEM 与同一软件参考逐位一致。
- **局限**：`TILE_M/TILE_N` 目前只影响 work item 切分与 ACT 行容量；物理并行仍是 8 行 lane × 64 深，尚未实现真正的 M×N systolic PE 阵列。

### 4.5 WPB=2：每周期 2 个权重块（WP2.3）

| 项 | 实现 |
|---|---|
| 参数 | `tpu_pkg.sv` 中 `WPB` 由 1 改为 2 |
| 读口 | 双权重读口 + `tpu_act` 第二 ACT 读口 + L2/仿真第二读口 |
| 数据通路 | `i8_block` 把相邻两个 64 B 块合并到一拍：块内 4 组精确整数、块间整数精确和 |
| 峰值 | 8 列 × 128 元素 = **1024 MAC/cycle/tile** |
| epilogue | 拆为独立进程，每拍写回一个输出并与 MAC 并行；主状态机用 `push_pulse/o_valid` 握手 |
| 数值契约 | 与 V1 逐位一致（整数精确 + fp32 顺序累加） |
| 实测 | 64×8×2048 int8：1,048,576 MAC / 1,053 cycles = **97.25%** |
| 适用 | `prec=0/3` 且 `group=0` 且非稀疏；int4/三值/group/2:4 仍走单块路径 |

> 口径说明：WP2.3 首次落地时门禁用例为 1,050 cycles（97.52%）；P0-2 把 epilogue 改为 5 级流水 + 双 bank 快照后，全量基线为 1,053 cycles（97.25%），差异来自流水收尾 3 拍。两个数字都来自同一 `E_UTIL` 计数器，不是不同算法。

### 4.6 简化 NoC（WP5.2）

| 项 | 实现 |
|---|---|
| 拓扑 | 星型共享介质（非 4×4 mesh） |
| 节点 | 0–3 = tile 私有 L2；4 = 共享 L2（1 MiB） |
| 传输 | 64 B flit，每 flit 2 拍；4 槽位虚通道（各 1 行缓冲），轮转仲裁 |
| 命令 | CSR `0x420–0x434` 显式 flit 搬运命令 |
| 校验 | 节点/行越界、非 64 B 对齐、槽位忙重复启动 → `NOC_ERR`，不搬数据 |
| 验证 | `v2_noc_test.sh`：跨节点搬运、并发仲裁、非法参数全 PASS |

**局限**：无 credit 流控、无 REQ/RSP 分 VC；搬运不在 tile 引擎的零延迟读通路内；跨槽位不保证全局顺序（同址依赖交给事件/barrier）。

### 4.7 tile 调度器、同步与多作业队列（WP5.3/5.4）

| 能力 | 实现 |
|---|---|
| 切分 | 单作业按 `TILE_M×TILE_N`（默认 64×64）切 work item，M/N 向上取整 |
| 派发 | 从上次位置轮转派发到空闲 tile，无饥饿 |
| 事件 | 64-bit 位图；作业 `w14[7:0]` 等待、`w14[15:8]` 置位，0x00/0xFF 表示无 |
| 屏障 | `OP_BAR` 在全 tile 空闲且事件满足后到达并置位 |
| 多作业队列 | 深度 4：`CS2_SCH_PUSH(0x460)` 快照 16 字邮箱入队，空闲时顺序出队；`CS2_SCH_QSTAT(0x45C)` 回报 count/full_err/depth/jobs_done/busy |
| 跨 cluster barrier | `CS2_SYNC_CFG/ARR/STAT/REL(0x464/468/46C/470)`：按 tile mask 到齐即 satisfied 并置事件，可把 tile 划分为多个逻辑 cluster |
| 错误 | 忙时直提 `E_SCH_BUSY`、非法 op `E_SCH_OP`、M>单 tile ACT 容量 `E_SCH_ACT` |
| 验证 | `v2_sched_test.sh`、`v2_sync_test.sh`：队列顺序执行、满队列 `full_err`、两个逻辑簇各自同步全 PASS |

**局限**：多作业队列为串行顺序执行（非并发多作业/多流）；同步是设备内硬件 barrier，不含主机内存一致性；事件号 1–63。

### 4.8 存储：HBM2e 接口与 L2 缓存

**HBM2e 简化接口（WP4.3）**

| 项 | 实现 |
|---|---|
| 通道 | 4 通道，64 B flit |
| 地址 | `line = addr[19:10]`，`ch = addr[9:8]`（256 B 交织粒度） |
| 队列 | 每通道独立读/写队列（深度 QD），读优先 |
| 仲裁 | 读返回与写数据两条外部端口在 4 通道间轮转；通道内串行 |
| 统计 | `rd_bytes`、`wr_bytes`、每通道请求数 `ch_req` |
| 验证 | `v2_hbm_test.sh`：交织计数、单行/4-flit 回环、带宽口径、队列满反压、读优先全 PASS |

**L2 缓存层（WP4.4）**

| 项 | 实现 |
|---|---|
| 组织 | 4 分区直接映射 16 KiB；`part=addr[7:6]`、`set=addr[13:8]`、`tag=addr[31:14]`、行 64 B |
| 写策略 | 写回带 dirty；冲突淘汰/`flush` 时按旧 tag 写回后备行并失效 |
| 预取 | `pf_mode`：0 关 / 1 顺序 +64 B / 2 步长 +`pf_stride`；深度 1–4，只填空闲行 |
| 统计 | `hit/miss/wb/pf` 与每分区 `part_acc` |
| 验证 | `v2_l2_cache_test.sh`：分区映射、冷/热访问、dirty 淘汰写回、flush 回读、顺序/步长预取全 PASS |

**共同局限**：HBM 无 refresh/时序参数/ECC/跨通道重排（属控制器 IP）；L2 为直接映射（非 16 slice 8-way），行 64 B（目标 128 B），预取不淘汰不合并，设备侧无多核 coherence（由主机 `cbo` 维护）。

**路径 A：周期精准 DFI PHY（补充实现）**

在上述数字接口之外，新增 `rtl/integ/tpu_hbm_dfi_ctrl.sv`（DFI 5.0 子集控制器前端）、`tpu_hbm_dfi_phy_cycle.sv`（FAMSE 风格周期 PHY）与 `tpu_hbm_dfi_cycle_top.sv`（同构替换顶层）；`sim/integ/hbm_perf_backend.h` 提供带宽/行命中/命令密度采样。参数为 `T_RCD=3 / T_CL=4 / T_RP=3 / T_RFC=8 / T_REFI=64`，每通道 16 bank 行缓冲，整数倍 `R` 近似频率倒挂。`scripts/integ_phy_test.sh` 三套仿真（TLP 桥 / DFI 功能级 / DFI 周期级）全部 PASS；样例 `cycles=467, rd/wr=1472B, act=46, ref=28, row_hit=95.8%`，仅作自检口径。仍**不含** DFI 全握手、真实 CDC、`tRAS/tFAW/tRRD` 硬约束与训练序列，故不用于时序签核。

### 4.9 数值扩展（WP6.1–6.4）

| 格式 | 使能方式 | 数据组织 | 累加策略 | 用例 |
|---|---|---|---|---|
| int4 group | `prec=1`，`w0[23:22]` = 00 关 / 01 G32 / 10 G64 / 11 G128 | 组尺度每列 `ceil(K/G)` 个连续 fp32 | 组内精确整数点积 → 乘组尺度 → 组间 fp32 累加 | 10 |
| fp8 E4M3/E5M2 | `prec=3`，`w0[23:22]` = 00 E4M3 / 01 E5M2 | 1 B/元素，64 B/块 | 全局元素升序、逐元素 fp32 顺序累加 | 10 |
| bf16 | `prec=3` + `fmt=10` | 2 B/元素，32 元素（64 B）/块 | 与 fp8 共用 `acc_f32`，逐元素 fp32 顺序累加 | 8 |
| 2:4 稀疏 | `w0[24]=1`（仅 int8） | 32 B 压缩数据（16 组×2 非零）+ 8 B 元数据（16×4-bit 掩码） | 展开为稠密 64 元块，复用精确整数通路 | 7 |

**关键设计点**

- **int4 group**：`w0[23:22]` 仅 `prec=1` 允许非零，否则报 `E_DESC_FLAGS`；组升序、组内精确、组间 fp32，末块/末组按有效区间，padding 组跳过；ACT 侧仍为纯 int8，不计 per-group `da`。
- **fp8**：输入 1 B/元素、64 B/块；行尺度沿用 int8 布局（`Sw` + 每块 1 B，忽略 `dw/da`）；epilogue 为 `y = f_mul(f_mul(acc, Sw), Sa)`，不再乘 2^-W；E4M3/E5M2 的 NaN/inf 位型未在测试中生成。
- **bf16**：解码 `f_bf16tof32 = {b, 16'b0}` 精确；`cfg_kb = ceil(k/32)`，末块按 `k - kb_i×32`；`d_k ≤ ACT_BLOCKS×32 = 1024`；不生成 NaN/inf/次正规（避免与 `f_mul` 的 FTZ 口径分歧）。
- **2:4 稀疏**：每 4 元必含 2 非零，剪枝位补 0；RTL 用 `sparse_w8` 按元数据展开后复用现有精确整数点积与尺度通路，数值与稠密 int8 逐位一致；元数据合法性由软件契约保证（动态校验留待后续）；与 int4/fp8 叠加待后续。

### 4.10 V2 实现—验证矩阵

| WP | 特性 | 主要代码 | 验证脚本 | 结论 |
|---|---|---|---|---|
| 5.1 | 4 tile 骨架 | `tpu_v2_pkg/tile/top.sv` | `v2_multitile_test.sh` | PASS |
| 5.2 | NoC + 共享 L2 | `tpu_v2_noc.sv` | `v2_noc_test.sh` | PASS |
| 5.3 | 调度器/事件/barrier | `tpu_v2_sched.sv` | `v2_sched_test.sh` | PASS |
| 5.4 | 多作业队列 + 跨 cluster 同步 | `tpu_v2_top.sv` | `v2_sync_test.sh` | PASS |
| 2.3 | WPB=2 / 1024 MAC | `tpu_pkg.sv`、`tpu_mxu.sv`、`tpu_act.sv` | `run_tpu_tests.py`（9 例） | PASS，97.25% |
| 2.4 | TILE_M/N 参数化 | `tpu_v2_pkg/top/sched.sv` | `v2_tile_param_test.sh` | PASS |
| 4.3 | HBM2e 接口 | `tpu_hbm2e.sv` | `v2_hbm_test.sh` | PASS |
| 4.4 | L2 缓存 | `tpu_l2_cache.sv` | `v2_l2_cache_test.sh` | PASS |
| 6.1 | int4 group | `tpu_mxu.sv`、`tpu_top.sv` | `run_tpu_tests.py`（10 例） | PASS |
| 6.2 | fp8 | `tpu_pkg/mxu/top.sv` | `run_tpu_tests.py`（10 例） | PASS |
| 6.3 | bf16 | `tpu_pkg/mxu/top.sv` | `run_tpu_tests.py`（8 例） | PASS |
| 6.4 | 2:4 稀疏 | `tpu_mxu.sv`、`tpu_top.sv` | `run_tpu_tests.py`（7 例） | PASS |

### 4.11 V2 已达与未达

**已达（仿真级）**

- 多 tile 并发、位精确一致、错误隔离；
- 调度器切分/轮转/事件/屏障、多作业队列（深度 4）、跨 cluster barrier；
- 数字 HBM2e 接口、L2 缓存（分区/写回/预取）；
- 四种新数值：int4 group、fp8、bf16、2:4 稀疏，均与软件参考逐位对拍。

**未达（相对 V2 目标）**

- tile 数 4 vs 8–16；单 tile 1024 vs 2048–4096 MAC；
- 物理阵列仍为 8 lane × 64 深，非 M×N systolic；
- HBM/L2 为行为模型/简化实现，未接真实控制器 IP；
- 主频与面积未做签核级 STA；峰值算力约为目标的 1/8。

---

## 5. 性能、面积与时序收敛

> 方法：Verilator 5.034 实测周期（`RD_LATENCY=0`，存储组合读）；Yosys 0.52 通用综合（无标准单元库），以 2 输入门计数作面积代理、`ltp` 逻辑级数作深度代理。**不是签核级 STA/面积**，用于相对比较与瓶颈定位。

### 5.1 端到端性能（M=64, N=8）

| 用例 | MAC | cycles | 名义峰值 | 实测 MAC/cyc | 利用率 |
|---|---:|---:|---:|---:|---:|
| int8 K=2048 | 1,048,576 | 1,053 | 1024 | 995.8 | **97.25%** |
| fp8 E4M3 K=2048 | 1,048,576 | 1,053 | 1024 | 995.8 | **97.25%** |
| bf16 K=1024 | 524,288 | 1,053 | 512 | 497.9 | **97.25%**（折算） |
| int4 / 三值 / 2:4 稀疏 K=2048 | 1,048,576 | 4,189 | 512 | 250.3 | 48.9% |
| int4 G32 K=2048 | 1,048,576 | 16,469 | 512 | 63.7 | 12.4% |

> 若统一按 `E_UTIL` 的 1024 分母口径：int4/三值/稀疏 24.44%、group 6.22%、bf16 48.62%。bf16 每块仅 32 元素，其真实峰值为 512，折算后仍为 97.25%。

### 5.2 K 依赖与 epilogue 收敛

| K | cycles | 利用率 |
|---:|---:|---:|
| 512 | 530 | 48.3% |
| 1024 | 541 | 94.6% |
| 2048 | 1,053 | 97.25% |

P0-2 之前分别为 39.2%（653）、77.9%（657）、97.5%（1,050）。ping-pong 双 bank 让主状态机在「本作业元素发射完」即可推进，去掉每作业 2–3 拍的排空握手，中/小 K 提升 21–23%。

小 K 仍由写口封顶：epilogue 每 `(col, jg)` 写 8 字，整层 `M×N = 512` 字，1 字/cycle 至少 512 cycle；K=512 的 530 cycle 已接近理论下限。要突破需写口 2–4 字/cycle。

### 5.3 面积（2 输入门代理）

| 单元 | 改前 | 改后（P0-1） | 说明 |
|---|---:|---:|---|
| int8 WPB2 单列 | 145,241 | **86,360** | −40.5%；×8 列 1.16M → 0.69M |
| int4/三值单块单列 | 72,127 | **47,105** | −34.7%；×8 列 0.58M → 0.38M |
| fp8 WPB2 单列 | ≈392k | ≈392k | ×8 = 3.14M |
| bf16 WPB2 单列 | ≈212k | ≈212k | ×8 = 1.70M |
| epilogue（共享） | 12,974 | 12,974 | P0-2 仅按级加寄存器 |
| 寄存器 | ≈4.0 kbit | **≈5.7 kbit** | 双 bank 快照 +1.35 kbit、4 级流水 +0.32 kbit |

- 全精度并行例化合计：改前 ≈7.8M → 改后 **≈6.7–6.9M** 2 输入门/tile（≈4.0–5.5M GE）。
- int8-only 构建：改前 ≈1.2M → 改后 **≈0.72M**/tile。
- 每 MAC 面积约 700 门/MAC/cycle，典型脉动阵列 200–400，仍有 2–3× 优化空间。
- P0-1 消除了 int8 单列中误推的 8 个 64×64 乘法器（`(64'sd1 <<< sh) * gs`）。
- SRAM（不计入门数）：ACT 128 KiB + TMEM 64 KiB + 私有 L2 1 MiB ≈ 1.19 MiB/tile。

### 5.4 时序（`ltp` 逻辑级数）

| 路径 | 改前 | 改后 | 结论 |
|---|---:|---:|---|
| int8 单列 | 228（175 MHz） | **161**（249 MHz） | 需 3–5 级流水 |
| 单块 int4/三值 | 215（186 MHz） | **171**（234 MHz） | 需 3–5 级 |
| epilogue | 359（111 MHz） | **149**（267 MHz@16nm） | 4 级寄存器 + 组合输出，关键级为 `f_add` |
| 基元 `f_mul` / `f_add` / `i2f48` | 58 / 149 / 92 | 同左 | `f_add` 归一化是主深度来源 |

### 5.5 与 V2 目标的差距

| 指标 | 当前（4 tile @1.2 GHz） | V2 目标 | 差距来源 |
|---|---:|---:|---|
| int8 峰值 | ≈9.6 TOPS | 78.6–196 TOPS | 4→16 tile、1024→2048 MAC，约 8× |
| bf16 峰值 | ≈4.8 TOPS | — | 每块 32 元素 |
| int4/三值/稀疏 | ≈2.4 TOPS | ≈2× int8 | 单块路径未配对 |
| group | ≈0.6 TOPS | — | 组间串行 fp32 累加 |
| 算术强度 | 8 MAC/B | — | 权重不复用；W_buf 命中可升至 ≈64 MAC/B |

- HBM 1 TB/s 下，8 MAC/B → ≈16 TOPS；若 W_buf 使权重只读一次升至 ≈64 MAC/B → ≈128 TOPS。
- 97.5% 的利用率依赖 `RD_LATENCY=0`；接入 L2/NoC 后若无预取会下降。
- 2:4 稀疏当前「展开后仍乘零」，只有带宽收益、无算力收益。

**下一步（P0-3 / P0-4，待架构决策）**

- **P0-3**：fp8/bf16 改为 II=1 流水 FP MAC 链。受「逐元素顺序位精确」约束，`f_add` 流水延迟 L>1 时单链吞吐降为 1/L；需在「放宽等价顺序树形规约」与「接受吞吐下降」之间取舍。
- **P0-4**：int8 累加 3 级流水（乘法求和/移位/64-bit 累加），需让 `push_job` 与 per-job 元数据随流水携带；否则作业边界气泡会使 K=2048 跌至 ≈89%。

---

## 6. 可复现验证

### 6.1 回归门禁

| 门禁 | 结果 |
|---|---|
| 数值/端点对拍 `tests/run_tpu_tests.py` | **87/87 PASS** |
| Verilator 严格 lint `scripts/lint.sh` | **37 个目标零告警**（含开源集成层） |
| V1 tile 回归 `scripts/regress.sh` | 41/41 |
| V1 fp32 对拍 | 495,448 checks / 0 failures |
| 设备级 difftest `scripts/difftest.sh` | 28/28 |
| V1.5 专项脚本 | 14/14 PASS |
| V2 专项脚本 | 7/7 PASS |

### 6.2 复现命令

```bash
cd RiscvTpu

# 全量数值 + 端点回归（含 int8/int4/三值/group/fp8/bf16/稀疏/WPB2）
python3 tests/run_tpu_tests.py

# 严格 lint
scripts/lint.sh

# V1 基线
scripts/regress.sh
scripts/difftest.sh

# V1.5：从冒烟到系统级
scripts/v15_smoke.sh
scripts/v15_tile_test.sh
scripts/v15_axil_test.sh
scripts/v15_l2_test.sh
scripts/v15_dma4_test.sh
scripts/v15_overlap_test.sh
scripts/v15_pcie_test.sh
scripts/v15_system_test.sh

# V2：多 tile / NoC / 调度 / 存储 / 数值
scripts/v2_multitile_test.sh
scripts/v2_noc_test.sh
scripts/v2_sched_test.sh
scripts/v2_sync_test.sh
scripts/v2_tile_param_test.sh
scripts/v2_hbm_test.sh
scripts/v2_l2_cache_test.sh
```

### 6.3 用例构成

| 类别 | 用例数 | 参考模型 |
|---|---:|---|
| int8 / int4 / 三值基础 | 由 V1 回归覆盖 | `tests/ref_tpu.py` |
| WPB2 | 9 | `ref_tpu.py` + `E_UTIL` 门限 |
| int4 group | 10 | `gemm_group_tile` |
| fp8 | 10 | `gemm_fp8_tile` |
| bf16 | 8 | `gemm_bf16_tile` |
| 2:4 稀疏 | 7 | `make_sparse_int8` / `pack_sparse_row_int8` |
| 错误路径 | 含于上述类别 | `E_DESC_FLAGS` 等 |
| 合计 | **87** | 逐位一致 |

---

## 7. 后续路线与结论

### 7.1 V3 展望

| 方向 | 内容 |
|---|---|
| 编译器 | MLIR/TVM 接入，图切分到 tile 描述符 |
| 算子库 | GEMM/Conv/Attention/LayerNorm/Softmax |
| 多卡 | collective、all-reduce 线性度 ≥0.8 |
| 产品化 | SR-IOV、Gen5、ResNet-50 与 Llama-7B decode 跑通 |

### 7.2 结论

1. **vdot → RiscvTpu 的路径是连续的**：L1 的三条 vdot 指令（8/16/16 MAC/cycle）直接成为 L2 tile 的数值基元，不需要发明私有指令集。
2. **V1.5 把「核内 FU」变成「可插卡设备」**：多队列、SG-DMA ×4、4 MiB ECC L2、MSI-X、描述符级重叠、内核驱动与真卡后端，均在 RTL/仿真层闭环；真实 PHY/板卡与时序签核是剩余工程项。
3. **V2 把「单 tile」变成「多 tile + 多数值」**：4 tile/NoC/调度/同步、HBM2e 数字接口、L2 缓存、int4 group/fp8/bf16/2:4 稀疏全部落地并与软件参考逐位对拍；峰值算力仍约为目标的 1/8，瓶颈明确在阵列规模、权重复用与物理 PE 阵列。
4. **性能已收敛到可用区间**：int8/fp8 K=2048 利用率 97.25%，K=1024 94.6%，K=512 受写口限制 48.3%；面积经 P0-1 下降 34–40%，时序关键路径从 228 级降到 161 级。
5. **所有数字可复现**：87/87 对拍、37 目标 lint 零告警、V1 41/41 与 difftest 28/28、V1.5 14 个与 V2 7 个专项脚本、开源集成 3 套仿真全部 PASS。
6. **开源 HBM 验证补上周期维度（路径 A）**：`tpu_hbm_dfi_phy_cycle` 以行缓冲、`T_RCD/T_CL/T_RP/T_RFC/T_REFI` 与整数倍频率倒挂，给出周期趋势；`tpu_hbm_dfi_cycle_top` 保持与 `tpu_hbm_dfi_top` 同构端口，替换只改例化名。该模型是性能趋势评估器，不是时序签核工具，也不改变 HBM 带宽/TOPS 结论。

---

## 8. 系统集成、存储模型与综合收敛（2026-12-23~26）

本章补充 V1/V1.5/V2 在 2026-12-23 之后的新进展：TPU 设备挂载到香山 emu、Verilated RTL 后端、存储带宽模型，以及完整 tile 引擎的 Yosys 综合。

### 8.1 T3a：emu 挂载 TPU 设备（2026-12-24~25）

| 项 | 结果 | 证据 |
|---|---|---|
| 寄存器级探针 | `TPU 52545650 00000027 00001234` + `HIT GOOD TRAP` | `docs/phase4/51_t3a_emu_tpu_probe.log` |
| 描述符级 COPY（D2D） | `PASS 0000000A 00000001`（STATUS=halted、ICOUNT=1、difftest GOOD TRAP） | `docs/phase4/52_t3a_emu_copy_descriptor.log` |
| 关键修复 | AXI4TPU sub-beat 偏移；DMA 读走 goldenmem；`difftest_ram_write` 索引减 PMEM_BASE；DMA 写后 `ref_memcpy(DUT_TO_REF)`；门铃后加 `fence` | `patches/xiangshan-tpu-device-applied.patch`、`RiscvTpu/sim/emu/` |
| NEMU 设备插件 | `CONFIG_TPU_DEV=y` 完整构建成功 | `docs/phase4/49_nemu_tpu_dev_build.log` |

### 8.2 T3b：RTL 后端接入 emu（2026-12-25）

| 版本 | 做法 | 结果 | 证据 |
|---|---|---|---|
| T3b-lite | V1.5 AXI-Lite 外壳 + 真实 tile vs C 参考模型（DMA→COPY→比对） | `RTL vs REF: PASS (bad=0)` | `docs/phase4/53_t3b_axil_difftest.log` |
| T3b 完整版 | emu 的 TPU 设备改由 Verilated `tpu_top` 充当（`tpu_rtl_device.cpp` + `TPU_EMU_RTL`） | 寄存器级 + 描述符级 COPY 探针均 PASS | `docs/phase4/55_t3b_rtl_backend_emu.log` |

说明：T3b 完整版把设备后端从 C 参考模型换成真实 RTL（Verilator 编译 `libVtpu_top.a`），emu 通过 AXI4TPU/SimMMIO 访问，寄存器与存储访问走 `goldenmem`/difftest 同步。

### 8.3 T4：存储模型与带宽分析（2026-12-24）

`RiscvTpu/sim/tpu_mem_model.sv` 提供 DRAM 监视器（NBANK/BANK_BYTES/CHANNELS/T_RC），`RiscvTpu/scripts/mem_perf.sh` 做交织/通道/时序扫描：

| 观察 | 结果 |
|---|---|
| 4KB 交织 | 冲突约 99% |
| 256B 交织 | stall 降低约 244× |
| T_RC 减半 | stall 降低约 2.4× |
| 双通道 | stall 降低约 2.3× |

详见 `RiscvTpu/docs/09_存储模型与带宽分析.md`。该模型用于趋势评估，不是 DRAM 厂商时序签核。

### 8.4 Yosys 综合：从“无法 elaborate”到完整 tile 引擎

此前 Yosys 0.52 在 `tpu_mxu` 前端超时。2026-12-25 将 MXU 拆为 `tpu_mxu_gs` / `tpu_mxu_i8` / `tpu_mxu_i4` / `tpu_mxu_fp` 四个子模块后，综合路径打通：

| 对象 | 工具/口径 | 结果 | 证据 |
|---|---|---|---|
| `tpu_top`（完整 pkg，含 fp8/bf16） | Yosys 0.68 通用综合 | **218,735 单元**（38.5 min） | `docs/phase4/56_yosys_riscvtpu_synth.log` |
| `tpu_mxu_fp` | Yosys 通用综合 | 51,646 单元（32 min） | 同上 |
| `tpu_top`（int 桩包） | Yosys 通用综合 | 9,395 单元 | 同上 |
| `tpu_mxu` | Yosys `synth_anlogic` | **102,091 单元**（15 min；AL_MAP_LUT4 35,988 / ADDER 12,299 / SEQ 1,003） | `docs/phase4/57_synth_anlogic_mxu.log` |
| `tpu_top` | Yosys `synth_anlogic` | 仍阻塞在 `memory_libmap` SAT（`tpu_act` 多读端口） | 同上 |
| ACT memory 优化 | 字数组 + 同步读 + MXU 1 拍 prefetch | memory_libmap 候选 15,859→270；映射到 BRAM32K；regress 87/87 + difftest 28/28 | 最新提交 `f515967` |

边界：通用综合的“单元数”是 Yosys 通用单元（未映射 LUT4/DSP），不是安路布局布线结果；`tpu_top` 的 `synth_anlogic` 尚未闭环，不能宣称完整 RiscvTpu 已可上 FPGA。

### 8.5 RiscvTpu FPGA 变体（2026-12-23~24）

为低端 FPGA 做了裁剪配置：MCOLS=2、ACT_BLOCKS=8、TMEM=4096，并用 sv2v 转 Verilog-2001。Verilator `bf16_1x1_k32` 3/3 PASS；Yosys 综合仍太慢，尚未上板。证据见 `fpga/anlogic/riscvtpu/`。

### 8.6 结论

1. RiscvTpu 已经从“仿真级 tile 引擎”推进到“可挂载到香山 emu 的真实设备”：T3a 描述符链与 T3b Verilated RTL 后端均闭环。
2. 完整 tile 引擎的 Yosys 通用综合已通过（218,735 单元），MXU 的安路综合也已通过（102,091 单元）；但 `tpu_top` 的安路综合仍受 `memory_libmap` 阻塞，FPGA 上板仍是后续项。
3. 存储模型（T4）给出了交织/通道/时序的量化趋势，为后续 L2/DMA 参数选择提供依据；它不是 DRAM 签核。

---

## 附录 A 术语表

| 术语 | 含义 |
|---|---|
| tile | 一个独立的矩阵乘执行单元，含权重/激活缓冲、MAC 阵列、累加器与 epilogue |
| MAC/cycle | 每周期乘累加次数；本文按「一次乘 + 一次加」计 2 ops 换算 TOPS |
| WPB | Weight Per Beat，每周期读取的 64 B 权重块数；WPB=2 即 1024 MAC/cycle/tile |
| TMEM | tile 的输出累加存储，GEMM 结果先落 TMEM，再由 COPY 回 DRAM/L2 |
| ACT | 激活（A 矩阵）缓冲区，按 `(行, block)` 存放 `Sa + 4×da` 尺度 |
| epilogue | 输出后处理：乘行/块尺度、RELU、写回；与 MAC 并行 |
| group 量化 | 每 G 个元素共享一个 fp32 尺度，组内整数精确、组间 fp32 累加 |
| 2:4 稀疏 | 每 4 个权重中固定 2 个非零，用 4-bit 掩码描述位置 |
| SG-DMA | Scatter-Gather DMA，按描述符链表搬运非连续内存 |
| MSI-X | PCIe 多向量中断，本文用 4 队列 + 1 错误共 5 个向量 |
| NoC | 片上网络，本文为 4 槽位虚通道的简化星型共享介质 |
| HBM2e | 高带宽存储，本文实现数字接口与行为模型，未接 PHY |
| SECDED | 单比特纠错、双比特检错 |
| roofline | 以算力上限与带宽上限刻画性能上界的模型 |

## 附录 B 模块与脚本清单

**V1.5 模块（`RiscvTpu/rtl/v15/`，17 个）**

`tpu_axil_cfg`、`tpu_cmd_proc`、`tpu_dma_arb`、`tpu_dma_chan`、`tpu_dma_engine`、`tpu_dma_sched`、`tpu_ecc_secded`、`tpu_l2_smem`、`tpu_l2_window`、`tpu_mem_if`、`tpu_pcie_ep`、`tpu_pcie_top`、`tpu_tile_adapter`、`tpu_v15_axil_tile_top`、`tpu_v15_csr`、`tpu_v15_pkg`、`tpu_v15_tile_top`

**V2 模块（`RiscvTpu/rtl/v2/`，7 个）**

`tpu_hbm2e`、`tpu_l2_cache`、`tpu_v2_noc`、`tpu_v2_pkg`、`tpu_v2_sched`、`tpu_v2_tile`、`tpu_v2_top`

**开源集成模块（`RiscvTpu/rtl/integ/`）**

`tpu_pcie_tlp_bridge`、`tpu_pcie_open_wrap`、`tpu_hbm_dfi_ctrl`、`tpu_hbm_dfi_model`、`tpu_hbm_dfi_phy_cycle`、`tpu_hbm_dfi_cycle_top`、`tpu_hbm_dfi_top`

**V1.5 脚本（`RiscvTpu/scripts/`，14 个）**

`v15_smoke`、`v15_tile_test`、`v15_axil_test`、`v15_axil_tile_test`、`v15_ecc_test`、`v15_l2_test`、`v15_l2_tile_test`、`v15_dma_test`、`v15_dma4_test`、`v15_mem_if_test`、`v15_overlap_test`、`v15_pcie_test`、`v15_system_test`、`v15_desc_test`

**V2 脚本（`RiscvTpu/scripts/`，7 个）**

`v2_multitile_test`、`v2_noc_test`、`v2_sched_test`、`v2_sync_test`、`v2_tile_param_test`、`v2_hbm_test`、`v2_l2_cache_test`

**开源集成脚本（`RiscvTpu/scripts/`）**

`integ_phy_test`（`tb_pcie_tlp` / `tb_hbm_dfi` / `tb_hbm_dfi_cycle` 三套仿真）
