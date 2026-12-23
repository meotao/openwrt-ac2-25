#!/usr/bin/env bash
# [INPUT]: 参数为 <openwrt_dir> [prebuild|postbuild]（默认 postbuild）；依赖 scripts/{versions.env,common-lib.sh,abi_gate.py}、configs/kernel/ 四份官方基线，以及构建树的 git、pahole、zstd
# [OUTPUT]: prebuild 执行门禁 2；postbuild 执行门禁 2～7（源码树、自然 vermagic、内核 .config、pahole 类型布局、Module.symvers、fullcone 补丁与版本），任一失败即非零退出
# [POS]: scripts/ 的内核 ABI 门禁入口，由 assemble-config.sh（编译前）与 build-firmware.yml（编译后、收集产物前）调用
# [PROTOCOL]: 变更时更新此头部，然后检查 CLAUDE.md

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=scripts/versions.env
source "${SCRIPT_DIR}/versions.env"
# shellcheck source=scripts/common-lib.sh
source "${SCRIPT_DIR}/common-lib.sh"

OPENWRT_DIR="$(cd "${1:?Usage: verify-kernel-abi.sh <openwrt_dir> [prebuild|postbuild]}" && pwd)"
STAGE="${2:-postbuild}"
case "${STAGE}" in
  prebuild | postbuild) ;;
  *)
    echo "ERROR: 阶段仅支持 prebuild 或 postbuild，收到: ${STAGE}" >&2
    exit 1
    ;;
esac

BASELINE="${REPO_ROOT}/configs/kernel/official-25.12.2-filogic"
ABI_GATE="${SCRIPT_DIR}/abi_gate.py"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

die() {
  echo "ERROR: $*" >&2
  exit 1
}

# 要求通配结果恰好为一个，避免误取旧目录或空路径
only_one() {
  local label="$1"
  shift
  if [ "$#" -ne 1 ] || [ ! -e "$1" ]; then
    die "${label} 必须恰好存在一个，实际: $*"
  fi
  printf '%s\n' "$1"
}

unpack_baseline() {
  local zstd_bin="${OPENWRT_DIR}/staging_dir/host/bin/zstd"
  [ -x "${zstd_bin}" ] || zstd_bin="$(command -v zstd)" || die "缺少 zstd，无法解压官方基线"
  [ -s "$1" ] || die "官方基线缺失: $1"
  "${zstd_bin}" -q -d -c "$1" > "$2"
}

gate2_source_tree() {
  assert_pristine_generic_kernel "${OPENWRT_DIR}" "${IMMORTALWRT_COMMIT}" "${KERNEL_PATCHVER}"
  [ -s "${OPENWRT_DIR}/.config" ] || die "缺少 ${OPENWRT_DIR}/.config"
  if grep -E '^CONFIG_PACKAGE_(kmod-shortcut-fe|kmod-shortcut-fe-cm|kmod-fast-classifier|luci-app-turboacc_INCLUDE_SHORTCUT_FE[A-Z_]*)=[ym]$' "${OPENWRT_DIR}/.config"; then
    die "SFE 必须关闭：其内核补丁会破坏官方 kmod ABI"
  fi
  [ ! -e "${OPENWRT_DIR}/package/turboacc/shortcut-fe" ] || die "源码树残留 SFE 包 package/turboacc/shortcut-fe"
  echo "✓ target/linux/generic 与锁定 commit 一致，无 952/953/613，SFE 已关闭"
}

gate3_vermagic() {
  local natural recomputed
  [ ! -e "${OPENWRT_DIR}/vermagic" ] || die "源码树存在强制覆盖用的 vermagic 文件"
  # shellcheck disable=SC2016
  grep -qF "grep '=[ym]' \$(LINUX_DIR)/.config.set | LC_ALL=C sort | \$(MKHASH) md5 > \$(LINUX_DIR)/.vermagic" \
    "${OPENWRT_DIR}/include/kernel-defaults.mk" || die "kernel-defaults.mk 的 vermagic 生成规则被改动"
  [ -s "${LINUX_DIR}/.vermagic" ] || die "缺少 ${LINUX_DIR}/.vermagic"
  [ -s "${LINUX_DIR}/.config.set" ] || die "缺少 ${LINUX_DIR}/.config.set"
  natural="$(tr -d '[:space:]' < "${LINUX_DIR}/.vermagic")"
  recomputed="$(config_set_vermagic "${LINUX_DIR}/.config.set")"
  if [ "${natural}" != "${VERMAGIC_MEDIATEK_FILOGIC}" ] || [ "${recomputed}" != "${natural}" ]; then
    diff <(grep '=[ym]' "${BASELINE}.config.set" | LC_ALL=C sort) \
      <(grep '=[ym]' "${LINUX_DIR}/.config.set" | LC_ALL=C sort) | head -40 >&2 || true
    die "自然 vermagic 不匹配: 构建 ${natural}，复算 ${recomputed}，官方 ${VERMAGIC_MEDIATEK_FILOGIC}"
  fi
  echo "✓ 自然生成的 vermagic 等于官方值 ${natural}"
}

gate4_kernel_config() {
  python3 -B "${ABI_GATE}" config "${BASELINE}.config" "${LINUX_DIR}/.config"
}

gate5_type_layout() {
  local pahole="${OPENWRT_DIR}/staging_dir/host/bin/pahole" version name rel file i
  local names=() pids=() args=()
  [ -x "${pahole}" ] || die "缺少构建树自带的 ${pahole}（CONFIG_DWARVES 未生效）"
  version="$("${pahole}" --version)"
  echo "  pahole 版本: ${version}"
  unpack_baseline "${BASELINE}.pahole.zst" "${WORK}/official.pahole"
  for rel in vmlinux \
    net/netfilter/nf_conntrack.ko net/netfilter/nf_tables.ko net/netfilter/nf_conntrack_netlink.ko \
    net/netfilter/nf_flow_table.ko net/netfilter/nf_nat.ko net/ipv4/netfilter/nf_socket_ipv4.ko \
    net/netfilter/nft_ct.ko net/netfilter/nft_socket.ko; do
    file="${LINUX_DIR}/${rel}"
    [ -s "${file}" ] || die "缺少带调试信息的内核对象: ${file}"
    name="$(basename "${rel}" .ko)"
    "${pahole}" -F dwarf "${file}" > "${WORK}/${name}.txt" &
    pids+=("$!")
    names+=("${name}")
    args+=("${name}=${WORK}/${name}.txt")
  done
  for i in "${!pids[@]}"; do
    wait "${pids[$i]}" || die "pahole 导出失败: ${names[$i]}"
  done
  python3 -B "${ABI_GATE}" types --pahole-version "${version}" --baseline "${WORK}/official.pahole" "${args[@]}"
}

gate6_symvers() {
  unpack_baseline "${BASELINE}.symvers.zst" "${WORK}/official.symvers"
  python3 -B "${ABI_GATE}" symvers "${WORK}/official.symvers" "${LINUX_DIR}/Module.symvers"
}

gate7_fullcone() {
  local manifest src ko pkgdir="${OPENWRT_DIR}/package/network/utils/fullconenat-nft"
  cmp -s "${REPO_ROOT}/patches/fullconenat-nft/020-never-claim-ct-notifier-slot.patch" \
    "${pkgdir}/patches/020-never-claim-ct-notifier-slot.patch" || die "官方 fullconenat-nft 未携带 020 补丁"
  src="$(only_one "fullconenat-nft 构建源码" "${KERNEL_BUILD_DIR}"/fullconenat-nft-*/src/nft_ext_fullcone.c)"
  grep -qF 'register_ct_notifier_ret = -EBUSY;' "${src}" || die "020 补丁未应用到构建源码: ${src}"
  ko="$(only_one "固件内 nft_fullcone.ko" "${TARGET_BUILD_DIR}"/root-mediatek/lib/modules/6.12.*/nft_fullcone.ko)"
  # 取反写法会吞掉 grep 自身错误，因此先用必然存在的符号证明文件可读且符号表完整
  LC_ALL=C grep -qaF 'nf_conntrack_unregister_notifier' "${ko}" || die "无法读取 ${ko} 的符号表"
  if LC_ALL=C grep -qaF 'nf_conntrack_register_notifier' "${ko}"; then
    die "${ko} 仍会抢占 ctnetlink 通知槽，020 补丁未进入固件"
  fi
  manifest="$(only_one "固件 manifest" "${OPENWRT_DIR}"/bin/targets/mediatek/filogic/*beeconmini_seed-ac2*.manifest)"
  [ "$(grep -cE '^kmod-nft-fullcone - .+-r100$' "${manifest}")" -eq 1 ] \
    || die "manifest 中 kmod-nft-fullcone 不是 r100: $(grep '^kmod-nft-fullcone ' "${manifest}" || echo 未安装)"
  echo "✓ $(grep '^kmod-nft-fullcone ' "${manifest}")，020 补丁已进入固件"
}

# 在独立子 shell 中执行，保持 errexit 生效；全部跑完再汇总，便于一次看清所有问题
FAILED=()
run_gate() {
  local label="$1" rc
  shift
  echo "=== ${label} ==="
  set +e
  (
    set -e
    "$@"
  )
  rc=$?
  set -e
  if [ "${rc}" -ne 0 ]; then
    echo "✗ ${label} 失败（退出码 ${rc}）" >&2
    FAILED+=("${label}")
  fi
}

run_gate "门禁 2：内核源码树" gate2_source_tree
if [ "${STAGE}" = "postbuild" ]; then
  LINUX_DIR="$(only_one "内核构建目录" "${OPENWRT_DIR}"/build_dir/target-*/linux-mediatek_filogic/linux-"${KERNEL_PATCHVER}".*/)"
  LINUX_DIR="${LINUX_DIR%/}"
  KERNEL_BUILD_DIR="$(dirname "${LINUX_DIR}")"
  TARGET_BUILD_DIR="$(dirname "${KERNEL_BUILD_DIR}")"
  run_gate "门禁 3：自然 vermagic" gate3_vermagic
  run_gate "门禁 4：内核 .config" gate4_kernel_config
  run_gate "门禁 5：pahole 全类型布局" gate5_type_layout
  run_gate "门禁 6：Module.symvers" gate6_symvers
  run_gate "门禁 7：fullcone 补丁与版本" gate7_fullcone
fi

if [ "${#FAILED[@]}" -ne 0 ]; then
  printf 'ERROR: 内核 ABI 门禁未通过，禁止收集或发布产物:\n' >&2
  printf '  - %s\n' "${FAILED[@]}" >&2
  exit 1
fi
echo "✓ 内核 ABI 门禁（${STAGE}）全部通过"
