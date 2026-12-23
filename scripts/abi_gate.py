#!/usr/bin/env python3
"""
[INPUT]: 子命令 pack / types / config / symvers；依赖 pahole 文本转储、内核 .config 与 Module.symvers（均为已解压的普通文件）
[OUTPUT]: pack 生成带 pahole 版本与来源记录的类型布局基线；其余子命令逐项比对官方基线与本次构建，任何差异、缺失、空解析或数量异常均以非零码退出
[POS]: scripts/ 的内核 ABI 比对内核，由 verify-kernel-abi.sh 调用（门禁 4/5/6），并由 verify-repo.sh 做离线正反向自测
[PROTOCOL]: 变更时更新此头部，然后检查 CLAUDE.md
"""

import argparse
import re
import sys
from pathlib import Path

MODULES = (
    "nf_conntrack",
    "nf_tables",
    "nf_conntrack_netlink",
    "nf_flow_table",
    "nf_nat",
    "nf_socket_ipv4",
    "nft_ct",
    "nft_socket",
)
SECTIONS = ("vmlinux",) + MODULES
MUST_TYPES = ("net", "net_device", "sock", "sk_buff", "module", "netns_ct", "nf_conn")
MIN_TYPES = {"vmlinux": 5000}  # 官方 6808
MIN_MODULE_TYPES = 300  # 官方 8 个模块最少 586
MIN_COVERAGE = 0.95
MIN_CONFIG = 2000  # 官方约 2700 项已启用
MIN_SYMVERS = 10000  # 官方 14633

# 门禁 4 白名单：initramfs 解压开关 + 编译器版本字符串。GCC_VERSION / PAHOLE_VERSION 与官方同版，不放行。
CONFIG_WHITELIST = {
    "CONFIG_RD_XZ": "官方额外构建 initramfs 才开启的解压支持",
    "CONFIG_DECOMPRESS_XZ": "由 RD_XZ 派生",
    "CONFIG_CC_VERSION_TEXT": "GCC 版本字符串，仅 OpenWrt revision 不同",
}
# 构建机 PATH 中若有 rustc，Kconfig 会记录其版本；仅在双方均未启用 CONFIG_RUST 时放行。
RUSTC_WHITELIST = re.compile(r"CONFIG_RUSTC_(VERSION|LLVM_VERSION|VERSION_TEXT|HAS_[A-Z0-9_]+)")

BASELINE_MAGIC = "# abi-baseline: 1"
SECTION_RE = re.compile(r"@@ ([a-z0-9_]+) types=(\d+)")
TYPE_RE = re.compile(r"(struct|union|enum|class) ([A-Za-z_]\w*) \{")


class GateError(Exception):
    """门禁失败（fail-closed）。"""


def read_text(path) -> str:
    p = Path(path)
    if not p.is_file():
        raise GateError(f"文件不存在: {p}")
    text = p.read_text(encoding="utf-8", errors="strict")
    if not text.strip():
        raise GateError(f"文件为空: {p}")
    return text


def parse_types(text: str, label: str) -> dict:
    """解析 pahole 转储为 {类型: [定义...]}；块外出现任何未知内容或块未闭合都视为失败。"""
    types = {}
    key, body = None, []
    for number, line in enumerate(text.splitlines(), 1):
        if key is None:
            if not line.strip():
                continue
            m = TYPE_RE.match(line)
            if not m:
                raise GateError(f"{label}: 第 {number} 行不是合法的 pahole 类型定义: {line[:80]!r}")
            key, body = f"{m.group(1)} {m.group(2)}", [line]
            if line.rstrip().endswith(";"):
                types.setdefault(key, []).append("\n".join(body))
                key = None
            continue
        if TYPE_RE.match(line):
            raise GateError(f"{label}: 第 {number} 行类型 {key} 未闭合")
        body.append(line.rstrip())
        if line.startswith("}"):
            types.setdefault(key, []).append("\n".join(body))
            key = None
    if key is not None:
        raise GateError(f"{label}: 文件被截断，类型 {key} 未闭合")
    for bodies in types.values():
        bodies.sort()
    return types


def check_count(label: str, count: int) -> None:
    floor = MIN_TYPES.get(label, MIN_MODULE_TYPES)
    if count < floor:
        raise GateError(f"{label}: 仅解析到 {count} 个类型，低于下限 {floor}（转储为空或不完整）")


def parse_baseline(text: str) -> tuple:
    lines = text.split("\n")
    if lines[0] != BASELINE_MAGIC:
        raise GateError("类型布局基线格式无法识别")
    meta, sections, name, start = {}, {}, None, 0
    declared = {}
    for i, line in enumerate(lines[1:], 1):
        if name is None and line.startswith("# "):
            k, sep, v = line[2:].partition(": ")
            if sep:
                meta[k] = v
            continue
        m = SECTION_RE.fullmatch(line)
        if m:
            if name is not None:
                sections[name] = "\n".join(lines[start:i])
            name, start = m.group(1), i + 1
            if name in declared:
                raise GateError(f"基线分段重复: {name}")
            declared[name] = int(m.group(2))
    if name is not None:
        sections[name] = "\n".join(lines[start:])
    if tuple(sorted(sections)) != tuple(sorted(SECTIONS)):
        raise GateError(f"基线分段不完整: {sorted(sections)}")
    parsed = {}
    for sec, body in sections.items():
        parsed[sec] = parse_types(body, f"基线/{sec}")
        check_count(sec, len(parsed[sec]))
        if len(parsed[sec]) != declared[sec]:
            raise GateError(f"基线/{sec}: 声明 {declared[sec]} 个类型，实际 {len(parsed[sec])}")
    return meta, parsed


def parse_dumps(pairs) -> dict:
    dumps = {}
    for pair in pairs:
        name, sep, path = pair.partition("=")
        if not sep or name not in SECTIONS or name in dumps:
            raise GateError(f"转储参数无效或重复: {pair}")
        dumps[name] = path
    missing = [s for s in SECTIONS if s not in dumps]
    if missing:
        raise GateError(f"缺少转储: {missing}")
    return dumps


def cmd_pack(args) -> None:
    dumps = parse_dumps(args.dumps)
    out = [BASELINE_MAGIC, f"# pahole-version: {args.pahole_version}"]
    for note in args.note:
        if ": " not in note:
            raise GateError(f"--note 必须为 'key: value': {note}")
        out.append(f"# {note}")
    for sec in SECTIONS:
        text = read_text(dumps[sec])
        types = parse_types(text, sec)
        check_count(sec, len(types))
        out.append(f"@@ {sec} types={len(types)}")
        out.append(text.strip("\n"))
    content = "\n".join(out) + "\n"
    parse_baseline(content)
    Path(args.output).write_text(content, encoding="utf-8")
    print(f"✓ 已生成类型布局基线: {args.output}")


def first_diff(a: list, b: list) -> str:
    left, right = "\n".join(a).split("\n"), "\n".join(b).split("\n")
    for x, y in zip(left, right):
        if x != y:
            return f"官方 {' '.join(x.split())!r} ≠ 本次 {' '.join(y.split())!r}"
    return f"行数不同: 官方 {len(left)}，本次 {len(right)}"


def cmd_types(args) -> None:
    dumps = parse_dumps(args.dumps)
    meta, base = parse_baseline(read_text(args.baseline))
    if not args.pahole_version or meta.get("pahole-version") != args.pahole_version:
        raise GateError(
            f"pahole 版本不一致: 基线 {meta.get('pahole-version')!r}，本次 {args.pahole_version!r}；禁止跨版本比对"
        )
    errors, seen = [], set()
    for sec in SECTIONS:
        try:
            ours = parse_types(read_text(dumps[sec]), sec)
            check_count(sec, len(ours))
        except GateError as exc:
            errors.append(str(exc))
            continue
        official = base[sec]
        common = official.keys() & ours.keys()
        coverage = len(common) / len(official)
        changed = sorted(k for k in common if official[k] != ours[k])
        print(
            f"  {sec}: 官方 {len(official)} / 本次 {len(ours)} / 共有 {len(common)}"
            f"（覆盖 {coverage:.2%}），布局差异 {len(changed)}"
        )
        if coverage < MIN_COVERAGE:
            errors.append(f"{sec}: 共有类型覆盖率 {coverage:.2%} 低于 {MIN_COVERAGE:.0%}")
        for k in changed[:10]:
            errors.append(f"{sec}: {k} 布局不一致，{first_diff(official[k], ours[k])}")
        if len(changed) > 10:
            errors.append(f"{sec}: 另有 {len(changed) - 10} 个类型布局不一致")
        for name in MUST_TYPES:
            key = f"struct {name}"
            if key in official:
                if key in ours:
                    seen.add(name)
                else:
                    errors.append(f"{sec}: 缺少必查类型 {key}")
    for name in MUST_TYPES:
        if name not in seen:
            errors.append(f"必查类型 struct {name} 未在任何对象中完成比对")
    if errors:
        raise GateError("\n".join(errors))
    print(f"✓ 类型布局与官方完全一致（pahole {args.pahole_version}，{len(SECTIONS)} 个对象）")


def parse_config(path) -> dict:
    result = {}
    for line in read_text(path).splitlines():
        m = re.match(r"(CONFIG_\w+)=(.*)$", line)
        if m:
            result[m.group(1)] = m.group(2)
        elif line.strip() and not line.startswith("#"):
            raise GateError(f"{path}: 无法解析的配置行: {line[:80]!r}")
    if len(result) < MIN_CONFIG:
        raise GateError(f"{path}: 仅解析到 {len(result)} 项配置，低于下限 {MIN_CONFIG}")
    return result


def cmd_config(args) -> None:
    official, ours = parse_config(args.official), parse_config(args.ours)
    rust_off = "CONFIG_RUST" not in official and "CONFIG_RUST" not in ours
    errors, hits = [], 0
    for key in sorted(official.keys() | ours.keys()):
        a, b = official.get(key, "n"), ours.get(key, "n")
        if a == b:
            continue
        reason = CONFIG_WHITELIST.get(key)
        if reason is None and rust_off and RUSTC_WHITELIST.fullmatch(key):
            reason = "构建机 rustc 版本记录，双方均未启用 CONFIG_RUST"
        if reason is None:
            errors.append(f"{key}: 官方 {a}，本次 {b}")
        else:
            hits += 1
            print(f"  白名单命中 {key}: 官方 {a}，本次 {b}（{reason}）")
    if errors:
        raise GateError("内核 .config 与官方不一致:\n" + "\n".join(errors[:60]) + f"\n共 {len(errors)} 项")
    print(f"✓ 内核 .config 与官方一致（官方 {len(official)} 项，白名单命中 {hits} 项）")


def parse_symvers(path) -> set:
    result = set()
    for number, line in enumerate(read_text(path).splitlines(), 1):
        fields = line.split("\t")
        if len(fields) != 5 or not fields[1] or not fields[2] or not fields[3].startswith("EXPORT_SYMBOL"):
            raise GateError(f"{path}: 第 {number} 行格式异常: {line[:80]!r}")
        result.add(tuple(fields))
    if len(result) < MIN_SYMVERS:
        raise GateError(f"{path}: 仅解析到 {len(result)} 个导出符号，低于下限 {MIN_SYMVERS}")
    return result


def cmd_symvers(args) -> None:
    official, ours = parse_symvers(args.official), parse_symvers(args.ours)
    missing, extra = sorted(official - ours), sorted(ours - official)
    if missing or extra:
        lines = [f"缺少 {' '.join(x[1:4])}" for x in missing[:20]] + [f"多出 {' '.join(x[1:4])}" for x in extra[:20]]
        raise GateError(f"Module.symvers 与官方不一致（缺少 {len(missing)}，多出 {len(extra)}）:\n" + "\n".join(lines))
    print(f"✓ Module.symvers 与官方一致（{len(official)} 个符号，含所属模块、导出类型与命名空间）")


def main() -> int:
    parser = argparse.ArgumentParser(description="内核 ABI 比对（fail-closed）")
    sub = parser.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("pack", help="由 pahole 转储生成官方基线")
    p.add_argument("--pahole-version", required=True)
    p.add_argument("--note", action="append", default=[])
    p.add_argument("--output", required=True)
    p.add_argument("dumps", nargs="+", metavar="NAME=FILE")
    p.set_defaults(func=cmd_pack)
    p = sub.add_parser("types", help="门禁 5：全类型逐字段比对")
    p.add_argument("--pahole-version", required=True)
    p.add_argument("--baseline", required=True)
    p.add_argument("dumps", nargs="+", metavar="NAME=FILE")
    p.set_defaults(func=cmd_types)
    for name, func in (("config", cmd_config), ("symvers", cmd_symvers)):
        p = sub.add_parser(name)
        p.add_argument("official")
        p.add_argument("ours")
        p.set_defaults(func=func)
    args = parser.parse_args()
    try:
        args.func(args)
    except (GateError, OSError, UnicodeDecodeError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
