#!/usr/bin/env python3
"""
[INPUT]: 接收单个参数 <openwrt_dir>，依赖仓库根目录下 boards/mt7981b-beeconmini-seed-ac2.dts
[OUTPUT]: 向官方上游 ImmortalWrt (mediatek/filogic) 源码树幂等注入 BeeconMini SEED AC2 全部 4 处板级定义（DTS、filogic.mk、02_network、platform.sh）
[POS]: scripts/ 的官方上游脱厂板级注入器，由 scripts/apply-defaults.sh 在 patch-ac2-dts.py 与 assemble-config.sh 之前调用
[PROTOCOL]: 变更时更新此头部，然后检查 CLAUDE.md
"""

import os
import shutil
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
SRC_DTS = REPO_ROOT / "boards" / "mt7981b-beeconmini-seed-ac2.dts"

FILOGIC_MK_BLOCK = """
define Device/beeconmini_seed-ac2
  DEVICE_VENDOR := BeeconMini
  DEVICE_MODEL := SEED AC2
  DEVICE_DTS := mt7981b-beeconmini-seed-ac2
  DEVICE_DTS_DIR := ../dts
  DEVICE_PACKAGES := kmod-fs-f2fs kmod-fs-ext4 mkf2fs e2fsprogs kmod-bm-gsw mt7981-wo-firmware
  IMAGE/sysupgrade.bin := sysupgrade-tar | append-metadata
endef
TARGET_DEVICES += beeconmini_seed-ac2
"""

NET_IFACE_ANCHOR = "\tbananapi,bpi-r3-mini|\\"
NET_IFACE_INJECT = "\tbeeconmini,seed-ac2|\\\n"

NET_MAC_ANCHOR = "\tbananapi,bpi-r3|\\"
NET_MAC_INJECT = (
    "\tbeeconmini,seed-ac2)\n"
    '\t\tlan_mac=$(mtd_get_mac_binary "art" 0x0)\n'
    '\t\twan_mac=$(macaddr_add "$lan_mac" 1)\n'
    "\t\t;;\n"
)

UPGRADE_DO_ANCHOR = "\t*)\n\t\tnand_do_upgrade"
UPGRADE_DO_INJECT = (
    "\tbeeconmini,seed-ac2)\n"
    '\t\tCI_KERNPART="kernel"\n'
    '\t\tCI_ROOTPART="rootfs"\n'
    '\t\tCI_DATAPART="rootfs_data"\n'
    '\t\temmc_do_upgrade "$1"\n'
    "\t\t;;\n"
)

UPGRADE_COPY_ANCHOR = "\tarcadyan,mozart|\\"
UPGRADE_COPY_INJECT = "\tbeeconmini,seed-ac2|\\\n"


def inject_dts(openwrt_dir: Path) -> None:
    if not SRC_DTS.is_file():
        raise SystemExit(f"ERROR: 缺少板级 DTS 源文件: {SRC_DTS}")
    dst = openwrt_dir / "target/linux/mediatek/dts/mt7981b-beeconmini-seed-ac2.dts"
    dst.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(SRC_DTS, dst)
    print(f"  ✓ [board 1/4] 已注入 AC2 DTS: {dst}")


def inject_filogic_mk(openwrt_dir: Path) -> None:
    mk = openwrt_dir / "target/linux/mediatek/image/filogic.mk"
    text = mk.read_text(encoding="utf-8")
    if "define Device/beeconmini_seed-ac2" in text:
        print(f"  [board 2/4] filogic.mk 已包含 beeconmini_seed-ac2，跳过")
        return
    if "TARGET_DEVICES +=" not in text:
        raise SystemExit(f"ERROR: filogic.mk 结构异常（未找到 TARGET_DEVICES +=）: {mk}")
    if not text.endswith("\n"):
        text += "\n"
    mk.write_text(text + FILOGIC_MK_BLOCK, encoding="utf-8")
    print(f"  ✓ [board 2/4] 已注入 beeconmini_seed-ac2 至 {mk}")


def inject_02_network(openwrt_dir: Path) -> None:
    net = openwrt_dir / "target/linux/mediatek/filogic/base-files/etc/board.d/02_network"
    text = net.read_text(encoding="utf-8")
    changed = False

    # 1. 接口映射：eth0 = LAN, eth1 = WAN
    if "beeconmini,seed-ac2|\\" not in text and "beeconmini,seed-ac2)\n\t\tucidef_set_interfaces_lan_wan" not in text:
        if NET_IFACE_ANCHOR not in text:
            raise SystemExit(f"ERROR: 02_network 缺少接口锚点 {NET_IFACE_ANCHOR!r}: {net}")
        text = text.replace(NET_IFACE_ANCHOR, NET_IFACE_INJECT + NET_IFACE_ANCHOR, 1)
        changed = True

    # 2. MAC 地址：从 SPI-NOR art 分区 0x0 读 LAN MAC，+1 作为 WAN MAC
    if 'mtd_get_mac_binary "art" 0x0' not in text or "beeconmini,seed-ac2)\n\t\tlan_mac=" not in text:
        if NET_MAC_ANCHOR not in text:
            raise SystemExit(f"ERROR: 02_network 缺少 MAC 锚点 {NET_MAC_ANCHOR!r}: {net}")
        text = text.replace(NET_MAC_ANCHOR, NET_MAC_INJECT + NET_MAC_ANCHOR, 1)
        changed = True

    if changed:
        net.write_text(text, encoding="utf-8")
        print(f"  ✓ [board 3/4] 已注入接口与 MAC 定义至 {net}")
    else:
        print(f"  [board 3/4] 02_network 已包含 beeconmini,seed-ac2，跳过")


def inject_platform_sh(openwrt_dir: Path) -> None:
    plat = openwrt_dir / "target/linux/mediatek/filogic/base-files/lib/upgrade/platform.sh"
    text = plat.read_text(encoding="utf-8")
    changed = False

    # 1. platform_do_upgrade(): eMMC 三分区升级（kernel / rootfs / rootfs_data）
    if 'CI_DATAPART="rootfs_data"' not in text or "beeconmini,seed-ac2)\n\t\tCI_KERNPART=" not in text:
        if UPGRADE_DO_ANCHOR not in text:
            raise SystemExit(f"ERROR: platform.sh 缺少升级锚点 {UPGRADE_DO_ANCHOR!r}: {plat}")
        text = text.replace(UPGRADE_DO_ANCHOR, UPGRADE_DO_INJECT + UPGRADE_DO_ANCHOR, 1)
        changed = True

    # 2. platform_copy_config(): emmc_copy_config（仅在 platform_copy_config 块内替换）
    copy_idx = text.find("platform_copy_config()")
    if copy_idx < 0:
        raise SystemExit(f"ERROR: platform.sh 缺少 platform_copy_config(): {plat}")
    head, tail = text[:copy_idx], text[copy_idx:]
    if "beeconmini,seed-ac2|\\" not in tail:
        if UPGRADE_COPY_ANCHOR not in tail:
            raise SystemExit(f"ERROR: platform_copy_config 缺少锚点 {UPGRADE_COPY_ANCHOR!r}: {plat}")
        tail = tail.replace(UPGRADE_COPY_ANCHOR, UPGRADE_COPY_INJECT + UPGRADE_COPY_ANCHOR, 1)
        text = head + tail
        changed = True

    if changed:
        plat.write_text(text, encoding="utf-8")
        print(f"  ✓ [board 4/4] 已注入 eMMC 升级与配置保留规则至 {plat}")
    else:
        print(f"  [board 4/4] platform.sh 已包含 beeconmini,seed-ac2，跳过")


def main() -> None:
    if len(sys.argv) < 2 or not os.path.isdir(sys.argv[1]):
        print("Usage: inject-ac2-board.py <openwrt_dir>", file=sys.stderr)
        sys.exit(1)
    openwrt_dir = Path(sys.argv[1]).resolve()
    inject_dts(openwrt_dir)
    inject_filogic_mk(openwrt_dir)
    inject_02_network(openwrt_dir)
    inject_platform_sh(openwrt_dir)


if __name__ == "__main__":
    main()
