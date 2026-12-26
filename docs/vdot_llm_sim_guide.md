# VDOT-LLM 模拟环境体验指南（2026-12-26）

> 目标：**不上板**，在模拟环境里把 VDOT-LLM（Qwen2.5-0.5B-Instruct）跑一遍并验证。
> 入口：`bash vdot_llm/tests/demo_sim.sh`（约 3~5 分钟）。

## 1. 前提

| 项 | 说明 |
|---|---|
| 权重 | `vdot_llm/models/qwen2.5-0.5b-instruct/`（约 954 MB，已 gitignore，不入库） |
| Python | 需要 `numpy` + `tokenizers`（本机用 `build/pdfenv/bin/python`） |
| NEMU | `.tools/nemu/build/riscv64-nemu-interpreter`（已带 vdot 语义扩展） |
| 裸机内核 | `vdot_llm/runtime/build/vdot_matvec.bin`（`bash vdot_llm/runtime/build.sh` 生成） |

## 2. 一条命令体验

```bash
bash vdot_llm/tests/demo_sim.sh          # 生成 + NEMU 逐位验证
bash vdot_llm/tests/demo_sim.sh --fast   # 只跑 NEMU 验证（跳过生成）
```

脚本做两件事：
1. **宿主侧生成**：`vdot_llm/host/generate.py --max-new-tokens 8`（int8 量化，NumPy 后端）
2. **NEMU 逐位验证**：`vdot_llm/tests/verify_nemu.py`（int8 / int4 / ternary 三模式）

## 3. 实测输出（2026-12-26）

```
== [1/2] 宿主侧生成（int8 量化） ==
[gen 02] id=101909 '是一个' (1.28s)
[gen 03] id=104455 '人工智能' (1.36s)
...
===== 输出 =====
我是一个人工智能助手，可以帮助您解答
=================
[done] 8 tokens, total 1.34s (last step)

== [2/2] NEMU 逐位验证（三模式） ==
=== int8    (vdot.vv) : 169 linear layers captured ===
[PASS] model.layers.0.self_attn.q_proj   rows=  896 k=  896 max_abs_diff=0 nemu=0.14s
[PASS] model.layers.0.self_attn.o_proj   rows=  896 k=  896 max_abs_diff=0 nemu=0.13s
[PASS] model.layers.0.mlp.gate_proj      rows= 2048 k=  896 max_abs_diff=0 nemu=0.29s
[PASS] model.layers.12.mlp.down_proj     rows=  896 k= 4864 max_abs_diff=0 nemu=0.63s
[PASS] embed_tokens                      rows= 4096 k=  896 max_abs_diff=0 nemu=0.58s
=== int4    (vdot4x2.vv) : ... 全部 PASS max_abs_diff=0 ===
=== ternary (vtdot.vv)  : ... 全部 PASS max_abs_diff=0 ===
RESULT: PASS
```

## 4. 三种量化口径

| `--weight-quant` | 指令 | 权重 | 激活 | 整数算术 |
|---|---|---|---|---|
| `int8` | `vdot.vv` | int8 行量化 | int8 向量量化 | int8×int8 → int32 |
| `int4` | `vdot4x2.vv` | int4 nibble 打包 | int8 拆成 ah/al 两个 4-bit 流 | 16·(ah·w) + (al·w) |
| `ternary` | `vtdot.vv` | 三值 {-1,0,1} + absmean scale | int8 向量量化 | w∈{-1,0,1} 加减 |

## 5. 单独跑某一步

```bash
# 只看生成（NumPy，int8）
build/pdfenv/bin/python vdot_llm/host/generate.py --max-new-tokens 8

# 只做 NEMU 逐位验证
build/pdfenv/bin/python vdot_llm/tests/verify_nemu.py

# 换量化口径
build/pdfenv/bin/python vdot_llm/host/generate.py --weight-quant int4
build/pdfenv/bin/python vdot_llm/host/generate.py --weight-quant ternary
```

## 6. 边界

- 控制流（embedding/RMSNorm/RoPE/GQA/SwiGLU/KV cache/lm_head）在宿主 NumPy 里；
  **线性层**才走 vdot 家族指令（NEMU 裸机内核逐条执行）。
- 完整模型 943 MiB 装不进 NEMU 的 8 MiB 裸机 RAM → 预填充在 NumPy，解码步可切 NEMU。
- 三值化（`ternary`）指令逐位正确，但对现成 Qwen 做后训练三值化会崩（需 QAT，见 docs/qat_ternary.md）。
- 后续硬件上板时，把 NEMU 换成 RiscvTpu 或香山 emu 的 TPU 设备即可（接口一致）。
