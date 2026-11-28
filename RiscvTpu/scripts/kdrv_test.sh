#!/usr/bin/env bash
#=============================================================================
# kdrv_test.sh -- RiscvTpu V1.5 内核驱动 + 用户态真卡后端构建/自检（WP7.1/7.2）
#
# 三步：
#   1) 用 -Wall -Wextra -Werror 编译用户态后端/库/自检程序（始终可做）；
#   2) 若安装内核头则 out-of-tree 编译 tpu_pci.ko（产物在 build/kdrv，不污染源码树）；
#   3) 运行自检：无 /dev/tpu0 时诚实 SKIP，不做任何伪造。
#
# 用法：scripts/kdrv_test.sh [设备节点]
# 环境：KDIR=/path/to/kernel/build 可覆盖内核头路径；CC 可覆盖编译器。
#=============================================================================
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

CC=${CC:-gcc}
BUILD=build/kdrv
KDIR=${KDIR:-/lib/modules/$(uname -r)/build}
DEV=${1:-/dev/tpu0}

mkdir -p "$BUILD"

echo "== [1/3] 用户态后端编译（-Wall -Wextra -Werror）"
CFLAGS=(-std=c11 -O2 -Wall -Wextra -Werror -I drv)
"$CC" "${CFLAGS[@]}" -c drv/tpu_backend_pcie.c -o "$BUILD/tpu_backend_pcie.o"
"$CC" "${CFLAGS[@]}" -c drv/tpu_lib.c           -o "$BUILD/tpu_lib.o"
"$CC" "${CFLAGS[@]}" -c drv/tpu_pcie_selftest.c -o "$BUILD/tpu_pcie_selftest.o"
"$CC" "$BUILD/tpu_backend_pcie.o" "$BUILD/tpu_lib.o" "$BUILD/tpu_pcie_selftest.o" \
      -o "$BUILD/tpu_pcie_selftest"
echo "   OK: $BUILD/tpu_pcie_selftest"

echo "== [2/3] 内核模块编译（tpu_pci.ko）"
if [ ! -d "$KDIR" ]; then
  echo "SKIP: 未找到内核头 $KDIR（安装 linux-headers-\$(uname -r) 后重试）"
else
  rm -rf "$BUILD/mod"
  mkdir -p "$BUILD/mod"
  cp drv/kernel/tpu_pci.c drv/kernel/tpu_kdrv_uapi.h drv/kernel/Makefile "$BUILD/mod/"
  make -C "$KDIR" M="$ROOT/$BUILD/mod" modules
  echo "   OK: $BUILD/mod/tpu_pci.ko"
fi

echo "== [3/3] 用户态自检（无卡则 SKIP）"
"$BUILD/tpu_pcie_selftest" "$DEV"
