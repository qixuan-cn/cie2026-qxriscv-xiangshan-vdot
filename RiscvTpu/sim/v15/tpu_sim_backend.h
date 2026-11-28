//=============================================================================
// tpu_sim_backend.h -- 把 tpu_backend_t 绑定到 Verilator 仿真顶层
//
// 仅仿真使用：使用 cfg_* 访问 BAR0 CSR，使用 bb_* 后门访问仿真主机内存。
//=============================================================================
#ifndef TPU_SIM_BACKEND_H
#define TPU_SIM_BACKEND_H

#include "tpu_lib.h"

#ifdef __cplusplus
extern "C" {
#endif

// dut 为 Vtpu_v15_tile_sim_top*，以 void* 传入避免暴露 Verilator 头文件。
void tpu_sim_backend_init(tpu_backend_t *be, void *dut);

#ifdef __cplusplus
}
#endif

#endif // TPU_SIM_BACKEND_H
