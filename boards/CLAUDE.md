module: boards/
level: L2
parent: ../CLAUDE.md
members:
  mt7981b-beeconmini-seed-ac2.dts: BeeconMini SEED AC2 设备树（取自 BeeconMini/immortalwrt@974af2e3，已移除 rtl8373 未使用的 GPIO6 中断属性，构建期由 scripts/inject-ac2-board.py 注入官方 ImmortalWrt 25.12.2 源码树并由 patch-ac2-dts.py 锁定 i2c0）
protocol: [PROTOCOL]: 变更时更新此头部，然后检查 CLAUDE.md
