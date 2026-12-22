#!/usr/bin/env bash
# vdotlang：Python 层 kernel 语言回归（trace -> 汇编 -> GNU as -> spike + numpy 参考）
set -uo pipefail
cd "$(dirname "$0")/.."

echo "== vdotlang 测试（spike 后端）=="
python3 tests/test_vdotlang.py --backend spike
rc1=$?

echo
echo "== vdotlang 测试（numpy 参考后端）=="
python3 tests/test_vdotlang.py --backend ref
rc2=$?

echo
echo "== vdotlang 测试（LLVM IR 后端：llc -> as -> ld -> spike）=="
python3 tests/test_vdotlang.py --backend llvm
rc3=$?

echo
echo "== vdotlang.tpu（tile 级 SPMD，映射到 RiscvTpu 整数契约）=="
python3 tests/test_vdotlang_tpu.py
rc4=$?

if [ "$rc1" = 0 ] && [ "$rc2" = 0 ] && [ "$rc3" = 0 ] && [ "$rc4" = 0 ]; then
  echo "VDOTLANG: PASS"
  exit 0
fi
echo "VDOTLANG: FAIL"
exit 1
