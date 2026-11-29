#!/usr/bin/env bash
#=============================================================================
# fetch.sh -- 拉取本方案选用/评估的开源项目（固定 commit，可复现）
#
# 不在仓库内 vendor 第三方 RTL，只提供可复现的拉取脚本，避免许可证与体积
# 问题。拉取后的目录已被 .gitignore 忽略。
#
#   openCologne-PCIE : PCIe Gen1 x1 软 EndPoint（TL/DLL/MAC + PIPE + BFM）
#   ramulator2       : 周期级 DRAM 模型（HBM2/2E），可选性能后端
#   litepcie         : FPGA 原型路径的 PCIe 端点（TLP/MSI-X/DMA + 软 PHY）
#   DRAM-Bender      : FPGA 真机 HBM2/DDR4 表征平台（非 RTL 集成件）
#
# 用法： third_party/fetch.sh [openCologne|ramulator2|litepcie|dram-bender|all]
#=============================================================================
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)

# 名称 | 仓库 | 固定 commit
ENTRIES=(
  "openCologne-PCIE|https://github.com/chili-chips/openCologne-PCIE.git|970daae6c8896e4fe0148af10ee33fce094c2500"
  "ramulator2|https://github.com/CMU-SAFARI/ramulator2.git|7bead6cb7c4b03e095c6d4769ae3181a8e0bf6da"
  "litepcie|https://github.com/enjoy-digital/litepcie.git|2d7377ad52eac5a0f17871f23d98e08a7cad3faf"
  "DRAM-Bender|https://github.com/CMU-SAFARI/DRAM-Bender.git|ee802e6c310a2248c74d341d53d57d5948df6468"
)

# 目标关键字 -> 条目名（大小写不敏感，支持短别名）
match_entry() {
  local target=$1 name=$2
  local t lname
  t=$(echo "$target" | tr '[:upper:]' '[:lower:]')
  lname=$(echo "$name" | tr '[:upper:]' '[:lower:]')
  [ "$t" = "all" ] && return 0
  [ "$t" = "$lname" ] && return 0
  case "$t" in
    opencologne) [ "$lname" = "opencologne-pcie" ] && return 0 ;;
    dram-bender|drambender) [ "$lname" = "dram-bender" ] && return 0 ;;
  esac
  return 1
}

fetch_one() {
  local name=$1 url=$2 commit=$3
  local dst="$HERE/$name"
  if [ -d "$dst/.git" ]; then
    echo "[skip] $name 已存在：$dst"
    return 0
  fi
  echo "[fetch] $name @ ${commit:0:12}"
  mkdir -p "$dst"
  git -C "$dst" init -q
  git -C "$dst" remote add origin "$url"
  if git -C "$dst" fetch -q --depth 1 origin "$commit"; then
    git -C "$dst" checkout -q FETCH_HEAD
  else
    echo "[warn] 直接取 commit 失败，回退完整克隆"
    git -C "$dst" fetch -q origin
    git -C "$dst" checkout -q "$commit"
  fi
  echo "[ok]    $name -> $dst"
}

target=${1:-all}
for e in "${ENTRIES[@]}"; do
  IFS='|' read -r name url commit <<< "$e"
  if match_entry "$target" "$name"; then
    fetch_one "$name" "$url" "$commit"
  fi
done
