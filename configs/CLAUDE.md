module: configs/
level: L2
parent: ../CLAUDE.md
members:
  platform.config: MediaTek Filogic 平台基础 Kconfig（DSA）
  device.config: SEED AC2 设备差异配置（bmgsw、TurboACC 6.12、无 Wi-Fi 剥离 wpad/hostapd/iw、官方内核 BTF 等 14 项对齐）
  kernel/: 官方 25.12.2 mediatek/filogic 内核 ABI 基线目录，含 sha256sums 与四份 official-25.12.2-filogic 基线：.config.set（vermagic 输入）、.config 与 .symvers.zst（取自官方 SDK 内核树）、.pahole.zst（官方 SDK 自带 pahole 1.31 对官方 kernel-debug 的 vmlinux 与 8 个 netfilter 模块的全类型转储，文件头记录版本与来源）
protocol: [PROTOCOL]: 变更时更新此头部，然后检查 CLAUDE.md
