#!/usr/bin/env bash
# [INPUT]: 依赖 scripts/versions.env 的 TURBOACC_*、IMMORTALWRT_COMMIT 与 KERNEL_PATCHVER，scripts/common-lib.sh 与 patches/fullconenat-nft/；参数为 <openwrt_dir> [enable_sfe=false]
# [OUTPUT]: 在 <openwrt_dir> 集成锁定提交版 TurboACC、精简中文菜单名为 Turbo ACC、在 turboacc.lua 注入单一真相源与 TPROXY 硬件卸载风险提示、还原官方通用内核树（移除 952 补丁与配置改动），改用带 020 补丁且 PKG_RELEASE=100 的官方 fullconenat-nft；enable_sfe=true 直接报错
# [POS]: scripts/ 的 TurboACC 集成器，阻断上游分支漂移，并保证集成后内核 ABI 与官方一致
# [PROTOCOL]: 变更时更新此头部，然后检查 CLAUDE.md

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/versions.env
source "${SCRIPT_DIR}/versions.env"
# shellcheck source=scripts/common-lib.sh
source "${SCRIPT_DIR}/common-lib.sh"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
FULLCONE_PATCH="${REPO_ROOT}/patches/fullconenat-nft/020-never-claim-ct-notifier-slot.patch"

OPENWRT_DIR="${1:?Usage: integrate-turboacc.sh <openwrt_dir> [false]}"
ENABLE_SFE="${2:-false}"

case "${ENABLE_SFE}" in
  false) ;;
  true)
    echo "ERROR: SFE 依赖 952/953/613 内核补丁，会改变结构体布局并破坏官方 kmod ABI，已禁止启用 (ENABLE_SFE=true)" >&2
    exit 1
    ;;
  *)
    echo "ERROR: enable_sfe 仅允许 false，收到: ${ENABLE_SFE}" >&2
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
echo "  整合锁定版 TurboACC (Linux ${KERNEL_PATCHVER}) | SFE: 已禁用"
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

bash "${ADD_SCRIPT}" --no-sfe --local-pkg "${TURBOACC_PKG_DIR}"

# add_turboacc.sh 会放入 952 补丁并向 generic config 追加 CHAIN_EVENTS 注释行；两者都删除/还原为官方原值
rm -f "./target/linux/generic/hack-${KERNEL_PATCHVER}/952-"*
git checkout -q "${IMMORTALWRT_COMMIT}" -- "target/linux/generic/config-${KERNEL_PATCHVER}"
assert_pristine_generic_kernel "$(pwd)" "${IMMORTALWRT_COMMIT}" "${KERNEL_PATCHVER}"
echo "✓ target/linux/generic 已与锁定 commit 完全一致（无 952/953/613）"

# 保留官方 fullconenat-nft（与官方内核 ABI 配套），移除 TurboACC 自带的同名 kmod
rm -rf ./package/turboacc/nft-fullcone
FULLCONE_DIR="./package/network/utils/fullconenat-nft"
test -f "${FULLCONE_DIR}/Makefile" || { echo "ERROR: 缺少官方 fullconenat-nft 包" >&2; exit 1; }
install -m 0644 "${FULLCONE_PATCH}" "${FULLCONE_DIR}/patches/$(basename "${FULLCONE_PATCH}")"
# r100 高于官方 r3，避免 apk upgrade 换回会抢占 ctnetlink 通知槽的官方版本
python3 - "${FULLCONE_DIR}/Makefile" <<'PY'
import sys
from pathlib import Path

p = Path(sys.argv[1])
text = p.read_text(encoding="utf-8")
if text.count("\nPKG_RELEASE:=3\n") != 1:
    raise SystemExit(f"ERROR: {p} 的 PKG_RELEASE 不是预期的 3，上游版本已变化")
p.write_text(text.replace("\nPKG_RELEASE:=3\n", "\nPKG_RELEASE:=100\n"), encoding="utf-8")
PY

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

# 在 TurboACC CBI 视图标注唯一真相源与 OpenFlow/TPROXY 共存时须关闭硬件流卸载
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
        'hw_flow.description = translate("Requires hardware NAT support, implemented at least for mt762x") .. "（注意：与透明代理（如 OpenClash 等）共存时必须保持关闭；若启用 Fake-IP/TPROXY 出现转发异常可一并关闭软件流卸载）"',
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
test -f ./package/network/config/firewall4/Makefile
test -f ./package/network/utils/nftables/Makefile
test -f ./package/libs/libnftnl/Makefile
test ! -e ./package/turboacc/nft-fullcone
test ! -e ./package/turboacc/shortcut-fe
grep -qx 'PKG_RELEASE:=100' "${FULLCONE_DIR}/Makefile"
cmp "${FULLCONE_PATCH}" "${FULLCONE_DIR}/patches/$(basename "${FULLCONE_PATCH}")"
assert_pristine_generic_kernel "$(pwd)" "${IMMORTALWRT_COMMIT}" "${KERNEL_PATCHVER}"

echo "✓ Linux ${KERNEL_PATCHVER} 锁定版 TurboACC 集成与校验完成"
