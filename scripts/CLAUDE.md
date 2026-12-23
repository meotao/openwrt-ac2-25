module: scripts/
level: L2
parent: ../CLAUDE.md
members:
  versions.env: SEED AC2 25.12 锁版锚点（COMMON_REF / BEECONMINI_PKGS_REF / 官方 ImmortalWrt 25.12.2 / TurboACC 6.12 / Filogic Vermagic）
  common-lib.sh: 公共仓路径解析（COMMON_LOCAL_DIR -> common/ -> ../openwrt-common）、vermagic 计算与通用内核树等于锁定 commit 的断言函数
  integrate-packages.sh: 集成锁定版 beeconmini-ac2-packages 三件套，并委托 openwrt-common 集成 MaoFan（--enable-ac2-rtlgsw）与可选 OpenFlow 套件
  integrate-turboacc.sh: 集成锁定提交版 TurboACC 6.12、精简中文菜单名为 Turbo ACC、注入唯一真相源与 TPROXY 硬件流卸载警示，还原官方通用内核树（无 952/953/613），并改用带 020 补丁、PKG_RELEASE=100 的官方 fullconenat-nft；拒绝启用 SFE
  inject-ac2-board.py: 向官方上游 ImmortalWrt (mediatek/filogic) 源码树幂等注入 AC2 4 处板级定义（DTS / filogic.mk / 02_network / platform.sh）
  patch-ac2-dts.py: 在 mt7981b-beeconmini-seed-ac2.dts /aliases 幂等注入 i2c0 = "/i2c_rtl8238b"
  patch-firewall-turboacc-ssot.py: 将 luci-app-firewall zones.js 中的 FullCone NAT 与 Flow Offloading 转为只读展示，收口至 Turbo ACC 单一真相源
  patch-feeds.sh: 执行 feeds update、调用 openwrt-common 公共 feeds 补丁与 TurboACC/Firewall 单一真相源只读护栏并执行 feeds install
  apply-defaults.sh: 调用 openwrt-common 公共默认态注入、安装 94-accel-defaults 与 platform/packet-steering.sh、注入官方上游 AC2 板级定义、修补 DTS，并把 configs/kernel/ 官方 set 合并进内核配置以自然生成 Filogic vermagic
  assemble-config.sh: 合成 platform + common-apps (+ private-openflow) + device 配置并执行 SEED AC2 正/反向门禁、BTF/DWARVES 断言与编译前 ABI 门禁 2
  verify-kernel-abi.sh: 内核 ABI 门禁入口，prebuild 校验源码树，postbuild 校验自然 vermagic、内核 .config、pahole 类型布局、Module.symvers 与 fullcone r100/020 补丁，任一失败即阻断收集与发布
  abi_gate.py: 门禁 4/5/6 的比对内核，并可由 pahole 转储生成类型布局基线（pack 子命令）
  collect-artifacts.sh: 收集并校验 SEED AC2 sysupgrade.bin 产物与元数据
  verify-repo.sh: 联动 openwrt-common 门禁并校验本仓语法、YAML、锁版、硬件三件套替换 bmgsw 配置、内核 ABI 基线自证与门禁正反向自测、GEB 同构
protocol: [PROTOCOL]: 变更时更新此头部，然后检查 CLAUDE.md
