#!/usr/bin/env bash
# [INPUT]: 扫描 openwrt-ac2-25 独立仓 boards/、configs/、scripts/、files/、.github/workflows/、CLAUDE.md 及关联的 openwrt-common
# [OUTPUT]: 联动执行 openwrt-common 门禁 + 本仓语法、YAML、锁版、官方上游脱厂板级注入、SEED AC2 配置与 GEB 同构校验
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
    "bash scripts/integrate-packages.sh",
    "bash scripts/verify-repo.sh --skip-common",
    "enable_opensurge:",
    "ads_rule_preset:",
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
assert '$WORKSPACE/opensurge-router/inputs/sources.json' not in build_block, \
    "go_meta 禁止硬编码旧目录 $WORKSPACE/opensurge-router/inputs/sources.json"
assert 'rm -rf "$WORKSPACE/opensurge-router"' not in build_block, \
    "禁止无条件 rm -rf $WORKSPACE/opensurge-router"
assert 'realpath "$WORKSPACE/openwrt/package/opensurge"' in build_block, \
    "go_meta 必须通过 realpath $WORKSPACE/openwrt/package/opensurge 定位 OpenSurge sources.json"

common_dir = os.environ.get("COMMON_DIR", "").strip()
if common_dir:
    common_int = Path(common_dir) / "scripts/integrate-common-packages.sh"
    assert common_int.is_file(), f"缺少 {common_int}"
    c_text = common_int.read_text(encoding="utf-8")
    assert ".opensurge-router-stage" in c_text and ".openwrt-common-stage" in c_text, \
        "common 集成脚本必须使用带标记的独立 .opensurge-router-stage 暂存目录"
    assert 'EXPECTED_LINK_TARGET="${OPENSURGE_STAGE}/package/opensurge"' in c_text and 'ln -sfn "${EXPECTED_LINK_TARGET}" "${PKG_LINK}"' in c_text and "rollback_stage" in c_text, \
        "common 集成脚本必须原子切换并校验 package/opensurge 符号链接，失败时回滚旧 stage"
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
    *sorted((root / "files/usr/libexec/platform").glob("*")),
]
for f in l3_files:
    head = "\n".join(f.read_text(encoding="utf-8").splitlines()[:10])
    for tag in ("[INPUT]:", "[OUTPUT]:", "[POS]:", "[PROTOCOL]:"):
        assert tag in head, f"L3 文件头缺少 {tag}: {f}"

print(f"✓ openwrt-ac2-25 GEB 同构门禁通过（校验 {len(l2_dirs)} 份 L2、{len(l3_files)} 份 L3）")
PY
