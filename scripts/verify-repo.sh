#!/usr/bin/env bash
# [INPUT]: 扫描 openwrt-ac2-25 独立仓 boards/、configs/、patches/、scripts/、files/、.github/workflows/、CLAUDE.md 及关联的 openwrt-common；依赖 python3、git 与 zstd
# [OUTPUT]: 联动执行 openwrt-common 门禁 + 本仓语法、YAML、锁版、官方上游脱厂板级注入、SEED AC2 配置、内核 ABI 基线自证（门禁 1）与门禁脚本离线正反向自测、GEB 同构校验
# [POS]: openwrt-ac2-25 独立仓的本地与 CI 统一门禁入口
# [PROTOCOL]: 变更时更新此头部，然后检查 CLAUDE.md

set -euo pipefail

SKIP_COMMON=0
for arg in "$@"; do
  case "${arg}" in
    --skip-common) SKIP_COMMON=1 ;;
    *)
      echo "ERROR: 未知参数: ${arg}（仅支持 --skip-common）" >&2
      exit 1
      ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${REPO_ROOT}"

# shellcheck source=scripts/common-lib.sh
source "${SCRIPT_DIR}/common-lib.sh"
COMMON_DIR=""
if [ "${SKIP_COMMON}" -eq 0 ]; then
  COMMON_DIR="$(resolve_common_dir "${REPO_ROOT}")"
  echo "=== [0/5] 联动校验公共组件仓 (openwrt-common) ==="
  bash "${COMMON_DIR}/scripts/verify-common.sh"
else
  echo "=== [0/5] 已显式指定 --skip-common（Fork PR 无私钥场景，仅校验本仓） ==="
fi

echo "=== [1/5] Shell 与 Python 静态语法检查 ==="
for sh_file in scripts/*.sh scripts/versions.env; do
  bash -n "${sh_file}"
done
for posix_file in files/etc/uci-defaults/* files/usr/libexec/platform/*; do
  sh -n "${posix_file}"
done
for py_file in scripts/*.py; do
  python3 -B -c 'import ast, sys; ast.parse(open(sys.argv[1], encoding="utf-8").read(), sys.argv[1])' "${py_file}"
done
echo "✓ 语法检查通过"

echo "=== [2/5] GitHub Actions YAML 与自动 Release 门禁检查 ==="
COMMON_DIR="${COMMON_DIR}" python3 - <<'PY'
import os
import re
from pathlib import Path

wf_path = Path(".github/workflows/build-firmware.yml")
build_wf = wf_path.read_text(encoding="utf-8")

try:
    import yaml
except ImportError:
    yaml = None

EXPECTED_VERIFY_RUNS_ON = "${{ (github.event_name == 'push' || github.event_name == 'workflow_dispatch') && github.ref == 'refs/heads/main' && (inputs.build_runner || 'self-hosted') || 'ubuntu-22.04' }}"
EXPECTED_BUILD_IF = "github.event_name == 'workflow_dispatch' && ((inputs.build_runner || 'self-hosted') != 'self-hosted' || github.ref == 'refs/heads/main')"
EXPECTED_BUILD_RUNS_ON = "${{ inputs.build_runner || 'self-hosted' }}"
EXPECTED_RUNNER_OPTS = {"self-hosted", "ubuntu-22.04"}

def norm_ws(s: str) -> str:
    return " ".join(str(s).split())

def extract_plain_runner_options(text: str) -> set[str]:
    lines = text.splitlines()
    br_idx = None
    br_indent = None
    for i, line in enumerate(lines):
        m = re.match(r"^([ ]*)build_runner:\s*(?:#.*)?$", line)
        if m:
            br_idx = i
            br_indent = len(m.group(1))
            break
    assert br_idx is not None, "缺少 build_runner 输入块"

    opt_idx = None
    opt_indent = None
    i = br_idx + 1
    while i < len(lines):
        line = lines[i]
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            i += 1
            continue
        indent = len(line) - len(line.lstrip(" "))
        if indent <= br_indent:
            break
        m = re.match(r"^([ ]*)options:\s*(?:#.*)?$", line)
        if m:
            opt_idx = i
            opt_indent = len(m.group(1))
            break
        i += 1
    assert opt_idx is not None, "build_runner 缺少 options 白名单"

    opts = set()
    j = opt_idx + 1
    while j < len(lines):
        line = lines[j]
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            j += 1
            continue
        indent = len(line) - len(line.lstrip(" "))
        if indent <= opt_indent:
            break
        assert stripped.startswith("- "), f"build_runner.options 含未知结构: {line}"
        raw_val = stripped[2:].strip()
        if raw_val.startswith("'") or raw_val.startswith('"'):
            q = raw_val[0]
            end_q = raw_val.find(q, 1)
            assert end_q > 0, f"build_runner.options 引号未闭合: {line}"
            tail = raw_val[end_q + 1 :].strip()
            assert not tail or tail.startswith("#"), f"build_runner.options 含尾随非法字符: {line}"
            item = raw_val[1:end_q]
        else:
            # YAML 规范：未加引号的标量仅在空白后的 # 才开始注释，如 ubuntu-22.04#extra 为完整字面值
            item = re.sub(r"\s+#.*$", "", raw_val).strip()
        opts.add(item)
        j += 1
    assert opts, "build_runner.options 不能为空"
    return opts

def validate_workflow_text(text: str, use_yaml: bool) -> None:
    assert "\t" not in text, "禁止使用 Tab 缩进"
    assert "\n  verify:\n" in text and "\n  build:\n" in text, "缺少 verify/build job"
    verify_block = text.split("\n  verify:\n")[1].split("\n  build:\n")[0]
    build_block = text.split("\n  build:\n")[1]

    if not use_yaml:
        opts = extract_plain_runner_options(text)
        assert opts == EXPECTED_RUNNER_OPTS, f"build_runner 选项白名单异常: {opts}"
        m_vrun = re.search(r"(?m)^    runs-on:\s*(.+)$", verify_block)
        assert m_vrun and norm_ws(m_vrun.group(1)) == EXPECTED_VERIFY_RUNS_ON, \
            f"verify job runs-on 必须严格将 PR/非 main 隔离至 ubuntu-22.04，实际: {m_vrun.group(1) if m_vrun else None}"
        assert "contents: read" in verify_block, "verify job 必须声明最小权限 contents: read"
        m_if = re.search(r"(?m)^    if:\s*(.+)$", build_block)
        assert m_if and norm_ws(m_if.group(1)) == EXPECTED_BUILD_IF, \
            f"build job if 表达式必须精确匹配 main-only 自托管保护，实际: {m_if.group(1) if m_if else None}"
        m_run = re.search(r"(?m)^    runs-on:\s*(.+)$", build_block)
        assert m_run and norm_ws(m_run.group(1)) == EXPECTED_BUILD_RUNS_ON, \
            f"build job runs-on 必须精确匹配 inputs.build_runner 表达式，实际: {m_run.group(1) if m_run else None}"
        assert re.search(r"(?m)^    permissions:\n      contents: write$", build_block), \
            "build job 必须显式声明 contents: write"
    else:
        data = yaml.safe_load(text)
        assert isinstance(data, dict) and "jobs" in data, "无效 workflow 结构"
        on_block = data.get("on") if "on" in data else data.get(True, {})
        runner_input = ((on_block or {}).get("workflow_dispatch") or {}).get("inputs", {}).get("build_runner", {})
        runner_opts = set(runner_input.get("options") or [])
        assert runner_opts == EXPECTED_RUNNER_OPTS, f"build_runner 选项白名单异常: {runner_opts}"
        verify_job = data["jobs"]["verify"]
        build_job = data["jobs"]["build"]
        assert norm_ws(verify_job.get("runs-on", "")) == EXPECTED_VERIFY_RUNS_ON, \
            f"verify job runs-on 必须严格将 PR/非 main 隔离至 ubuntu-22.04，实际: {verify_job.get('runs-on')}"
        assert verify_job.get("permissions", {}).get("contents") == "read", "verify job 必须声明最小权限 contents: read"
        for step in verify_job.get("steps", []):
            if str(step.get("uses", "")).startswith("actions/checkout@"):
                assert step.get("with", {}).get("persist-credentials") is False, f"verify checkout 必须配置 persist-credentials: false: {step}"
        assert norm_ws(build_job.get("if", "")) == EXPECTED_BUILD_IF, \
            f"build job if 表达式必须精确匹配 main-only 自托管保护，实际: {build_job.get('if')}"
        assert norm_ws(build_job.get("runs-on", "")) == EXPECTED_BUILD_RUNS_ON, \
            f"build job runs-on 必须精确匹配 inputs.build_runner 表达式，实际: {build_job.get('runs-on')}"
        assert build_job.get("permissions", {}).get("contents") == "write", \
            "build job 必须显式声明 contents: write"

if yaml is not None:
    for wf in Path(".github/workflows").glob("*.yml"):
        data = yaml.safe_load(wf.read_text(encoding="utf-8"))
        assert isinstance(data, dict) and "jobs" in data, f"{wf}: 无效 workflow 结构"

validate_workflow_text(build_wf, use_yaml=False)
if yaml is not None:
    validate_workflow_text(build_wf, use_yaml=True)

# 负向自测：篡改 verify PR 隔离、篡改 main 条件为 !=、或直接/空行后/注释后注入第三 runner 选项必须在两套解析路径下均被拦截
bad_verify_pr_wf = build_wf.replace(
    "github.event_name == 'push' || github.event_name == 'workflow_dispatch'",
    "github.event_name == 'pull_request' || github.event_name == 'push'",
    1,
)
bad_if_wf = build_wf.replace(
    "|| github.ref == 'refs/heads/main')",
    "|| github.ref != 'refs/heads/main')",
    1,
)
bad_opt_wf = build_wf.replace("- 'ubuntu-22.04'\n", "- 'ubuntu-22.04'\n          - 'rogue-runner'\n", 1)
bad_opt_blank_wf = build_wf.replace("- 'ubuntu-22.04'\n", "- 'ubuntu-22.04'\n\n          - 'rogue-runner'\n", 1)
bad_opt_comment_wf = build_wf.replace("- 'ubuntu-22.04'\n", "- 'ubuntu-22.04'\n          # extra runner\n          - 'rogue-runner'\n", 1)
bad_opt_hash_wf = build_wf.replace("- 'ubuntu-22.04'\n", "- 'ubuntu-22.04'\n          - ubuntu-22.04#extra\n", 1)
for mode in ([False, True] if yaml is not None else [False]):
    for label, bad_src in (
        ("verify 允许 pull_request 落入 self-hosted", bad_verify_pr_wf),
        ("main 条件反转为 !=", bad_if_wf),
        ("新增非法第三 runner 选项", bad_opt_wf),
        ("空行后新增第三 runner 选项", bad_opt_blank_wf),
        ("注释后新增第三 runner 选项", bad_opt_comment_wf),
        ("无引号紧贴 # 后缀的第三 runner 选项", bad_opt_hash_wf),
    ):
        caught = False
        try:
            validate_workflow_text(bad_src, use_yaml=mode)
        except AssertionError:
            caught = True
        assert caught, f"门禁负向自测失败（use_yaml={mode}）：未拦截 {label}"

verify_block = build_wf.split("\n  verify:\n")[1].split("\n  build:\n")[0]
build_block = build_wf.split("\n  build:\n")[1]

for required in (
    "repository: meotao/openwrt-common",
    "secrets.COMMON_DEPLOY_KEY",
    "secrets.BEECONMINI_DEPLOY_KEY",
    "secrets.OPENFLOW_DEPLOY_KEY",
    "bash scripts/integrate-packages.sh",
    "bash scripts/verify-repo.sh --skip-common",
    "enable_openflow:",
    "upnp_policy:",
    "inputs.publish_release != false",
    "softprops/action-gh-release",
    "fail_on_unmatched_files: true",
):
    assert required in build_wf, f"build-firmware.yml 缺少必要配置: {required}"

# P0-1 / P1-3 / P1-12 安全与跨仓 staging 联检
assert "persist-credentials: false" in verify_block, "verify checkout 必须配置 persist-credentials: false"
assert "source scripts/versions.env" not in verify_block, "verify 阶段不得直接 source 未审 PR 的 versions.env"
assert "continue-on-error: true" not in build_wf, "唯一 Artifact 兜底上传不得配置 continue-on-error: true"
assert "-size -1024c" not in build_wf, "禁止对持久 dl/ 池按 <1024c 误删合法小下载包"
assert "enable_opensurge" not in build_wf and "OPENSURGE_" not in build_wf, \
    "build-firmware.yml 不得残留已废弃的 OpenSurge 构建选项或密钥"
assert 'realpath "$WORKSPACE/openwrt/package/openflow-suite"' in build_block, \
    "go_meta 必须通过 realpath $WORKSPACE/openwrt/package/openflow-suite 定位 OpenFlow sources.json"

common_dir = os.environ.get("COMMON_DIR", "").strip()
if common_dir:
    common_int = Path(common_dir) / "scripts/integrate-common-packages.sh"
    assert common_int.is_file(), f"缺少 {common_int}"
    c_text = common_int.read_text(encoding="utf-8")
    assert ".openflow-stage" in c_text and ".openwrt-common-stage" in c_text, \
        "common 集成脚本必须使用带标记的独立 .openflow-stage 暂存目录"
    assert 'EXPECTED_LINK_TARGET="${OPENFLOW_STAGE}/package"' in c_text and 'ln -sfn "${EXPECTED_LINK_TARGET}" "${PKG_LINK}"' in c_text and "rollback_stage" in c_text, \
        "common 集成脚本必须原子切换并校验 package/openflow-suite 符号链接，失败时回滚旧 stage"
# 内核 ABI 门禁：必须位于编译与收集之间，且失败必须终止 job；SFE 入口不得回流
abi_step = """      - name: 内核 ABI 门禁
        run: bash scripts/verify-kernel-abi.sh "$WORKSPACE/openwrt" postbuild

      - name: 收集并校验固件产物
"""

def validate_abi_step(text: str) -> None:
    assert text.count("      - name: 内核 ABI 门禁\n") == 1 and abi_step in text, \
        "“内核 ABI 门禁”步骤缺失、被加条件，或不在“收集并校验固件产物”之前"
    assert text.index("      - name: 编译固件\n") < text.index(abi_step), "“内核 ABI 门禁”必须在“编译固件”之后"
    assert "continue-on-error" not in text, "构建流程不得忽略失败"
    assert "sfe" not in text.lower(), "SFE 会破坏官方 kmod ABI，workflow 不得保留 SFE 选项或文案"

validate_abi_step(build_wf)
for label, bad_src in (
    ("删除 ABI 门禁步骤", build_wf.replace(abi_step, "      - name: 收集并校验固件产物\n", 1)),
    ("ABI 门禁附加 if 条件", build_wf.replace("      - name: 内核 ABI 门禁\n", "      - name: 内核 ABI 门禁\n        if: false\n", 1)),
    ("ABI 门禁附加 || true", build_wf.replace('" postbuild\n', '" postbuild || true\n', 1)),
    ("重新引入 enable_sfe", build_wf.replace("      upnp_policy:\n", "      enable_sfe:\n        type: boolean\n      upnp_policy:\n", 1)),
):
    assert bad_src != build_wf, f"负向样本未生效: {label}"
    try:
        validate_abi_step(bad_src)
    except AssertionError:
        continue
    raise AssertionError(f"门禁负向自测失败：未拦截 {label}")
print("✓ workflow 按 job 精确表达式/负向自测与跨仓 staging-go_meta 门禁校验通过")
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

echo "=== [3/5] 门禁 1：官方内核 ABI 基线自证 ==="
KERNEL_BASE="configs/kernel/official-25.12.2-filogic"
set_md5="$(config_set_vermagic "${KERNEL_BASE}.config.set")"
if [ "${set_md5}" != "${VERMAGIC_MEDIATEK_FILOGIC}" ]; then
  echo "ERROR: 官方 config.set 的 md5 ${set_md5} 不等于 vermagic ${VERMAGIC_MEDIATEK_FILOGIC}" >&2
  exit 1
fi
command -v zstd >/dev/null 2>&1 || { echo "ERROR: 缺少 zstd，无法校验内核 ABI 基线（请安装 zstd）" >&2; exit 1; }
python3 -B - <<'PY'
import hashlib
from pathlib import Path

d = Path("configs/kernel")
names = {f"official-25.12.2-filogic.{ext}" for ext in ("config", "config.set", "pahole.zst", "symvers.zst")}
listed = {}
for line in (d / "sha256sums").read_text(encoding="utf-8").splitlines():
    digest, name = line.split("  ", 1)
    listed[name] = digest
assert set(listed) == names, f"configs/kernel/sha256sums 清单异常: {sorted(listed)}"
assert {p.name for p in d.iterdir()} == names | {"sha256sums"}, "configs/kernel/ 存在未登记或缺失的文件"
for name, digest in listed.items():
    assert hashlib.sha256((d / name).read_bytes()).hexdigest() == digest, f"内核 ABI 基线损坏: {name}"
PY
# 强制覆盖 vermagic 只会掩盖 ABI 错位，禁止以任何形式回流
if grep -nE '> *vermagic|TOPDIR\)/vermagic|MKHASH' scripts/apply-defaults.sh; then
  echo "ERROR: scripts/apply-defaults.sh 重新引入了 vermagic 强制覆盖" >&2
  exit 1
fi
if grep -rnE --exclude=verify-repo.sh 'cp +\$\(TOPDIR\)/vermagic|CHAIN_EVENTS=y|--local-pkg.*sfe' scripts/ .github/workflows/; then
  echo "ERROR: 重新引入了 vermagic 强制覆盖或 CHAIN_EVENTS 内核改动" >&2
  exit 1
fi
echo "✓ 门禁 1 通过：官方 set 的 md5 等于 ${VERMAGIC_MEDIATEK_FILOGIC}，四份基线与 sha256sums 一致，无强制覆盖"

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
  'CONFIG_KERNEL_ARM_PMU=y' \
  'CONFIG_KERNEL_ARM_PMUV3=y' \
  'CONFIG_KERNEL_BPF_EVENTS=y' \
  'CONFIG_KERNEL_BPF_STREAM_PARSER=y' \
  'CONFIG_KERNEL_DEBUG_INFO_BTF=y' \
  'CONFIG_KERNEL_DEBUG_INFO_BTF_MODULES=y' \
  '# CONFIG_KERNEL_DEBUG_INFO_REDUCED is not set' \
  'CONFIG_KERNEL_FTRACE=y' \
  'CONFIG_KERNEL_KPROBES=y' \
  'CONFIG_KERNEL_KPROBE_EVENTS=y' \
  'CONFIG_KERNEL_MODULE_ALLOW_BTF_MISMATCH=y' \
  'CONFIG_KERNEL_NETKIT=y' \
  'CONFIG_KERNEL_PERF_EVENTS=y' \
  'CONFIG_KERNEL_XDP_SOCKETS=y' \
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
python3 -B - <<'PY'
import importlib.util
import re
from pathlib import Path

device = Path("configs/device.config").read_text(encoding="utf-8")
assert "25.12.1" not in device and "ImmortalWrt 25.12.2" in device, "configs/device.config 版本注释必须为 25.12.2"
enabled = "\n".join(Path(f"configs/{n}.config").read_text(encoding="utf-8") for n in ("platform", "device"))
for sym in ("kmod-usb-core", "kmod-usb3", "kmod-usb-storage", "kmod-nft-socket", "kmod-shortcut-fe", "kmod-shortcut-fe-cm", "mt7981-wo-firmware"):
    assert not re.search(rf"(?m)^CONFIG_PACKAGE_{re.escape(sym)}=[ym]$", enabled), f"configs/ 不得预装 {sym}"

dts = Path("boards/mt7981b-beeconmini-seed-ac2.dts").read_text(encoding="utf-8")
node = re.search(r"\n\trtl8373 \{\n(.*?)\n\t\};", dts, re.S)
assert node and 'compatible = "realtek,rtl8373";' in node.group(1), "DTS 缺少 rtl8373 节点"
assert "interrupt" not in node.group(1), "rtl8373 节点不得声明未使用的 GPIO6 中断"

spec = importlib.util.spec_from_file_location("board", Path("scripts/inject-ac2-board.py"))
board = importlib.util.module_from_spec(spec)
spec.loader.exec_module(board)
packages = re.search(r"DEVICE_PACKAGES := (.*)", board.FILOGIC_MK_BLOCK).group(1).split()
assert "kmod-bm-gsw" in packages and "mt7981-wo-firmware" not in packages, "DEVICE_PACKAGES 不得包含无 Wi-Fi 机型用不到的 WO 固件"
print("✓ DTS、DEVICE_PACKAGES 与 USB/WO 清理断言通过")
PY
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
grep -qF 'packet-steering.sh' scripts/apply-defaults.sh || {
  echo "ERROR: scripts/apply-defaults.sh 未安装 files/usr/libexec/platform/packet-steering.sh" >&2
  exit 1
}
for ps_rule in \
  '15100000\.ethernet' \
  'napi/mtk_eth-*' \
  'smp_affinity' \
  'rps_cpus' \
  'IFS= read -r comm'; do
  grep -qF "${ps_rule}" files/usr/libexec/platform/packet-steering.sh || {
    echo "ERROR: packet-steering.sh 缺少关键项: ${ps_rule}" >&2
    exit 1
  }
done
python3 - <<'PY'
import os, subprocess, tempfile
from pathlib import Path

script = Path("files/usr/libexec/platform/packet-steering.sh").resolve()
with tempfile.TemporaryDirectory() as td:
    root = Path(td)
    proc = root / "proc"
    sysfs = root / "sys"
    stub = root / "bin"
    stub.mkdir()
    tasklog = root / "taskset.log"
    ts = stub / "taskset"
    ts.write_text(f"#!/bin/sh\necho \"$*\" >> '{tasklog}'\n", encoding="utf-8")
    ts.chmod(0o755)

    (proc / "sys/net/core").mkdir(parents=True)
    (proc / "sys/net/core/rps_sock_flow_entries").write_text("32768\n", encoding="utf-8")
    (proc / "cpuinfo").write_text("processor\t: 0\nprocessor\t: 1\n", encoding="utf-8")
    (proc / "interrupts").write_text(
        " 76: 100 0 GICv3 229 Level 15100000.ethernet\n"
        " 77: 200 0 GICv3 230 Level 15100000.ethernet\n",
        encoding="utf-8",
    )
    for irq in ("76", "77"):
        d = proc / "irq" / irq
        d.mkdir(parents=True)
        (d / "smp_affinity").write_text("3\n", encoding="utf-8")
    for pid, name in (("324", "napi/mtk_eth-5"), ("325", "napi/mtk_eth-6")):
        d = proc / pid
        d.mkdir(parents=True)
        (d / "comm").write_text(name + "\n", encoding="utf-8")
    for iface in ("eth0", "eth0.6", "eth1"):
        q = sysfs / "class/net" / iface / "queues/rx-0"
        q.mkdir(parents=True)
        (q / "rps_cpus").write_text("2\n", encoding="utf-8")
        (q / "rps_flow_cnt").write_text("128\n", encoding="utf-8")

    env = dict(os.environ, PATH=f"{stub}:{os.environ.get('PATH', '')}", PROC_ROOT=str(proc), SYS_ROOT=str(sysfs))
    subprocess.run(["sh", str(script), "1"], check=True, env=env)
    assert (proc / "irq/76/smp_affinity").read_text().strip() == "1"
    assert (proc / "irq/77/smp_affinity").read_text().strip() == "2"
    assert (proc / "sys/net/core/rps_sock_flow_entries").read_text().strip() == "0"
    for iface in ("eth0", "eth0.6", "eth1"):
        assert (sysfs / "class/net" / iface / "queues/rx-0/rps_cpus").read_text().strip() == "0"
        assert (sysfs / "class/net" / iface / "queues/rx-0/rps_flow_cnt").read_text().strip() == "0"
    assert "-p -c 0 324" in tasklog.read_text() and "-p -c 1 325" in tasklog.read_text()

    # Mode 0 restores 0-1 affinity
    tasklog.unlink()
    subprocess.run(["sh", str(script), "0"], check=True, env=env)
    assert (proc / "irq/76/smp_affinity").read_text().strip() == "3"
    assert (proc / "irq/77/smp_affinity").read_text().strip() == "3"
    assert "-p -c 0-1 324" in tasklog.read_text() and "-p -c 0-1 325" in tasklog.read_text()

    # Missing RX IRQ must conservatively skip and NOT clear RPS
    (proc / "interrupts").write_text(" 76: 100 0 GICv3 229 Level 15100000.ethernet\n", encoding="utf-8")
    (sysfs / "class/net/eth0/queues/rx-0/rps_cpus").write_text("2\n", encoding="utf-8")
    subprocess.run(["sh", str(script), "1"], check=True, env=env)
    assert (sysfs / "class/net/eth0/queues/rx-0/rps_cpus").read_text().strip() == "2"

    # P2-18: Failing taskset must NOT clear RPS even when both IRQs & NAPI threads exist
    (proc / "interrupts").write_text(
        " 76: 100 0 GICv3 229 Level 15100000.ethernet\n"
        " 77: 200 0 GICv3 230 Level 15100000.ethernet\n",
        encoding="utf-8",
    )
    ts.write_text("#!/bin/sh\nexit 1\n", encoding="utf-8")
    ts.chmod(0o755)
    (sysfs / "class/net/eth0/queues/rx-0/rps_cpus").write_text("2\n", encoding="utf-8")
    subprocess.run(["sh", str(script), "1"], check=True, env=env)
    assert (sysfs / "class/net/eth0/queues/rx-0/rps_cpus").read_text().strip() == "2", \
        "taskset 失败时不得清空 RPS"
print("✓ packet-steering.sh 模拟 procfs/sysfs 分核、缺失保护与失败不回退断言通过")
PY
grep -qF 'msgstr "Turbo ACC"' scripts/integrate-turboacc.sh || {
  echo "ERROR: scripts/integrate-turboacc.sh 缺少 Turbo ACC 改名补丁" >&2
  exit 1
}
grep -qF 'patch-firewall-turboacc-ssot.py' scripts/patch-feeds.sh || {
  echo "ERROR: scripts/patch-feeds.sh 缺少 TurboACC/Firewall 单一真相源补丁调用" >&2
  exit 1
}
grep -qF 'turboacc/hw-flow-tproxy-warn' scripts/integrate-turboacc.sh || {
  echo "ERROR: scripts/integrate-turboacc.sh 缺少 hw_flow 与 TPROXY 冲突警示" >&2
  exit 1
}
python3 -B - <<'PY'
import importlib.util, subprocess, sys, tempfile
from pathlib import Path

spec = importlib.util.spec_from_file_location("fw_ssot", Path("scripts/patch-firewall-turboacc-ssot.py"))
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)

with tempfile.TemporaryDirectory() as td:
    fw_dir = Path(td) / "luci-app-firewall"
    zones = fw_dir / "htdocs/luci-static/resources/view/firewall/zones.js"
    zones.parent.mkdir(parents=True)
    zones.write_text("function f() {\n" + mod.OLD_FULLCONE_BLOCK + "\n" + mod.OLD_OFFLOAD_BLOCK + "\n}\n", encoding="utf-8")
    subprocess.run([sys.executable, "scripts/patch-firewall-turboacc-ssot.py", str(fw_dir)], check=True)
    # 二次执行必须幂等
    subprocess.run([sys.executable, "scripts/patch-firewall-turboacc-ssot.py", str(fw_dir)], check=True)
    out = zones.read_text(encoding="utf-8")
    assert mod.NEW_FULLCONE_BLOCK in out and mod.NEW_OFFLOAD_BLOCK in out
    assert out.count("o.readonly = true;") == 3
    assert "opensurge" not in out.lower(), "防火墙页公开文案不得出现内部组件名 OpenSurge"
assert "opensurge" not in Path("scripts/integrate-turboacc.sh").read_text(encoding="utf-8").lower().split("patches = [", 1)[1], \
    "Turbo ACC 页面公开文案不得出现内部组件名 OpenSurge"
print("✓ patch-firewall-turboacc-ssot.py 幂等修补与文案脱敏门禁通过")
PY
echo "✓ SEED AC2 配置与加速态校验通过"

echo "=== [4/5] 内核 ABI 门禁脚本离线正反向自测 ==="
for exe in scripts/verify-kernel-abi.sh scripts/abi_gate.py; do
  [ -x "${exe}" ] || { echo "ERROR: ${exe} 缺少可执行权限" >&2; exit 1; }
done
FULLCONE_PATCH="patches/fullconenat-nft/020-never-claim-ct-notifier-slot.patch"
grep -qxF "$(printf '+\t\tregister_ct_notifier_ret = -EBUSY;')" "${FULLCONE_PATCH}" || {
  echo "ERROR: ${FULLCONE_PATCH} 缺失或内容异常" >&2
  exit 1
}
python3 -B - <<'PY'
import os
import re
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(".").resolve()
BASE = ROOT / "configs/kernel/official-25.12.2-filogic"
env_text = (ROOT / "scripts/versions.env").read_text(encoding="utf-8")
VERMAGIC = re.search(r'^VERMAGIC_MEDIATEK_FILOGIC="(\w+)"', env_text, re.M).group(1)

def unzstd(path):
    return subprocess.run(["zstd", "-q", "-d", "-c", str(path)], check=True, stdout=subprocess.PIPE).stdout.decode()

baseline = unzstd(f"{BASE}.pahole.zst")
symvers = unzstd(f"{BASE}.symvers.zst")
config = Path(f"{BASE}.config").read_text(encoding="utf-8")
config_set = Path(f"{BASE}.config.set").read_text(encoding="utf-8")
assert "\n# pahole-version: v1.31\n" in baseline, "类型布局基线必须由 pahole 1.31 生成"
parts = re.split(r"(?m)^@@ (\w+) types=\d+\n", baseline)
dumps = dict(zip(parts[1::2], parts[2::2]))
MODS = [m for m in dumps if m != "vmlinux"]
assert len(MODS) == 8, f"基线模块数量异常: {MODS}"

def once(text, old, new):
    assert text.count(old) >= 1, f"自测样本未命中: {old[:60]!r}"
    return text.replace(old, new, 1)

def drop_type(text, name):
    out = re.sub(rf"(?ms)^struct {name} \{{\n.*?^\}}[^\n]*\n", "", text)
    assert out != text, f"自测样本未命中: struct {name}"
    return out

def shift_field(text, name):
    """把指定结构体第一个带偏移注释的字段后移 8 字节。"""
    m = re.search(rf"(?ms)^struct {name} \{{\n.*?^\}}", text)
    body, n = re.subn(r"/\*(\s+)0(\s+)(\d+) \*/", r"/*\g<1>8\g<2>\g<3> */", m.group(0), count=1)
    assert n == 1
    return text[: m.start()] + body + text[m.end():]

def thin(text):
    """删掉约 6% 的非必查类型，验证 95% 覆盖率下限。"""
    blocks = re.findall(r"(?ms)^(?:struct|union) \w+ \{\n.*?^\}[^\n]*\n", text)
    keep = [b for i, b in enumerate(blocks) if i % 16 or re.match(r"struct (net|net_device|sock|sk_buff|module|netns_ct|nf_conn) ", b)]
    return "\n".join(keep)

def gate(*args):
    return subprocess.run([sys.executable, "-B", str(ROOT / "scripts/abi_gate.py"), *map(str, args)], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)

with tempfile.TemporaryDirectory() as td:
    td = Path(td)
    (td / "base").write_text(baseline, encoding="utf-8")
    for name, text in dumps.items():
        (td / f"{name}.txt").write_text(text, encoding="utf-8")
    (td / "symvers").write_text(symvers, encoding="utf-8")

    def types_case(label, override, expect, version="v1.31", base="base"):
        args = []
        for name in dumps:
            path = td / f"{name}.txt"
            if name in override:
                path = td / f"{label}.{name}"
                if override[name] is not None:
                    path.write_text(override[name], encoding="utf-8")
            args.append(f"{name}={path}")
        return label, gate("types", "--pahole-version", version, "--baseline", td / base, *args), expect

    v, ct, nft = dumps["vmlinux"], dumps["nf_conntrack"], dumps["nf_tables"]
    (td / "base_missing").write_text(baseline[: baseline.index("@@ nft_socket ")], encoding="utf-8")
    (td / "base_count").write_text(re.sub(r"@@ nft_ct types=\d+", "@@ nft_ct types=9999", baseline), encoding="utf-8")
    extra = v + "\nstruct zz_vendor_only {\n\tint                        a;                    /*     0     4 */\n\n\t/* size: 4, cachelines: 1, members: 1 */\n};\n"
    cases = [
        ("identical", {}, None),
        ("extra_type_allowed", {"vmlinux": extra}, None),
        ("field_offset", {"vmlinux": shift_field(v, "net_device")}, "struct net_device 布局不一致"),
        ("module_field_offset", {"nf_tables": shift_field(nft, "nft_ctx")}, "nf_tables: struct nft_ctx 布局不一致"),
        ("field_type", {"nf_conntrack": once(ct, "struct nf_ct_event_notifier *", "struct atomic_notifier_head *")}, "布局不一致"),
        *[(f"missing_{n}", {s: drop_type(t, n) for s, t in dumps.items() if f"\nstruct {n} {{\n" in "\n" + t}, f"缺少必查类型 struct {n}")
          for n in ("net", "net_device", "sock", "sk_buff", "module", "netns_ct", "nf_conn")],
        ("coverage", {"vmlinux": thin(v)}, "覆盖率"),
        ("module_empty", {"nft_ct": "\n"}, "文件为空"),
        ("module_few", {"nft_ct": dumps["nft_ct"][: dumps["nft_ct"].index("\n}") ] + "\n};\n"}, "仅解析到 1 个类型"),
        ("file_missing", {"nf_nat": None}, "文件不存在"),
        ("truncated", {"nf_nat": dumps["nf_nat"].rstrip()[:-60]}, "未闭合"),
        ("garbage", {"nf_nat": "pahole: corrupted DWARF\n" + dumps["nf_nat"]}, "不是合法的 pahole 类型定义"),
    ]
    jobs = [lambda c=c: types_case(*c) for c in cases]
    jobs += [
        lambda: types_case("version", {}, "pahole 版本不一致", version="v1.30"),
        lambda: types_case("no_version", {}, "pahole 版本不一致", version=""),
        lambda: types_case("base_section", {}, "基线分段不完整", base="base_missing"),
        lambda: types_case("base_count", {}, "声明 9999", base="base_count"),
        lambda: ("arg_missing", gate("types", "--pahole-version", "v1.31", "--baseline", td / "base", f"vmlinux={td}/vmlinux.txt"), "缺少转储"),
    ]

    def file_case(cmd, label, text, expect, official):
        path = td / f"{cmd}.{label}"
        if text is not None:
            path.write_text(text, encoding="utf-8")
        return f"{cmd}/{label}", gate(cmd, official, path), expect

    allowed = config
    for old, new in (("CONFIG_RD_XZ=y", "# CONFIG_RD_XZ is not set"), ("CONFIG_DECOMPRESS_XZ=y\n", ""), ("r38135-0c4cd0f9920a", "r0-deadbeef"),
                     ("CONFIG_RUSTC_VERSION=0", "CONFIG_RUSTC_VERSION=109000\nCONFIG_RUSTC_HAS_UNNECESSARY_TRANSMUTES=y")):
        allowed = once(allowed, old, new)
    for label, text, expect in (
        ("identical", config, None),
        ("whitelist", allowed, None),
        ("btf_off", once(config, "CONFIG_DEBUG_INFO_BTF=y", "# CONFIG_DEBUG_INFO_BTF is not set"), "CONFIG_DEBUG_INFO_BTF: 官方 y，本次 n"),
        ("extra", config + "CONFIG_NF_CONNTRACK_CHAIN_EVENTS=y\n", "CONFIG_NF_CONNTRACK_CHAIN_EVENTS: 官方 n，本次 y"),
        ("gcc", once(config, "CONFIG_GCC_VERSION=140300", "CONFIG_GCC_VERSION=140200"), "CONFIG_GCC_VERSION"),
        ("rust_on", allowed + "CONFIG_RUST=y\n", "CONFIG_RUSTC_VERSION"),
        ("empty", "", "文件为空"),
        ("missing", None, "文件不存在"),
        ("short", "CONFIG_A=y\n", "低于下限"),
    ):
        jobs.append(lambda a=("config", label, text, expect, f"{BASE}.config"): file_case(*a))
    first = symvers.splitlines(keepends=True)
    for label, text, expect in (
        ("identical", "".join(reversed(first)), None),
        ("removed", "".join(first[1:]), "缺少 1，多出 0"),
        ("added", symvers + "0x00000000\tnf_conntrack_register_chain_notifier\tvmlinux\tEXPORT_SYMBOL_GPL\t\n", "缺少 0，多出 1"),
        ("export_type", once(symvers, "\tEXPORT_SYMBOL\t", "\tEXPORT_SYMBOL_GPL\t"), "缺少 1，多出 1"),
        ("empty", "", "文件为空"),
        ("missing", None, "文件不存在"),
        ("malformed", "oops\n" + symvers, "格式异常"),
    ):
        jobs.append(lambda a=("symvers", label, text, expect, td / "symvers"): file_case(*a))

    with ThreadPoolExecutor(max_workers=4) as pool:
        results = [f.result() for f in [pool.submit(j) for j in jobs]]
    for label, res, expect in results:
        if expect is None:
            assert res.returncode == 0, f"abi_gate 正向自测失败 {label}: {res.stdout}"
        else:
            assert res.returncode == 1 and expect in res.stdout and "Traceback" not in res.stdout, \
                f"abi_gate 负向自测失败 {label}: rc={res.returncode} {res.stdout[:800]}"
    neg = sum(1 for r in results if r[2])
    print(f"✓ abi_gate.py 自测通过（正向 {len(results) - neg} 项、负向 {neg} 项，均使用真实官方基线）")

    # 端到端：用假构建树实执行 verify-kernel-abi.sh，逐项破坏必须命中对应门禁
    repo = td / "repo"
    (repo / "configs").mkdir(parents=True)
    for rel in ("scripts", "patches", "configs/kernel"):
        shutil.copytree(ROOT / rel, repo / rel, ignore=shutil.ignore_patterns("__pycache__"))
    tree = td / "tree"
    ker = tree / "build_dir/target-aarch64_cortex-a53_musl/linux-mediatek_filogic"
    lin = ker / "linux-6.12.103"
    tgt = ker.parent / "root-mediatek/lib/modules/6.12.103"
    pkg = tree / "package/network/utils/fullconenat-nft/patches"
    src = ker / "fullconenat-nft-2023.05.17~07d93b62/src"
    images = tree / "bin/targets/mediatek/filogic"
    generic = tree / "target/linux/generic"
    for d in (lin, tgt, pkg, src, images, generic / "hack-6.12", tree / "target/linux/mediatek", tree / "include", tree / "staging_dir/host/bin"):
        d.mkdir(parents=True)
    (generic / "config-6.12").write_text("CONFIG_A=y\n", encoding="utf-8")
    (generic / "hack-6.12/100-ok.patch").write_text("ok\n", encoding="utf-8")
    rule = "\tgrep '=[ym]' $(LINUX_DIR)/.config.set | LC_ALL=C sort | $(MKHASH) md5 > $(LINUX_DIR)/.vermagic\n"
    (tree / "include/kernel-defaults.mk").write_text(rule, encoding="utf-8")
    git = ["git", "-C", str(tree), "-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"]
    subprocess.run(["git", "init", "-q", str(tree)], check=True)
    subprocess.run([*git, "add", "target", "include"], check=True)
    subprocess.run([*git, "commit", "-qm", "base"], check=True)
    head = subprocess.run([*git, "rev-parse", "HEAD"], check=True, stdout=subprocess.PIPE, text=True).stdout.strip()
    venv = repo / "scripts/versions.env"
    venv.write_text(re.sub(r'(?m)^IMMORTALWRT_COMMIT=".*"$', f'IMMORTALWRT_COMMIT="{head}"', env_text), encoding="utf-8")

    (tree / ".config").write_text("CONFIG_DWARVES=y\n", encoding="utf-8")
    (lin / ".config.set").write_text(config_set, encoding="utf-8")
    (lin / ".vermagic").write_text(VERMAGIC + "\n", encoding="utf-8")
    (lin / ".config").write_text(allowed, encoding="utf-8")
    (lin / "Module.symvers").write_text(symvers, encoding="utf-8")
    objs = {n: lin / ("vmlinux" if n == "vmlinux" else ("net/ipv4/netfilter/" if n == "nf_socket_ipv4" else "net/netfilter/") + n + ".ko") for n in dumps}
    for n, path in objs.items():
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(dumps[n], encoding="utf-8")
    pahole = tree / "staging_dir/host/bin/pahole"
    PAHOLE = '#!/bin/sh\nif [ "$1" = --version ]; then echo v1.31; exit 0; fi\n[ "$1 $2" = "-F dwarf" ] || exit 9\nexec cat "$3"\n'
    pahole.write_text(PAHOLE, encoding="utf-8")
    pahole.chmod(0o755)
    patch_name = "020-never-claim-ct-notifier-slot.patch"
    shutil.copy(ROOT / "patches/fullconenat-nft" / patch_name, pkg / patch_name)
    (src / "nft_ext_fullcone.c").write_text("register_ct_notifier_ret = -EBUSY;\n", encoding="utf-8")
    (tgt / "nft_fullcone.ko").write_bytes(b"\x7fELF\0nf_conntrack_unregister_notifier\0")
    manifest = images / "immortalwrt-mediatek-filogic-beeconmini_seed-ac2.manifest"
    manifest.write_text("kernel - 6.12.103\nkmod-nft-fullcone - 6.12.103.2023.05.17~07d93b62-r100\n", encoding="utf-8")

    def run(stage="postbuild"):
        return subprocess.run(["bash", str(repo / "scripts/verify-kernel-abi.sh"), str(tree), stage], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)

    for stage in ("prebuild", "postbuild"):
        res = run(stage)
        assert res.returncode == 0 and f"（{stage}）全部通过" in res.stdout, f"verify-kernel-abi.sh {stage} 正向自测失败:\n{res.stdout}"
    assert res.stdout.count("=== 门禁") == 6, "postbuild 必须执行门禁 2～7"

    bad_patch = generic / "hack-6.12/952-add-net-conntrack-events-support-multiple-registrant.patch"
    scenarios = [
        ("952 回流", bad_patch, "x\n", "门禁 2", "prebuild"),
        ("通用内核配置被改", generic / "config-6.12", "CONFIG_A=y\nCONFIG_NF_CONNTRACK_CHAIN_EVENTS=y\n", "门禁 2", "prebuild"),
        ("SFE 包启用", tree / ".config", "CONFIG_PACKAGE_kmod-shortcut-fe=y\n", "门禁 2", "prebuild"),
        ("vermagic 不符", lin / ".vermagic", "0" * 32 + "\n", "门禁 3", None),
        ("伪造 vermagic", lin / ".config.set", config_set + "CONFIG_FORGED=y\n", "门禁 3", None),
        ("强制覆盖规则", tree / "include/kernel-defaults.mk", "\tcp $(TOPDIR)/vermagic $(LINUX_DIR)/.vermagic\n", "门禁 3", None),
        ("内核配置漂移", lin / ".config", once(config, "CONFIG_DEBUG_INFO_BTF=y", "# CONFIG_DEBUG_INFO_BTF is not set"), "门禁 4", None),
        ("结构体错位", objs["vmlinux"], shift_field(v, "net_device"), "门禁 5", None),
        ("模块缺失", objs["nft_socket"], None, "门禁 5", None),
        ("pahole 版本不符", pahole, PAHOLE.replace("v1.31", "v1.30"), "门禁 5", None),
        ("pahole 崩溃", pahole, PAHOLE.replace("exec cat", "cat \"$3\"; exit 3; cat"), "门禁 5", None),
        ("符号减少", lin / "Module.symvers", "".join(first[1:]), "门禁 6", None),
        ("fullcone 为 r3", manifest, "kmod-nft-fullcone - 6.12.103.2023.05.17~07d93b62-r3\n", "门禁 7", None),
        ("020 未进固件", tgt / "nft_fullcone.ko", "nf_conntrack_register_notifier\0nf_conntrack_unregister_notifier\0", "门禁 7", None),
        ("020 未应用", src / "nft_ext_fullcone.c", "nf_conntrack_register_notifier();\n", "门禁 7", None),
        ("manifest 缺失", manifest, None, "门禁 7", None),
    ]
    for label, path, text, gate_name, stage in scenarios:
        backup = path.read_bytes() if path.exists() else None
        mode = path.stat().st_mode if path.exists() else None
        if text is None:
            path.unlink()
        else:
            path.write_text(text, encoding="utf-8")
        res = run(stage or "postbuild")
        failed = re.findall(r"^  - (门禁 \d)", res.stdout, re.M)
        assert res.returncode == 1 and failed == [gate_name] and "全部通过" not in res.stdout, \
            f"verify-kernel-abi.sh 负向自测失败 {label}: rc={res.returncode} 命中 {failed}\n{res.stdout[-1500:]}"
        if backup is None:
            path.unlink()
        else:
            path.write_bytes(backup)
            path.chmod(mode)
    assert run("prebuild").returncode == 0, "负向自测后环境未还原"
    print(f"✓ verify-kernel-abi.sh 端到端自测通过（正向 2 项、负向 {len(scenarios)} 项，均精确命中预期门禁）")

    # SFE 必须在任何网络或文件操作之前被拒绝
    for script, arg in (("integrate-turboacc.sh", "true"), ("assemble-config.sh", "true")):
        env = dict(os.environ, COMMON_LOCAL_DIR=str(td / "common"))
        (td / "common").mkdir(exist_ok=True)
        (td / "common/versions-common.env").write_text("", encoding="utf-8")
        (td / "blank").mkdir(exist_ok=True)
        res = subprocess.run(["bash", str(ROOT / "scripts" / script), str(td / "blank"), arg], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, env=env)
        assert res.returncode == 1 and "SFE" in res.stdout and not any((td / "blank").iterdir()), f"{script} 未拒绝 SFE: {res.stdout}"

    # 实执行 apply-defaults.sh 的注入段：锚点唯一、位置正确、可重复执行、锚点缺失即失败
    defaults = (ROOT / "scripts/apply-defaults.sh").read_text(encoding="utf-8")
    inject = re.search(r"python3 - include/kernel-defaults\.mk <<'PY'\n(.*?)\nPY\n", defaults, re.S).group(1)
    anchor = "\t$(SCRIPT_DIR)/package-metadata.pl kconfig $(TMP_DIR)/.packageinfo $(TOPDIR)/.config $(KERNEL_PATCHVER) > $(LINUX_DIR)/.config.override\n"
    mk = td / "kernel-defaults.mk"
    mk.write_text("define X\n" + anchor + "endef\n", encoding="utf-8")
    for _ in range(2):
        subprocess.run([sys.executable, "-c", inject, str(mk)], check=True)
    assert mk.read_text(encoding="utf-8") == "define X\n\tcat $(TOPDIR)/official-kernel.config >> $(LINUX_DIR)/.config.target\n" + anchor + "endef\n"
    for bad in ("define X\nendef\n", anchor * 2):
        mk.write_text(bad, encoding="utf-8")
        assert subprocess.run([sys.executable, "-c", inject, str(mk)], stderr=subprocess.DEVNULL).returncode != 0, "锚点异常时必须失败"
    print("✓ SFE 拒绝与官方内核配置注入段自测通过")
PY

echo "=== [5/5] GEB 分形文档同构门禁（L1 / L2 / L3） ==="
python3 - <<'PY'
from pathlib import Path

root = Path(".")
assert (root / "CLAUDE.md").is_file(), "缺少根目录 L1 CLAUDE.md"
l1_text = (root / "CLAUDE.md").read_text(encoding="utf-8")
for top_dir in (".github", "boards", "configs", "files", "patches", "scripts"):
    assert f"{top_dir}/" in l1_text, f"根目录 CLAUDE.md 未收录模块 {top_dir}/"
    assert (root / top_dir / "CLAUDE.md").is_file(), f"缺少 L2 文档: {top_dir}/CLAUDE.md"

l2_dirs = [root / ".github", root / "boards", root / "configs", root / "files", root / "patches", root / "scripts"]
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
    *sorted((root / "files/usr/libexec/platform").glob("*")),
]
for f in l3_files:
    head = "\n".join(f.read_text(encoding="utf-8").splitlines()[:10])
    for tag in ("[INPUT]:", "[OUTPUT]:", "[POS]:", "[PROTOCOL]:"):
        assert tag in head, f"L3 文件头缺少 {tag}: {f}"

print(f"✓ openwrt-ac2-25 GEB 同构门禁通过（校验 {len(l2_dirs)} 份 L2、{len(l3_files)} 份 L3）")
PY
