module: scripts/
level: L2
parent: ../CLAUDE.md
members:
  versions.env: SEED AC2 25.12 锁版锚点（COMMON_REF / BEECONMINI_PKGS_REF / 官方 ImmortalWrt 25.12.2 / TurboACC 6.12 / Filogic Vermagic）
  common-lib.sh: 公共仓路径解析辅助函数（COMMON_LOCAL_DIR -> common/ -> ../openwrt-common）
  integrate-packages.sh: 集成锁定版 beeconmini-ac2-packages 三件套，并委托 openwrt-common 集成 MaoFan（--enable-ac2-rtlgsw）与可选 OpenFlow 套件
  integrate-turboacc.sh: 集成锁定提交版 TurboACC 6.12、精简中文菜单名为 Turbo ACC、注入唯一真相源与 TPROXY 硬件流卸载警示并清理冲突 fullconenat 包
  inject-ac2-board.py: 向官方上游 ImmortalWrt (mediatek/filogic) 源码树幂等注入 AC2 4 处板级定义（DTS / filogic.mk / 02_network / platform.sh）
  patch-ac2-dts.py: 在 mt7981b-beeconmini-seed-ac2.dts /aliases 幂等注入 i2c0 = "/i2c_rtl8238b"
  patch-firewall-turboacc-ssot.py: 将 luci-app-firewall zones.js 中的 FullCone NAT 与 Flow Offloading 转为只读展示，收口至 Turbo ACC 单一真相源
  patch-feeds.sh: 执行 feeds update、调用 openwrt-common 公共 feeds 补丁与 TurboACC/Firewall 单一真相源只读护栏并执行 feeds install
  apply-defaults.sh: 调用 openwrt-common 公共默认态注入、安装 94-accel-defaults 与 platform/packet-steering.sh、注入官方上游 AC2 板级定义、修补 DTS 并锁定 Filogic Vermagic
  assemble-config.sh: 合成 platform + common-apps (+ private-openflow) + device (+ sfe) 配置并执行 SEED AC2 正/反向门禁断言
  collect-artifacts.sh: 收集并校验 SEED AC2 sysupgrade.bin 产物与元数据
  verify-repo.sh: 联动 openwrt-common 门禁并校验本仓语法、YAML、锁版、硬件三件套替换 bmgsw 配置与 GEB 同构
protocol: [PROTOCOL]: 变更时更新此头部，然后检查 CLAUDE.md
