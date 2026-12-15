#!/usr/bin/env bash
# [INPUT]: 依赖调用方已设置 REPO_ROOT 与可选环境变量 COMMON_LOCAL_DIR
# [OUTPUT]: 定义 resolve_common_dir 函数，按 COMMON_LOCAL_DIR -> <repo>/common -> <repo>/../openwrt-common 顺序解析公共仓目录
# [POS]: scripts/ 的公共仓定位辅助库，被各构建与门禁脚本 source 调用
# [PROTOCOL]: 变更时更新此头部，然后检查 CLAUDE.md

resolve_common_dir() {
  local repo_root="${1:?Usage: resolve_common_dir <repo_root>}"
  local candidate=""
  if [ -n "${COMMON_LOCAL_DIR:-}" ]; then
    candidate="${COMMON_LOCAL_DIR}"
  elif [ -f "${repo_root}/common/versions-common.env" ]; then
    candidate="${repo_root}/common"
  elif [ -f "${repo_root}/../openwrt-common/versions-common.env" ]; then
    candidate="$(cd "${repo_root}/../openwrt-common" && pwd)"
  fi

  if [ -z "${candidate}" ] || [ ! -f "${candidate}/versions-common.env" ]; then
    echo "ERROR: 未找到 openwrt-common 目录（请检出至 common/、同级目录 ../openwrt-common 或设置 COMMON_LOCAL_DIR）" >&2
    return 1
  fi
  printf '%s\n' "${candidate}"
}
