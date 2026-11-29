# RiscvTpu V1.5 / V2.0 验证证据摘要

> 生成时间：2026-11-29　｜　环境：本机 Verilator 5.034（2025-02-24）　｜　口径：仿真级，非签核
>
> 本摘要对应 `02_相关证明材料/07_RiscvTpu_V1.5_V2/logs/` 下的原始日志。所有数字均可在日志中逐行核对，不做示意或估算。

## 1. 证据来源

| 项 | 值 |
|---|---|
| 回归入口 | `RiscvTpu/tests/run_tpu_tests.py` |
| 严格 lint | `RiscvTpu/scripts/lint.sh`（37 个目标） |
| V1.5 专项 | `RiscvTpu/scripts/v15_*.sh`（14 个） |
| V2.0 专项 | `RiscvTpu/scripts/v2_*.sh`（7 个） |
| 仿真器 | Verilator 5.034，`--binary` 构建，单线程 |
| 日志目录 | `logs/`（总回归、lint、V1.5 汇总与逐个、V2 汇总与逐个） |

## 2. 总回归与 lint

| 门禁 | 结果 | 证据 |
|---|---|---|
| `run_tpu_tests.py` | **87 / 87 通过**（exit=0） | `logs/01_run_tpu_tests.log` |
| 完整回归明细 | 含 `UTIL 97.25% (mac=1048576 cycles=1053)` | `logs/00_regress_full.log` |
| `lint.sh` | **37 个目标全部 clean**，零告警（exit=0） | `logs/02_lint.log` |
| `integ_phy_test.sh` | **3 套仿真全部 PASS**（TLP 桥 / DFI 功能级 / DFI 周期级） | `logs/05_integ_phy.log` |

总回归覆盖 GEMM、COPY、QUANT、错误注入、链式作业，以及 `WPB=2` 的吞吐用例（`wpb2_util_i8_64x8_k2048` 等）。

## 3. V1.5 专项（14 个，全部 PASS）

| 脚本 | 结论行 | 验证内容 |
|---|---|---|
| `v15_axil_test` | `[axil] PASS` | AXI-Lite 配置读写与 CSR 行为 |
| `v15_axil_tile_test` | `[axil-tile] PASS` | AXI-Lite 配置直达真实 tile 并完成 GEMM |
| `v15_desc_test` | `[desc] PASS (0 failures)` | 描述符生成器、形状行步长、COPY、双向 DMA、非法精度拦截 |
| `v15_dma4_test` | `[dma4] PASS` | 四通道 SG-DMA 并发（AXI4 512-bit） |
| `v15_dma_test` | `[dma] PASS` | 单通道 DMA 方向、长度与地址对齐 |
| `v15_ecc_test` | `[ecc] PASS`（single=2496 / double=1280） | 4 MiB ECC L2 的 SECDED 编解码 |
| `v15_l2_test` | `[l2] PASS` | L2 4 bank 行交错与窗口访问 |
| `v15_l2_tile_test` | `[l2tile] PASS (0 failures)` | L2 与 tile 数据通路联调 |
| `v15_mem_if_test` | `[mem_if] PASS` | 存储接口时序与背压 |
| `v15_overlap_test` | `[overlap] PASS`（`CS_OVERLAP_CYC=11`） | 描述符级预取与 tile 执行重叠，数据零坏字 |
| `v15_pcie_test` | `[pcie] PASS` | PCIe 数字 EP、MSI-X 5 向量、BAR0 配置 |
| `v15_smoke` | exit=0 | 最小系统冒烟 |
| `v15_system_test` | `[system] PASS (0 failures)` | SQ/CQ、doorbell、MSI-X、错误注入、BAR0 越界、计数器 |
| `v15_tile_test` | `[tile] PASS (0 failures)` | 单 tile GEMM/COPY/QUANT 全路径 |

## 4. V2.0 专项（7 个，全部 PASS）

| 脚本 | 结论行 | 验证内容 |
|---|---|---|
| `v2_hbm_test` | `[hbm] PASS (0 failures)` | HBM2e 数字接口：4 通道、长/短读、写回字节计数 |
| `v2_l2_cache_test` | `[l2] PASS (0 failures)` | L2 缓存：4 分区、写回、顺序与跨步预取 |
| `v2_multitile_test` | `[v2] PASS (0 failures)` | 四 tile 并发 GEMM、COPY 隔离、单 tile 错误隔离 |
| `v2_noc_test` | `[noc] PASS (0 failures)` | 简化星型 NoC：共享段零失配、非法/未对齐上报 |
| `v2_sched_test` | `[sched] PASS (0 failures)` | 调度器：work item 轮转、事件、barrier、重复提交与非法作业 |
| `v2_sync_test` | `[sync] PASS (0 failures)` | 跨 cluster barrier 与事件位 |
| `v2_tile_param_test` | `== v2_tile_param: ALL PASS` | TILE_M/TILE_N/TILE_NUM 参数化（L4/S4 两组） |

## 4.1 开源 PHY / HBM 集成（路径 A，已落地）

| 项 | 结果 | 证据 |
|---|---|---|
| `scripts/integ_phy_test.sh` | **3/3 套仿真 PASS**，总末行 `ALL PASS` | `logs/05_integ_phy.log` |
| `tb_pcie_tlp` | openCologne TLP 桥：配置空间、BAR0、MSI-X、队列/NOP/CQ 全链路 PASS | 同上 |
| `tb_hbm_dfi` | DFI 功能级：初始化/交织/读写/4-flit 突发/反压/读优先 PASS | 同上 |
| `tb_hbm_dfi_cycle` | 周期精准 PHY：行缓冲命中、刷新、频率倒挂；`PASS (0 failures)` | 同上 |
| 周期样例 | `cycles=467, rd=1472B, wr=1472B, act=46, rd=23, wr=23, ref=28, hit=23, miss=1` | `[hbm-perf]` 行 |
| 派生指标 | `bw=6.304 B/cyc (6.304 GB/s @1GHz)`、`row_hit=95.8%`、`cmd/cyc=0.197` | 同上 |
| lint | 新增 `tpu_hbm_dfi_phy_cycle` / `tpu_hbm_dfi_cycle_top` 后共 **37 目标** 全 clean | `logs/02_lint.log` |

新增文件：`rtl/integ/tpu_hbm_dfi_phy_cycle.sv`、`rtl/integ/tpu_hbm_dfi_cycle_top.sv`、
`sim/integ/hbm_perf_backend.h`、`sim/integ/tb_hbm_dfi_cycle.cpp`。
周期样例仅用于自检与口径演示，**不是芯片性能结论**；路径 B（YuQuan/UberDDR4 真实 DDR4）
与路径 C（Alveo U50 HBM2 表征）仅出方案，不写代码。

## 5. 本轮发现与修复（如实记录）

首次全量回归时，`v15_desc_test` 失败 2 项：

```
[desc] illegal prec -> E_DESC_FLAGS
  FAIL prec3 status  got=0x00000000 exp=0x00000004
  FAIL prec3 ERROR   got=0x00000000 exp=0x00000004
```

定位：`rtl/v15/tpu_cmd_proc.sv` 的非法精度校验读的是扩展字 `hm_rd_data[551:544]`，而软件描述符与数据通路（`tpu_top.sv` 的 `d_prec = w0[21:20]`）都把精度放在 `w0[21:20]`；且原校验只在 128 B 描述符上生效，64 B 描述符被漏检。

修复：改为读取 `w0[21:20]`，并对 64 B / 128 B 描述符统一校验。修复后 `v15_desc_test` 复跑：

```
[desc] illegal prec -> E_DESC_FLAGS
  PASS prec3 status  = 0x00000004
  PASS prec3 ERROR   = 0x00000004
[desc] PASS (0 failures)
```

随后在修正后的 RTL 上复跑全部 14 个 V1.5 专项，全部 exit=0。`logs/03_v15_all.log` 首行标注了本次复跑。

## 6. 关键实测数据

| 指标 | 结果 | 出处 |
|---|---|---|
| 总回归 | 87 / 87 | `01_run_tpu_tests.log` |
| lint | 37 目标零告警 | `02_lint.log` |
| int8 K=2048 利用率 | 97.25%（1,053 cycles，mac=1,048,576） | `00_regress_full.log` |
| int8 K=1024 利用率 | 94.6%（541 cycles） | 回归明细 |
| int4 / 三值 / 稀疏 | 4,189 cycles（48.9% of 512） | 回归明细 |
| int4 group | 16,469 cycles（12.4%） | 回归明细 |
| 面积（int8 单列） | 145,241 → 86,360 门（−40%） | 设计复盘 |
| epilogue 关键路径 | 359 → 149 级 | 设计复盘 |
| 寄存器 | ≈4.0 → 5.7 kbit | 设计复盘 |
| ECC | 单纠 2,496 / 双检 1,280 例 | `v15/v15_ecc_test.log` |
| 预取重叠 | `CS_OVERLAP_CYC=11` | `v15/v15_overlap_test.log` |
| V2 峰值 | 4 tile × 1024 MAC ≈ 9.6 TOPS | 参数推算 |

## 7. 表述边界

- 全部为 Verilator 仿真结果，不含 PDK 面积/时序、真实主频或流片数据。
- V2 当前 4 tile / 1024 MAC，峰值约 9.6 TOPS，约为 78.6–196 TOPS 设计目标的 1/8。
- PCIe PHY、HBM 控制器与主频/面积签核为后续工程项，本材料不作签核级宣称。

## 8. 复现命令

```bash
cd RiscvTpu
python3 tests/run_tpu_tests.py        # 期望：87/87
bash scripts/lint.sh                  # 期望：37 目标 clean
for s in scripts/v15_*.sh; do bash "$s"; done   # 期望：14/14 exit=0
for s in scripts/v2_*.sh;  do bash "$s"; done   # 期望：7/7  PASS
bash scripts/integ_phy_test.sh        # 期望：TLP 桥 + DFI 功能级/周期级 3/3 PASS
```

需要 Verilator 5.034；单次全量约十余分钟（四个 tile 顶层编译占主要时间）。
