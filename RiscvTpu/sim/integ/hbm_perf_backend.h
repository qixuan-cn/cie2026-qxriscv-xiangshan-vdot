//=============================================================================
// hbm_perf_backend.h -- HBM 性能后端接口（可选 ramulator2 适配）
//
// 用途：从周期精准 PHY（tpu_hbm_dfi_phy_cycle）暴露的硬件计数采样，给出
// 有效带宽、行命中率、命令密度等指标。默认实现是自包含的解析式参考后端，
// 无需任何第三方依赖；需要更真实的调度/时序评估时，用 ramulator2 实现同一
// 接口替换即可（见文件末尾适配说明）。
//
// 说明：本头文件只做统计，不参与 RTL 功能判定。
//=============================================================================
#ifndef TPU_HBM_PERF_BACKEND_H
#define TPU_HBM_PERF_BACKEND_H

#include <cstdint>
#include <cstdio>

// 一次采样：直接来自 DUT 的硬件计数（单位：cycle / byte）
struct HbmPerfSample {
  uint64_t cycles   = 0;
  uint64_t rd_bytes = 0;
  uint64_t wr_bytes = 0;
  uint32_t act      = 0;
  uint32_t rd       = 0;
  uint32_t wr       = 0;
  uint32_t ref      = 0;
  uint32_t row_hit  = 0;
  uint32_t row_miss = 0;
};

struct HbmPerfReport {
  double bw_bytes_per_cycle = 0.0;
  double bw_gbps             = 0.0;   // clk_ghz × bytes/cycle
  double row_hit_rate        = 0.0;   // hit / (hit + miss)
  double cmd_per_cycle       = 0.0;   // (act+rd+wr) / cycles
};

// 参考后端：解析式计算，无外部依赖。
inline HbmPerfReport hbm_perf_compute(const HbmPerfSample &s, double clk_ghz = 1.0)
{
  HbmPerfReport r;
  if (s.cycles == 0) return r;
  const double bytes = (double)(s.rd_bytes + s.wr_bytes);
  r.bw_bytes_per_cycle = bytes / (double)s.cycles;
  r.bw_gbps            = r.bw_bytes_per_cycle * clk_ghz;
  const uint64_t hm = (uint64_t)s.row_hit + (uint64_t)s.row_miss;
  r.row_hit_rate = hm ? (double)s.row_hit / (double)hm : 0.0;
  r.cmd_per_cycle = (double)(s.act + s.rd + s.wr) / (double)s.cycles;
  return r;
}

inline void hbm_perf_print(const HbmPerfSample &s, const HbmPerfReport &r)
{
  std::printf("[hbm-perf] cycles=%llu  rd=%lluB  wr=%lluB\n",
              (unsigned long long)s.cycles,
              (unsigned long long)s.rd_bytes,
              (unsigned long long)s.wr_bytes);
  std::printf("[hbm-perf] act=%u rd=%u wr=%u ref=%u hit=%u miss=%u\n",
              s.act, s.rd, s.wr, s.ref, s.row_hit, s.row_miss);
  std::printf("[hbm-perf] bw=%.3f B/cyc (%.3f GB/s @1GHz)  row_hit=%.1f%%  cmd/cyc=%.3f\n",
              r.bw_bytes_per_cycle, r.bw_gbps, r.row_hit_rate * 100.0, r.cmd_per_cycle);
}

// ---------------------------------------------------------------------------
// ramulator2 适配说明（可选高性能后端）：
//
//   ramulator2（CMU-SAFARI，MIT，third_party/fetch.sh ramulator2）提供周期级
//   DRAM/HBM2 模型。要将其作为后端：
//     1) 在构建中链接 ramulator2 库并包含其 Controller/DRAM 头；
//     2) 实现下面的 HbmPerfBackend 接口：把本采样阶段的命令流（act/rd/wr/
//        ref 及地址）喂给 ramulator2 的 Request，逐周期 tick 后读取其
//        统计（row buffer hit、bank 冲突、带宽）；
//     3) 用 ramulator2 的报告替换 hbm_perf_compute 的输出，其余测试逻辑不变。
//
//   由于 ramulator2 依赖 CMake/yaml 配置，本仓库默认不强制链接，仅保留接口
//   与上述适配位，保证无第三方依赖也能完成性能评估。
// ---------------------------------------------------------------------------
class HbmPerfBackend {
public:
  virtual ~HbmPerfBackend() = default;
  virtual void ingest(const HbmPerfSample &) {}
  virtual void report() {}
};

#endif  // TPU_HBM_PERF_BACKEND_H
