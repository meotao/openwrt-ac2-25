module: files/
level: L2
parent: ../CLAUDE.md
members:
  etc/: SEED AC2 专属 rootfs 覆盖层（含 etc/uci-defaults/94-accel-defaults，公共 rootfs 已迁入 openwrt-common）
  usr/: SEED AC2 平台专属运行钩子目录（含 usr/libexec/platform/packet-steering.sh，实现 MT7981B TX→CPU0 / RX→CPU1 硬中断与 NAPI 跨核分离并关闭 RPS 跨核抖动）
protocol: [PROTOCOL]: 变更时更新此头部，然后检查 CLAUDE.md
