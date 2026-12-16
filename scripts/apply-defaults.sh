#!/usr/bin/env bash
# [INPUT]: 依赖 scripts/versions.env、scripts/common-lib.sh、scripts/inject-ac2-board.py、scripts/patch-ac2-dts.py、openwrt-common、files/etc/uci-defaults/94-accel-defaults 与 files/usr/libexec/platform/packet-steering.sh；参数为 <openwrt_dir>
# [OUTPUT]: 注入公共默认态与可选 OpenSurge 预置资产、写入 SEED AC2 TurboACC 加速钩子与双核网卡中断分核钩子、向官方上游注入 AC2 板级定义、修补 DTS i2c0 并锁定 Filogic Vermagic
# [POS]: openwrt-ac2-25 独立仓的固件默认态、DTS 与 Vermagic 注入器
# [PROTOCOL]: 变更时更新此头部，然后检查 CLAUDE.md

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=scripts/versions.env
source "${SCRIPT_DIR}/versions.env"
# shellcheck source=scripts/common-lib.sh
source "${SCRIPT_DIR}/common-lib.sh"
COMMON_DIR="$(resolve_common_dir "${REPO_ROOT}")"

OPENWRT_DIR="$(cd "${1:?Usage: apply-defaults.sh <openwrt_dir>}" && pwd)"

echo "=== 1. 注入 openwrt-common 公共默认态与 OpenSurge 预置资产 ==="
bash "${COMMON_DIR}/scripts/apply-common-defaults.sh" "${OPENWRT_DIR}"

cd "${OPENWRT_DIR}"

echo "=== 2. 注入 SEED AC2 TurboACC 方案 2 加速默认态与双核网卡中断分核钩子 ==="
mkdir -p package/base-files/files/etc/uci-defaults package/base-files/files/usr/libexec/platform
install -m 0755 "${REPO_ROOT}/files/etc/uci-defaults/94-accel-defaults" \
  package/base-files/files/etc/uci-defaults/94-accel-defaults
install -m 0755 "${REPO_ROOT}/files/usr/libexec/platform/packet-steering.sh" \
  package/base-files/files/usr/libexec/platform/packet-steering.sh

echo "=== 3. 向官方上游源码树注入 SEED AC2 板级定义并锁定 i2c0 -> /i2c_rtl8238b ==="
python3 "${SCRIPT_DIR}/inject-ac2-board.py" "${OPENWRT_DIR}"
AC2_DTS="target/linux/mediatek/dts/mt7981b-beeconmini-seed-ac2.dts"
if [ ! -f "${AC2_DTS}" ]; then
  echo "ERROR: 未找到 AC2 设备树源文件: ${AC2_DTS}" >&2
  exit 1
fi
python3 "${SCRIPT_DIR}/patch-ac2-dts.py" "${AC2_DTS}"

echo "=== 4. 锁定 Filogic 平台 vermagic (${VERMAGIC_MEDIATEK_FILOGIC}) ==="
printf '%s\n' "${VERMAGIC_MEDIATEK_FILOGIC}" > vermagic
if grep -q 'MKHASH.*md5.*\.vermagic' include/kernel-defaults.mk; then
  sed -i \
    's|grep.*\.config\.set.*MKHASH.*md5.*\.vermagic|cp $(TOPDIR)/vermagic $(LINUX_DIR)/.vermagic|' \
    include/kernel-defaults.mk
  echo "✓ kernel-defaults.mk patched (${VERMAGIC_MEDIATEK_FILOGIC})"
else
  echo "ERROR: include/kernel-defaults.mk 格式不匹配，无法锁定 vermagic" >&2
  exit 1
fi
