# BeeconMini SEED AC2 固件构建独立仓 — `openwrt-ac2-25`

> 独立固件构建仓，面向 **BeeconMini SEED AC2**（MT7981B 双核 + 1024MB RAM + RTL8373 8 口 2.5G/PoE，无内置 Wi-Fi，官方上游 **ImmortalWrt 25.12.2 / Linux 6.12.103 / APK**），以 `beeconmini-ac2-packages` 硬件管理三件套全量替换 `bmgsw`。公共组件（MaoFan v1.3.4 补丁、OpenFlow 套件集成、OpenClash 备选预配置、IPv6 方案 A、双模软件源镜像池、KMS/UPnP/nlbwmon/ttyd 调优）统一由 `meotao/openwrt-common` 锁定 SHA 引入。

## 核心特性

- **底层基线**：官方 `immortalwrt/immortalwrt` `v25.12.2`（Linux `6.12.103` / `apk`），通过 `scripts/inject-ac2-board.py` 静态注入 SEED AC2 4 处板级定义（脱厂独立维护）
- **硬件管理三件套**：`meotao/beeconmini-ac2-packages`（Linux 6.12 兼容 `kmod-bm-gsw` + 无云 `rtlgsw`/`bxplug` + 低 fork 单次 `awk` `csdp_update_sta_info` + 原生 LuCI **7 整合视图**含网络诊断 + DTS 锁定 `i2c0 -> /i2c_rtl8238b`），禁用 `bmgsw`/`kmod-mdio-netlink` 与无 Wi-Fi 机型的 `wpad/hostapd/iw`
- **加速引擎与中断分核**：Linux 6.12 锁版 **Turbo ACC**（纯软件流表卸载 `sw_flow=1/hw_flow=0` + BBR + Fullcone NAT；SFE 因破坏官方 kmod ABI 已停用）+ 平台专属 `/usr/libexec/platform/packet-steering.sh`（MT7981B TX→CPU0 / RX→CPU1 硬中断与 NAPI 固定分核，关闭 RPS 跨核抖动）
- **公共组件**：`meotao/openwrt-common`（锁定 `COMMON_REF` 40 位 SHA，见 `scripts/versions.env`），支持 `enable_openflow` / `upnp_policy` 独立编译开关与 `self-hosted` / `ubuntu-22.04` 双轨构建

## 本地门禁校验

```bash
bash scripts/verify-repo.sh
```
