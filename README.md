# BeeconMini SEED AC2 固件构建独立仓 — `openwrt-ac2-25`

> 独立固件构建仓，面向 **BeeconMini SEED AC2**（MT7981B + RTL8373，无 Wi-Fi，ImmortalWrt 25.12.1 / Linux 6.12.94 / APK），以 `beeconmini-ac2-packages` 硬件管理三件套全量替换官方 `bmgsw`。公共组件（MaoFan v1.3.0 补丁、OpenSurge v0.3.1 预置、OpenClash 预配置、IPv6 方案 A、双模软件源镜像池、KMS/UPnP/nlbwmon 调优）统一由 `meotao/openwrt-common` 锁定 SHA 引入。

## 核心特性

- **底层基线**：`BeeconMini/immortalwrt` `25.12.1` (`974af2e`，Linux `6.12.94` / `apk`)
- **硬件管理三件套**：`meotao/beeconmini-ac2-packages`（Linux 6.12 兼容 `kmod-bm-gsw` + 无云 `rtlgsw`/`bxplug` + 原生 LuCI 6 整合视图 + DTS 锁定 `i2c0 -> /i2c_rtl8238b`），禁用 `bmgsw`/`kmod-mdio-netlink` 与无 Wi-Fi 机型的 `wpad/hostapd/iw`
- **加速引擎**：Linux 6.12 锁版 **Turbo ACC**（纯软件流表卸载 `sw_flow=1/hw_flow=0` + BBR + Fullcone NAT，默认关闭 SFE）
- **公共组件**：`meotao/openwrt-common`（锁定 `COMMON_REF` 40 位 SHA，见 `scripts/versions.env`），支持 `enable_opensurge` / `ads_rule_preset` / `upnp_policy` 三项独立编译开关

## 本地门禁校验

```bash
bash scripts/verify-repo.sh
```
