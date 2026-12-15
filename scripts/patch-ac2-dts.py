#!/usr/bin/env python3
"""
[INPUT]: 接收单个参数 <mt7981b-beeconmini-seed-ac2.dts 路径>
[OUTPUT]: 在 AC2 设备树 /aliases 节点幂等注入 i2c0 = "/i2c_rtl8238b"，确保 RTL8238B i2c-gpio 确定性枚举为 /dev/i2c-0
[POS]: scripts/ 的 AC2 设备树补丁工具，由 scripts/apply-defaults.sh 调用
[PROTOCOL]: 变更时更新此头部，然后检查 CLAUDE.md
"""

import os
import re
import sys


def patch_dts(dts_path: str) -> None:
    with open(dts_path, encoding="utf-8") as f:
        text = f.read()

    if "i2c_rtl8238b" not in text:
        raise SystemExit(f"ERROR: DTS 缺少 i2c_rtl8238b 节点: {dts_path}")

    if re.search(r'\bi2c0\s*=\s*"/i2c_rtl8238b"\s*;', text):
        print(f"  [dts] i2c0 alias already present: {dts_path}")
        return

    if re.search(r'\bi2c0\s*=', text):
        raise SystemExit(f"ERROR: DTS 已存在其他 i2c0 alias 定义，拒绝覆盖: {dts_path}")

    # 优先追加到已有 aliases { ... }; 块内
    m_aliases = re.search(r'(\baliases\s*\{)', text)
    if m_aliases:
        insert_pos = m_aliases.end()
        patched = text[:insert_pos] + '\n\t\ti2c0 = "/i2c_rtl8238b";' + text[insert_pos:]
    else:
        m_root = re.search(r'(/\s*\{)', text)
        if not m_root:
            raise SystemExit(f"ERROR: DTS 未找到根节点 / {{: {dts_path}")
        insert_pos = m_root.end()
        patched = text[:insert_pos] + '\n\taliases {\n\t\ti2c0 = "/i2c_rtl8238b";\n\t};\n' + text[insert_pos:]

    with open(dts_path, "w", encoding="utf-8") as f:
        f.write(patched)

    if 'i2c0 = "/i2c_rtl8238b";' not in patched:
        raise SystemExit("ERROR: i2c0 alias 写入校验失败")
    print(f"  ✓ AC2 DTS i2c0 alias injected: {dts_path}")


if __name__ == "__main__":
    if len(sys.argv) < 2 or not os.path.isfile(sys.argv[1]):
        print("Usage: patch-ac2-dts.py <mt7981b-beeconmini-seed-ac2.dts>", file=sys.stderr)
        sys.exit(1)
    patch_dts(sys.argv[1])
