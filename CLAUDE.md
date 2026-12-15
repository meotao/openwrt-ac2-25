project: openwrt-ac2-25 - BeeconMini SEED AC2 专用 ImmortalWrt 25.12.1 独立固件构建仓（beeconmini-ac2-packages 全量替换 bmgsw + TurboACC 6.12 + openwrt-common）
stack: ImmortalWrt 25.12.1 (974af2e) + Linux 6.12.94 + APK + GitHub Actions + Bash + Python + OpenWrt Kconfig + TurboACC 6.12 + beeconmini-ac2-packages (kmod-bm-gsw 6.12 / rtlgsw / bxplug / LuCI 6 视图) + openwrt-common (MaoFan v1.3.0 / OpenSurge v0.3.1)
directory:
  .github/: GitHub Actions 单机型编译与自动发布工作流（1 个子目录：workflows/）
  configs/: SEED AC2 精简 Kconfig 配置（platform.config / device.config / sfe.config），构建期叠加 openwrt-common/configs/common-apps.config
  files/: SEED AC2 专属加速默认态钩子（etc/uci-defaults/94-accel-defaults）
  scripts/: 公共仓定位、硬件三件套集成、TurboACC 6.12 集成、AC2 DTS i2c0 补丁、Feeds/默认态/配置合成、产物收集与门禁脚本
config:
  scripts/versions.env: 独立仓锁版锚点（COMMON_REF / BEECONMINI_PKGS_REF / ImmortalWrt 25.12.1 / TurboACC 6.12 / Filogic Vermagic）
  .github/workflows/build-firmware.yml: SEED AC2 25.12 门禁校验与自动发布工作流
  scripts/verify-repo.sh: 联动 openwrt-common 门禁与本仓静态/锁版/硬件三件套替换 bmgsw/GEB 校验入口
