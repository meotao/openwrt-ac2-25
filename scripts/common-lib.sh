#!/usr/bin/env bash
# [INPUT]: 依赖调用方已设置 REPO_ROOT 与可选环境变量 COMMON_LOCAL_DIR
# [OUTPUT]: 定义 resolve_common_dir（按 COMMON_LOCAL_DIR -> <repo>/common -> <repo>/../openwrt-common 解析公共仓目录）、config_set_vermagic（按上游算法计算 vermagic）与 assert_pristine_generic_kernel（断言通用内核树等于锁定 commit）
# [POS]: scripts/ 的公共仓定位与内核树断言辅助库，被各构建与门禁脚本 source 调用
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

# 与 include/kernel-defaults.mk 相同的算法：启用项按 C locale 排序后取 md5
config_set_vermagic() {
  grep '=[ym]' "${1:?Usage: config_set_vermagic <config.set>}" | LC_ALL=C sort \
    | python3 -c 'import hashlib, sys; print(hashlib.md5(sys.stdin.buffer.read()).hexdigest())'
}

# target/linux/generic 决定 vmlinux 与全部 kmod 的结构体布局，必须与官方 commit 逐字节一致
assert_pristine_generic_kernel() {
  local openwrt_dir="$1" commit="$2" patchver="$3" head changed leaked
  head="$(git -C "${openwrt_dir}" rev-parse HEAD)" || return 1
  if [ "${head}" != "${commit}" ]; then
    echo "ERROR: 源码树 HEAD ${head} 不等于锁定 commit ${commit}" >&2
    return 1
  fi
  leaked="$(find "${openwrt_dir}/target/linux/generic" "${openwrt_dir}/target/linux/mediatek" -type f \
    \( -name '952-*conntrack*' -o -name '953-*shortcut-fe*' -o -name '613-*window_check*' \) -print)" || return 1
  if [ -n "${leaked}" ]; then
    printf 'ERROR: 存在破坏官方 ABI 的内核补丁 (%s):\n%s\n' "${patchver}" "${leaked}" >&2
    return 1
  fi
  changed="$(git -C "${openwrt_dir}" status --porcelain --ignored --untracked-files=all -- target/linux/generic)" || return 1
  if [ -n "${changed}" ]; then
    printf 'ERROR: target/linux/generic 与锁定 commit 不一致:\n%s\n' "${changed}" >&2
    return 1
  fi
}
