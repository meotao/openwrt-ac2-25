project: openwrt-ac2-25 - BeeconMini SEED AC2 专用官方 ImmortalWrt 25.12.2 独立固件构建仓（脱厂注入 AC2 板级定义 + beeconmini-ac2-packages + TurboACC 6.12 + openwrt-common）
stack: 官方 ImmortalWrt v25.12.2 (4fc16f29) + Linux 6.12.103 + APK + GitHub Actions + Bash + Python + OpenWrt Kconfig + TurboACC 6.12 + beeconmini-ac2-packages (kmod-bm-gsw 6.12 / rtlgsw / bxplug / LuCI 原生管理+诊断) + openwrt-common (MaoFan v1.3.4 / OpenFlow / OpenClash 备选)
directory:
  .github/: GitHub Actions 单机型编译与自动发布工作流（1 个子目录：workflows/）
  boards/: SEED AC2 板级设备树原件（mt7981b-beeconmini-seed-ac2.dts），由 inject-ac2-board.py 注入官方上游源码树
  configs/: SEED AC2 精简 Kconfig 配置（platform.config / device.config），构建期叠加 openwrt-common/configs/common-apps.config；kernel/ 存放官方 25.12.2 filogic 内核 ABI 基线
  files/: SEED AC2 专属加速默认态钩子（etc/uci-defaults/94-accel-defaults）
  patches/: 官方上游软件包的附加补丁（fullconenat-nft 永不占用 ctnetlink 通知槽）
  scripts/: 公共仓定位、硬件三件套集成、TurboACC 6.12 集成、上游板级注入与 DTS i2c0 补丁、Feeds/默认态/配置合成、内核 ABI 门禁、产物收集与门禁脚本
config:
  scripts/versions.env: 独立仓锁版锚点（COMMON_REF / BEECONMINI_PKGS_REF / 官方 ImmortalWrt 25.12.2 / TurboACC 6.12 / Filogic Vermagic）
  .github/workflows/build-firmware.yml: SEED AC2 25.12 门禁校验、编译后内核 ABI 门禁与自动发布工作流
  scripts/verify-kernel-abi.sh: 内核 ABI 门禁入口（官方 kmods 可安全复用的唯一依据）
  scripts/verify-repo.sh: 联动 openwrt-common 门禁与本仓静态/锁版/官方上游脱厂/硬件三件套/GEB 校验入口
