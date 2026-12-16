#!/usr/bin/env bash
# [INPUT]: 依赖 scripts/versions.env 的 TURBOACC_* 与 KERNEL_PATCHVER；参数为 <openwrt_dir> [enable_sfe]
# [OUTPUT]: 在 <openwrt_dir> 集成锁定提交版 TurboACC、精简中文菜单名为 Turbo ACC、在 turboacc.lua 注入单一真相源与 TPROXY 硬件卸载风险提示、修复内核配置宏并清除 fullconenat 冲突包
# [POS]: scripts/ 的 TurboACC 集成器，阻断上游分支漂移导致的内核补丁冲突
# [PROTOCOL]: 变更时更新此头部，然后检查 CLAUDE.md

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/versions.env
source "${SCRIPT_DIR}/versions.env"

OPENWRT_DIR="${1:?Usage: integrate-turboacc.sh <openwrt_dir> [true|false]}"
ENABLE_SFE="${2:-true}"

case "${ENABLE_SFE}" in
  true|false) ;;
  *)
    echo "ERROR: enable_sfe 必须为 true 或 false，收到: ${ENABLE_SFE}" >&2
    exit 1
    ;;
esac

if [ ! -d "${OPENWRT_DIR}/package" ]; then
  echo "ERROR: 未找到 OpenWrt 源码目录: ${OPENWRT_DIR}" >&2
  exit 1
fi

TMP_WORK="$(mktemp -d)"
trap 'rm -rf "${TMP_WORK}"' EXIT

echo "============================================"
echo "  整合锁定版 TurboACC (Linux ${KERNEL_PATCHVER}) | SFE: ${ENABLE_SFE}"
echo "  LUCI_COMMIT:    ${TURBOACC_LUCI_COMMIT}"
echo "  PACKAGE_COMMIT: ${TURBOACC_PACKAGE_COMMIT}"
echo "============================================"

TURBOACC_PKG_DIR="${TMP_WORK}/turboacc-package"
mkdir -p "${TURBOACC_PKG_DIR}"

curl -fsSL "${TURBOACC_REPO}/archive/${TURBOACC_PACKAGE_COMMIT}.tar.gz" \
  | tar -xz --strip-components=1 -C "${TURBOACC_PKG_DIR}"

ADD_SCRIPT="${TMP_WORK}/add_turboacc.sh"
curl -fsSL "https://raw.githubusercontent.com/chenmozhijin/turboacc/${TURBOACC_LUCI_COMMIT}/add_turboacc.sh" \
  -o "${ADD_SCRIPT}"

if ! grep -q '^git clone ' "${ADD_SCRIPT}"; then
  echo "ERROR: 锁定版 add_turboacc.sh 结构异常，未命中 git clone 锚点" >&2
  exit 1
fi

python3 - "${ADD_SCRIPT}" "${TURBOACC_LUCI_COMMIT}" <<'PY'
from pathlib import Path
import sys

script_path = Path(sys.argv[1])
commit = sys.argv[2]
lines = script_path.read_text(encoding="utf-8").splitlines(keepends=True)
out = []
patched = False
for line in lines:
    out.append(line)
    if line.startswith("git clone ") and "turboacc/turboacc" in line:
        out.append(f'git -C "$TMPDIR/turboacc/turboacc" fetch --depth=1 origin {commit} || exit 1\n')
        out.append(f'git -C "$TMPDIR/turboacc/turboacc" checkout --detach {commit} || exit 1\n')
        patched = True

if not patched:
    raise SystemExit("ERROR: 未找到 TurboACC LuCI clone 行，拒绝继续执行")

script_path.write_text("".join(out), encoding="utf-8")
PY

chmod +x "${ADD_SCRIPT}"

cd "${OPENWRT_DIR}"
rm -rf ./package/turboacc

if [ "${ENABLE_SFE}" = "true" ]; then
  bash "${ADD_SCRIPT}" --local-pkg "${TURBOACC_PKG_DIR}"
else
  bash "${ADD_SCRIPT}" --no-sfe --local-pkg "${TURBOACC_PKG_DIR}"
fi

# 修复 add_turboacc.sh 写入 "# CONFIG_... is not set" 导致 patch 953 宏不生效的问题
CFG="./target/linux/generic/config-${KERNEL_PATCHVER}"
sed -i 's/^# CONFIG_NF_CONNTRACK_CHAIN_EVENTS is not set/CONFIG_NF_CONNTRACK_CHAIN_EVENTS=y/' "${CFG}"
grep -q '^CONFIG_NF_CONNTRACK_CHAIN_EVENTS=y$' "${CFG}" \
  || echo 'CONFIG_NF_CONNTRACK_CHAIN_EVENTS=y' >> "${CFG}"

if [ "${ENABLE_SFE}" = "true" ]; then
  sed -i 's/^# CONFIG_SHORTCUT_FE is not set/CONFIG_SHORTCUT_FE=y/' "${CFG}"
  grep -q '^CONFIG_SHORTCUT_FE=y$' "${CFG}" \
    || echo 'CONFIG_SHORTCUT_FE=y' >> "${CFG}"
fi

# 清除 ImmortalWrt 自带 fullconenat 冲突包
rm -rf ./package/network/utils/fullconenat-nft ./package/network/utils/fullconenat

# 将 LuCI 中文菜单与标题中的“Turbo ACC 网络加速”精简为“Turbo ACC”
TURBOACC_PO="./package/turboacc/luci-app-turboacc/po/zh-cn/turboacc.po"
if [ -f "${TURBOACC_PO}" ]; then
  sed -i 's/^msgstr "Turbo ACC 网络加速"$/msgstr "Turbo ACC"/' "${TURBOACC_PO}"
  sed -i 's/^msgstr "Turbo ACC 网络加速设置"$/msgstr "Turbo ACC 设置"/' "${TURBOACC_PO}"
  grep -q '^msgstr "Turbo ACC"$' "${TURBOACC_PO}" || {
    echo "ERROR: Turbo ACC 中文菜单改名校验失败: ${TURBOACC_PO}" >&2
    exit 1
  }
  echo "✓ Turbo ACC 中文标签已调整为 Turbo ACC"
else
  echo "ERROR: 未找到 TurboACC 中文翻译文件: ${TURBOACC_PO}" >&2
  exit 1
fi

# 在 TurboACC CBI 视图标注唯一真相源与 OpenSurge/TPROXY 共存时须关闭硬件流卸载
TURBOACC_CBI="./package/turboacc/luci-app-turboacc/luasrc/model/cbi/turboacc.lua"
if [ -f "${TURBOACC_CBI}" ]; then
  python3 - "${TURBOACC_CBI}" <<'PY'
from pathlib import Path
import sys

p = Path(sys.argv[1])
text = p.read_text(encoding="utf-8")

patches = [
    (
        'm.description = translate("Opensource Flow Offloading driver (Fast Path or Hardware NAT)")',
        'm.description = translate("Opensource Flow Offloading driver (Fast Path or Hardware NAT)") .. "（本页为软件/硬件流卸载与 FullCone NAT 的唯一生效配置源，防火墙页仅作只读展示）"',
        "turboacc/ssot-desc",
    ),
    (
        'hw_flow.description = translate("Requires hardware NAT support, implemented at least for mt762x")',
        'hw_flow.description = translate("Requires hardware NAT support, implemented at least for mt762x") .. "（注意：与透明代理（OpenSurge / OpenClash 等 TPROXY）共存时必须保持关闭；若 OpenClash 启用 Fake-IP/TPROXY 出现转发异常可一并关闭软件流卸载）"',
        "turboacc/hw-flow-tproxy-warn",
    ),
]

for old, new, label in patches:
    if new in text:
        continue
    if old not in text:
        raise SystemExit(f"ERROR: {p} 未命中预期 {label} 锚点")
    text = text.replace(old, new, 1)

p.write_text(text, encoding="utf-8")
PY
  echo "✓ Turbo ACC CBI 已注入唯一真相源与 TPROXY 硬件卸载警示"
else
  echo "ERROR: 未找到 TurboACC CBI 文件: ${TURBOACC_CBI}" >&2
  exit 1
fi

# 就位校验
test -f ./package/turboacc/luci-app-turboacc/Makefile
test -f ./package/turboacc/nft-fullcone/Makefile
test -f ./package/network/config/firewall4/Makefile
test -f ./package/network/utils/nftables/Makefile
test -f ./package/libs/libnftnl/Makefile
ls "./target/linux/generic/hack-${KERNEL_PATCHVER}/952-"* >/dev/null

if [ "${ENABLE_SFE}" = "true" ]; then
  test -d ./package/turboacc/shortcut-fe
  ls "./target/linux/generic/hack-${KERNEL_PATCHVER}/953-"* >/dev/null
  ls "./target/linux/generic/pending-${KERNEL_PATCHVER}/613-"* >/dev/null
fi

echo "✓ Linux ${KERNEL_PATCHVER} 锁定版 TurboACC 集成与校验完成"
