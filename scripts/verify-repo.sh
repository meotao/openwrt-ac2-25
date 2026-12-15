#!/usr/bin/env bash
# [INPUT]: 扫描 openwrt-ac2-25 独立仓 boards/、configs/、scripts/、files/、.github/workflows/、CLAUDE.md 及关联的 openwrt-common
# [OUTPUT]: 联动执行 openwrt-common 门禁 + 本仓语法、YAML、锁版、官方上游脱厂板级注入、SEED AC2 配置与 GEB 同构校验
# [POS]: openwrt-ac2-25 独立仓的本地与 CI 统一门禁入口
# [PROTOCOL]: 变更时更新此头部，然后检查 CLAUDE.md

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${REPO_ROOT}"

# shellcheck source=scripts/common-lib.sh
source "${SCRIPT_DIR}/common-lib.sh"
COMMON_DIR="$(resolve_common_dir "${REPO_ROOT}")"

echo "=== [0/5] 联动校验公共组件仓 (openwrt-common) ==="
bash "${COMMON_DIR}/scripts/verify-common.sh"

echo "=== [1/5] Shell 与 Python 静态语法检查 ==="
for sh_file in scripts/*.sh scripts/versions.env; do
  bash -n "${sh_file}"
done
for posix_file in files/etc/uci-defaults/*; do
  sh -n "${posix_file}"
done
for py_file in scripts/*.py; do
  python3 -B -c 'import ast, sys; ast.parse(open(sys.argv[1], encoding="utf-8").read(), sys.argv[1])' "${py_file}"
done
echo "✓ 语法检查通过"

echo "=== [2/5] GitHub Actions YAML 与自动 Release 门禁检查 ==="
python3 - <<'PY'
from pathlib import Path

try:
    import yaml
except ImportError:
    for wf in Path(".github/workflows").glob("*.yml"):
        text = wf.read_text(encoding="utf-8")
        assert "\t" not in text, f"{wf}: 禁止使用 Tab 缩进"
        assert "jobs:" in text and "on:" in text, f"{wf}: 缺少必要顶层字段"
else:
    for wf in Path(".github/workflows").glob("*.yml"):
        data = yaml.safe_load(wf.read_text(encoding="utf-8"))
        assert isinstance(data, dict) and "jobs" in data, f"{wf}: 无效 workflow 结构"

build_wf = Path(".github/workflows/build-firmware.yml").read_text(encoding="utf-8")
for required in (
    "repository: meotao/openwrt-common",
    "secrets.COMMON_DEPLOY_KEY",
    "secrets.BEECONMINI_DEPLOY_KEY",
    "bash scripts/integrate-packages.sh",
    "enable_opensurge:",
    "ads_rule_preset:",
    "upnp_policy:",
    "inputs.publish_release != false",
    "softprops/action-gh-release",
    "fail_on_unmatched_files: true",
):
    assert required in build_wf, f"build-firmware.yml 缺少必要配置: {required}"
print("✓ workflow 门禁校验通过")
PY

echo "=== [3/5] 锁版门禁（COMMON_REF + BEECONMINI_PKGS_REF + TurboACC） ==="
# shellcheck source=scripts/versions.env
source scripts/versions.env
for var in COMMON_REF BEECONMINI_PKGS_REF IMMORTALWRT_COMMIT TURBOACC_LUCI_COMMIT TURBOACC_PACKAGE_COMMIT; do
  val="${!var:-}"
  if ! [[ "${val}" =~ ^[0-9a-f]{40}$ ]]; then
    echo "ERROR: ${var} 必须为 40 位完整 Git Commit SHA，当前值: ${val}" >&2
    exit 1
  fi
done
if grep -rn --exclude=verify-repo.sh 'raw.githubusercontent.com/chenmozhijin/turboacc/luci/' scripts/ .github/workflows/; then
  echo "ERROR: 禁止使用浮动 luci 分支拉取 add_turboacc.sh" >&2
  exit 1
fi
if [ "${IMMORTALWRT_REPO:-}" != "https://github.com/immortalwrt/immortalwrt" ]; then
  echo "ERROR: IMMORTALWRT_REPO 必须锁定官方上游 https://github.com/immortalwrt/immortalwrt，当前值: ${IMMORTALWRT_REPO:-}" >&2
  exit 1
fi
if [ ! -f boards/mt7981b-beeconmini-seed-ac2.dts ]; then
  echo "ERROR: 缺少 AC2 板级设备树 boards/mt7981b-beeconmini-seed-ac2.dts" >&2
  exit 1
fi
echo "✓ 锁版门禁通过"

echo "=== [4/5] SEED AC2 设备配置、硬件三件套替换 bmgsw 与加速默认态校验 ==="
for sym in \
  'CONFIG_TARGET_mediatek_filogic_DEVICE_beeconmini_seed-ac2=y' \
  '# CONFIG_PACKAGE_bmgsw is not set' \
  '# CONFIG_PACKAGE_kmod-mdio-netlink is not set' \
  'CONFIG_PACKAGE_kmod-bm-gsw=y' \
  'CONFIG_PACKAGE_kmod-i2c-core=y' \
  'CONFIG_PACKAGE_kmod-i2c-gpio=y' \
  'CONFIG_PACKAGE_beeconmini-hw-daemons=y' \
  'CONFIG_PACKAGE_luci-app-beeconmini-ac2=y' \
  'CONFIG_PACKAGE_luci-lua-runtime=y' \
  'CONFIG_PACKAGE_luci-lib-jsonc=y' \
  'CONFIG_PACKAGE_liblua=y' \
  'CONFIG_PACKAGE_luci-app-turboacc=y' \
  'CONFIG_PACKAGE_kmod-nft-fullcone=y' \
  '# CONFIG_PACKAGE_wpad-openssl is not set' \
  '# CONFIG_PACKAGE_hostapd-common is not set'; do
  grep -q "^${sym}$" configs/device.config || {
    echo "ERROR: configs/device.config 缺少 ${sym}" >&2
    exit 1
  }
done
if grep -rnE 'CONFIG_PACKAGE_(bmgsw|kmod-mdio-netlink|kmod-switch-rtl8373|kmod-switch-rtl8373n|poemgr)=y' configs/; then
  echo "ERROR: configs/ 启用了与 beeconmini-ac2-packages 冲突的包" >&2
  exit 1
fi
grep -qF -- '--enable-ac2-rtlgsw' scripts/integrate-packages.sh || {
  echo "ERROR: scripts/integrate-packages.sh 未开启 MaoFan --enable-ac2-rtlgsw 补丁" >&2
  exit 1
}
grep -qF 'inject-ac2-board.py' scripts/apply-defaults.sh || {
  echo "ERROR: scripts/apply-defaults.sh 未调用 inject-ac2-board.py" >&2
  exit 1
}
grep -qF 'patch-ac2-dts.py' scripts/apply-defaults.sh || {
  echo "ERROR: scripts/apply-defaults.sh 未调用 patch-ac2-dts.py" >&2
  exit 1
}
for accel_rule in \
  "sw_flow='1'" \
  "hw_flow='0'" \
  "sfe_flow='0'" \
  "bbr_cca='1'" \
  "fullcone_nat='1'"; do
  grep -qF "${accel_rule}" files/etc/uci-defaults/94-accel-defaults || {
    echo "ERROR: 94-accel-defaults 缺少 ${accel_rule}" >&2
    exit 1
  }
done
grep -qF 'msgstr "Turbo ACC"' scripts/integrate-turboacc.sh || {
  echo "ERROR: scripts/integrate-turboacc.sh 缺少 Turbo ACC 改名补丁" >&2
  exit 1
}
echo "✓ SEED AC2 配置与加速态校验通过"

echo "=== [5/5] GEB 分形文档同构门禁（L1 / L2 / L3） ==="
python3 - <<'PY'
from pathlib import Path

root = Path(".")
assert (root / "CLAUDE.md").is_file(), "缺少根目录 L1 CLAUDE.md"
l1_text = (root / "CLAUDE.md").read_text(encoding="utf-8")
for top_dir in (".github", "boards", "configs", "files", "scripts"):
    assert f"{top_dir}/" in l1_text, f"根目录 CLAUDE.md 未收录模块 {top_dir}/"
    assert (root / top_dir / "CLAUDE.md").is_file(), f"缺少 L2 文档: {top_dir}/CLAUDE.md"

l2_dirs = [root / ".github", root / "boards", root / "configs", root / "files", root / "scripts"]
for d in l2_dirs:
    l2_text = (d / "CLAUDE.md").read_text(encoding="utf-8")
    for child in sorted(d.iterdir()):
        if child.name in ("CLAUDE.md", "__pycache__") or child.name.startswith("."):
            continue
        marker = f"{child.name}/" if child.is_dir() else child.name
        assert marker in l2_text, f"{d}/CLAUDE.md 未登记成员: {marker}"

l3_files = [
    *sorted((root / "scripts").glob("*.sh")),
    *sorted((root / "scripts").glob("*.py")),
    root / "scripts/versions.env",
    *sorted((root / "files/etc/uci-defaults").glob("*")),
]
for f in l3_files:
    head = "\n".join(f.read_text(encoding="utf-8").splitlines()[:10])
    for tag in ("[INPUT]:", "[OUTPUT]:", "[POS]:", "[PROTOCOL]:"):
        assert tag in head, f"L3 文件头缺少 {tag}: {f}"

print(f"✓ openwrt-ac2-25 GEB 同构门禁通过（校验 {len(l2_dirs)} 份 L2、{len(l3_files)} 份 L3）")
PY
