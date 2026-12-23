#!/usr/bin/env bash
# [INPUT]: 依赖 scripts/verify-kernel-abi.sh、configs/{platform,device}.config 与 openwrt-common/configs/{common-apps,private-openflow}.config；参数为 <openwrt_dir> [enable_sfe=false] [enable_openflow]
# [OUTPUT]: 生成 SEED AC2 最终 <openwrt_dir>/.config，按 enable_openflow 叠加 OpenFlow 套件，执行 make defconfig，做正向必选、内核 BTF 对齐项与反向禁包硬断言，并执行编译前 ABI 门禁 2；enable_sfe=true 直接报错
# [POS]: openwrt-ac2-25 独立仓的配置合成与编译前门禁脚本
# [PROTOCOL]: 变更时更新此头部，然后检查 CLAUDE.md

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=scripts/common-lib.sh
source "${SCRIPT_DIR}/common-lib.sh"
COMMON_DIR="$(resolve_common_dir "${REPO_ROOT}")"

OPENWRT_DIR="$(cd "${1:?Usage: assemble-config.sh <openwrt_dir> [true|false] [true|false]}" && pwd)"
ENABLE_SFE="${2:-false}"
ENABLE_OPENFLOW="${3:-${ENABLE_OPENFLOW:-false}}"
if [ "${ENABLE_SFE}" != "false" ]; then
  echo "ERROR: SFE 内核补丁会破坏官方 kmod ABI，已停用；enable_sfe 仅允许 false，当前值: ${ENABLE_SFE}" >&2
  exit 1
fi
if [ "${ENABLE_OPENFLOW}" != "true" ] && [ "${ENABLE_OPENFLOW}" != "false" ]; then
  echo "ERROR: ENABLE_OPENFLOW 仅支持 true 或 false，当前值: ${ENABLE_OPENFLOW}" >&2
  exit 1
fi

PLATFORM_CFG="${REPO_ROOT}/configs/platform.config"
COMMON_CFG="${COMMON_DIR}/configs/common-apps.config"
PRIVATE_OPENFLOW_CFG="${COMMON_DIR}/configs/private-openflow.config"
DEVICE_CFG="${REPO_ROOT}/configs/device.config"

for f in "${PLATFORM_CFG}" "${COMMON_CFG}" "${DEVICE_CFG}"; do
  test -f "${f}" || { echo "ERROR: 缺少配置文件 ${f}" >&2; exit 1; }
done
if [ "${ENABLE_OPENFLOW}" = "true" ]; then
  test -f "${PRIVATE_OPENFLOW_CFG}" || { echo "ERROR: 缺少可选 OpenFlow 配置文件 ${PRIVATE_OPENFLOW_CFG}" >&2; exit 1; }
fi

cd "${OPENWRT_DIR}"

{
  cat "${PLATFORM_CFG}"
  echo ""
  cat "${COMMON_CFG}"
  if [ "${ENABLE_OPENFLOW}" = "true" ]; then
    echo ""
    cat "${PRIVATE_OPENFLOW_CFG}"
  fi
  echo ""
  cat "${DEVICE_CFG}"
} > .config

make defconfig

echo "=== 正向必选门禁校验 (SEED AC2) ==="
REQUIRED_SYMBOLS=(
  "CONFIG_TARGET_mediatek_filogic_DEVICE_beeconmini_seed-ac2"
  "CONFIG_USE_APK"
  "CONFIG_USE_LLVM_HOST"
  "CONFIG_PACKAGE_kmod-bm-gsw"
  "CONFIG_PACKAGE_kmod-i2c-core"
  "CONFIG_PACKAGE_kmod-i2c-gpio"
  "CONFIG_PACKAGE_beeconmini-hw-daemons"
  "CONFIG_PACKAGE_luci-app-beeconmini-ac2"
  "CONFIG_PACKAGE_luci-lua-runtime"
  "CONFIG_PACKAGE_luci-lib-jsonc"
  "CONFIG_PACKAGE_liblua"
  "CONFIG_PACKAGE_dnsmasq-full"
  "CONFIG_PACKAGE_luci-app-package-manager"
  "CONFIG_PACKAGE_luci-theme-maofan"
  "CONFIG_PACKAGE_luci-app-maofan"
  "CONFIG_PACKAGE_maofan-data"
  "CONFIG_PACKAGE_maofan-stun"
  "CONFIG_PACKAGE_luci-app-openclash"
  "CONFIG_PACKAGE_kmod-nft-tproxy"
  "CONFIG_PACKAGE_kmod-nf-conntrack-netlink"
  "CONFIG_PACKAGE_luci-app-turboacc"
  "CONFIG_PACKAGE_kmod-nft-fullcone"
  "CONFIG_PACKAGE_kmod-tcp-bbr"
  # 与官方内核 .config 对齐所需；缺 DWARVES 时内核会静默关闭 BTF 并改变结构体布局
  "CONFIG_DWARVES"
  "CONFIG_KERNEL_DEBUG_INFO"
  "CONFIG_KERNEL_ARM_PMU"
  "CONFIG_KERNEL_ARM_PMUV3"
  "CONFIG_KERNEL_BPF_EVENTS"
  "CONFIG_KERNEL_BPF_STREAM_PARSER"
  "CONFIG_KERNEL_DEBUG_INFO_BTF"
  "CONFIG_KERNEL_DEBUG_INFO_BTF_MODULES"
  "CONFIG_KERNEL_FTRACE"
  "CONFIG_KERNEL_KPROBES"
  "CONFIG_KERNEL_KPROBE_EVENTS"
  "CONFIG_KERNEL_MODULE_ALLOW_BTF_MISMATCH"
  "CONFIG_KERNEL_NETKIT"
  "CONFIG_KERNEL_PERF_EVENTS"
  "CONFIG_KERNEL_XDP_SOCKETS"
)
if [ "${ENABLE_OPENFLOW}" = "true" ]; then
  REQUIRED_SYMBOLS+=(
    "CONFIG_PACKAGE_openflow"
    "CONFIG_PACKAGE_luci-app-openflow"
    "CONFIG_PACKAGE_tailscale"
  )
fi

for sym in "${REQUIRED_SYMBOLS[@]}"; do
  if ! grep -q "^${sym}=y$" .config; then
    echo "ERROR: 必选配置缺失或被裁剪: ${sym}=y" >&2
    exit 1
  fi
done

echo "=== 反向禁包门禁校验 (SEED AC2 无 Wi-Fi + 禁包) ==="
FORBIDDEN_SYMBOLS=(
  "CONFIG_PACKAGE_quickstart"
  "CONFIG_PACKAGE_luci-app-quickstart"
  "CONFIG_PACKAGE_luci-app-adguardhome"
  "CONFIG_PACKAGE_adguardhome"
  "CONFIG_PACKAGE_luci-theme-argon"
  "CONFIG_PACKAGE_luci-app-argon-config"
  "CONFIG_PACKAGE_luci-app-store"
  "CONFIG_PACKAGE_luci-app-oaf"
  "CONFIG_PACKAGE_kmod-oaf"
  "CONFIG_PACKAGE_appfilter"
  "CONFIG_PACKAGE_opensurge"
  "CONFIG_PACKAGE_luci-app-opensurge"
  "CONFIG_RUBY_ENABLE_YJIT"
  "CONFIG_USE_LLVM_BUILD"
  "CONFIG_PACKAGE_wpad-openssl"
  "CONFIG_PACKAGE_wpad-basic-mbedtls"
  "CONFIG_PACKAGE_hostapd-common"
  "CONFIG_PACKAGE_flowcone"
  "CONFIG_PACKAGE_bmgsw"
  "CONFIG_PACKAGE_kmod-mdio-netlink"
  "CONFIG_PACKAGE_kmod-switch-rtl8373"
  "CONFIG_PACKAGE_kmod-switch-rtl8373n"
  "CONFIG_PACKAGE_poemgr"
  "CONFIG_PACKAGE_kmod-shortcut-fe"
  "CONFIG_PACKAGE_kmod-shortcut-fe-cm"
  "CONFIG_PACKAGE_kmod-fast-classifier"
  "CONFIG_PACKAGE_mt7981-wo-firmware"
  "CONFIG_KERNEL_DEBUG_INFO_REDUCED"
)
if [ "${ENABLE_OPENFLOW}" != "true" ]; then
  FORBIDDEN_SYMBOLS+=(
    "CONFIG_PACKAGE_openflow"
    "CONFIG_PACKAGE_luci-app-openflow"
  )
fi
for sym in "${FORBIDDEN_SYMBOLS[@]}"; do
  if grep -q "^${sym}=y$" .config; then
    echo "ERROR: 已删除或冲突包重新渗入最终配置: ${sym}=y" >&2
    exit 1
  fi
done

echo "=== 编译前内核 ABI 门禁 ==="
bash "${SCRIPT_DIR}/verify-kernel-abi.sh" "${OPENWRT_DIR}" prebuild

echo "✓ SEED AC2 配置合成与硬门禁校验通过 (openflow=${ENABLE_OPENFLOW}, sfe=false)"
