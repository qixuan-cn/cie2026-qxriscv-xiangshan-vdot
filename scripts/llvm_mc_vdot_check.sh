#!/usr/bin/env bash
# 验证 LLVM MC 的三条 vdot 指令（汇编 + 反汇编）
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MC="${MC:-$ROOT/.tools/src/llvm-project/build/bin/llvm-mc}"
OUT="$MC -triple=riscv64 -mattr=+v"
printf 'vdot.vv v3, v1, v2\nvdot4x2.vv v12, v4, v5\nvtdot.vv v13, v10, v11\n' | $OUT -show-encoding
printf '0xd7 0x81 0x20 0xfe\n0x57 0x06 0x52 0xfa\n0xd7 0x06 0xb5 0xf6\n' | $OUT -disassemble
