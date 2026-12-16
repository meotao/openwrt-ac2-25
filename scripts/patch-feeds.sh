#!/usr/bin/env bash
# [INPUT]: 依赖 scripts/common-lib.sh、openwrt-common/scripts/patch-common-feeds.sh 与 scripts/patch-firewall-turboacc-ssot.py；参数为 <openwrt_dir>
# [OUTPUT]: 更新 feeds、应用公共 feeds 补丁与 TurboACC/Firewall 单一真相源只读护栏后执行 feeds install
# [POS]: 25.12-seed-ac2 分支的 feeds 更新与修补入口
# [PROTOCOL]: 变更时更新此头部，然后检查 CLAUDE.md

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=scripts/common-lib.sh
source "${SCRIPT_DIR}/common-lib.sh"
COMMON_DIR="$(resolve_common_dir "${REPO_ROOT}")"

OPENWRT_DIR="$(cd "${1:?Usage: patch-feeds.sh <openwrt_dir>}" && pwd)"
cd "${OPENWRT_DIR}"

echo "=== 1. 更新 feeds ==="
./scripts/feeds update -a

echo "=== 2. 应用 openwrt-common 公共 feeds 补丁 ==="
bash "${COMMON_DIR}/scripts/patch-common-feeds.sh" "${OPENWRT_DIR}"

echo "=== 2.5 应用 AC2 TurboACC / Firewall 配置单一真相源补丁 ==="
if [ -d "package/turboacc/luci-app-turboacc" ]; then
  if [ -d "feeds/luci/applications/luci-app-firewall" ]; then
    python3 "${SCRIPT_DIR}/patch-firewall-turboacc-ssot.py" "feeds/luci/applications/luci-app-firewall"
  else
    echo "ERROR: 未找到 feeds/luci/applications/luci-app-firewall" >&2
    exit 1
  fi
fi

echo "=== 3. 安装 feeds（应用补丁后生成干净包索引） ==="
./scripts/feeds install -a
echo "✓ SEED AC2 feeds 补丁与安装全部完成"
