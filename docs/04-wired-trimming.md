# 04. 纯有线专项精简评估与 24×7 低功耗稳定性设计

## 一、无线移除可行性与硬件安全边界审计

后羿 RE-CS-03 在本项目中**完全不使用 Wi-Fi**。但高通 IPQ5018 平台内部子系统耦合紧密，盲目删改内核补丁或设备树极易引发内核崩溃或有线网口初始化失败。我们对每一个相关组件做了依赖树与硬件耦合度审计：

### 1. 可以安全移除的纯无线软件包（Wired NSS 版已全部移除）
经在 Ubuntu 24.04 构建环境中实际执行 `make defconfig` 与依赖审计验证，`kmod-qca-ssdk`、`kmod-qca-nss-dp`、`kmod-qca-nss-drv`、`kmod-qca-nss-ecm` **对 Linux 802.11 协议栈没有任何编译或运行时反向依赖**（注：`kmod-qca-nss-ecm` 仅打开了 `NSS_DRV_WIFI_ENABLE` 编译宏符号，并不依赖 `kmod-mac80211` 或 `kmod-ath11k`）。以下组件在 **Wired NSS (`configs/wired.config`)** 中安全移除：

| 移除类别 | 具体软件包名 | 移除收益 |
| :--- | :--- | :--- |
| **无线网卡驱动** | `kmod-ath11k-ahb`, `kmod-ath11k`, `kmod-ath11k-pci`, `kmod-ath10k` | 不驱动射频基带与 PCIe QCN6102，降低整机发热与空闲功耗，消除 `ath11k` 固件崩溃/内存泄漏隐患 |
| **802.11 协议栈** | `kmod-mac80211`, `kmod-cfg80211` | 减少内核常驻模块内存占用与无线 netlink/热插拔开销 |
| **无线固件与规则库** | `ath11k-firmware-ipq5018`, `ath11k-firmware-qcn6122`, `wireless-regdb`, `ipq-wifi-*` | 节省数 MiB 固件体积与 `/lib/firmware` 内存映射 |
| **无线守护进程与漫游** | `wpad-openssl` / `wpad-*`, `hostapd-common`（含 WPA3 认证、802.11r/k/v 漫游、802.11s Mesh） | 消除 `hostapd`/`wpa_supplicant` 常驻进程与后台扫描 |
| **无线配置工具** | `iw`, `iw-full` | 清理无用工具；未加载 `mac80211` 时系统不生成 `/etc/config/wireless`，LuCI 自动隐藏“网络 → 无线”菜单 |

> 注：`libiwinfo` / `rpcd-mod-iwinfo` 若被 `luci-base` 作为轻量级元数据可选库引用，在无 `/sys/class/ieee80211` 设备时不会启动任何后台进程，也不会显示无线菜单，无需强行破坏 `luci-base` 标准依赖链。

### 2. 严禁移除或篡改的底层共用组件（红线清单）
以下内容在 **Standard NSS** 与 **Wired NSS** 两个版本中**均原样保留，绝不触碰**：
1. **设备树（`ipq5018-re-cs-03.dts` / `ipq5018.dtsi` / `ipq5018-ess.dtsi`）**：保留全部 `q6v5_wcss`、`reserved-memory`、GCC 时钟控制器、TLMM 引脚复用、`mdio0`/`mdio1`、`uniphy`、`ess-switch`、`dp1`/`dp2` 节点。不通过激进删减 DTS `reserved-memory` 去“抠”几十 MB 内存（512 MiB DDR3 在纯有线模式下空闲内存高达 300+ MiB，删改 Q6 预留内存反而可能引发 TrustZone / SCM 内存保护异常）。
2. **远程处理器与高通 SCM 框架**：内核内置的 `qcom_q6v5_mpd`、`qcom_scm`、`smem`、`smp2p` 等驱动保持内核默认配置，不拆改。
3. **eMMC `0:ART` 校准分区**：绝不在脚本或升级逻辑中擦写 `0:ART`，确保硬件出厂无线校准数据与 MAC 地址永久完好（日后若需恢复带 Wi-Fi 固件随时可用）。
4. **电源管理寄存器**：不写入任何未经高通手册验证的 PHY/PCIe/PMIC 寄存器操作。

---

## 二、双版本递进验证策略（Standard NSS → Wired NSS）

| 版本 | 配置文件 | 定位与无线策略 | 适用阶段 |
| :--- | :--- | :--- | :--- |
| **Standard NSS**（标准兼容版） | `configs/base.config` + `configs/standard.config` | 保留 `kmod-ath11k-ahb`、`ath11k-firmware-*`、`wpad-openssl`，但通过 `99-houyi-wifi-default-off` 与 `zz-houyi-70-wifi-off` **首次启动强制默认 `disabled=1` 关闭射频** | **首选首刷验证版**：先确认引导、分区、有线 WAN/LAN、NSS 加速、PassWall、Tailscale 完全正常 |
| **Wired NSS**（纯有线精简版） | `configs/base.config` + `configs/wired.config` | 彻底剔除 `ath11k` / `mac80211` / `cfg80211` / `wpad` / 无线固件，纯有线零射频后台 | **长期 24×7 生产运行目标版**：在 Standard NSS 验证通过后，直接通过 LuCI / `sysupgrade` 平滑升级切换 |

---

## 三、24×7 长期稳定与低功耗优化逐项落地清单

本固件未添加任何虚假的“跑分内核参数”，所有优化均针对长期无人值守稳定性与保护 eMMC 寿命设计：

| 优化项 | 落地位置 | 具体措施 |
| :--- | :--- | :--- |
| **1. 无线射频默认关闭** | `files/standard/...` / `wired.config` | Standard 版默认 `disabled='1'`；Wired 版物理无无线驱动加载 |
| **2. 剔除 Lean 默认冗余常驻服务** | `configs/base.config` + `zz-houyi-60-services` | 移除 `luci-app-upnp` (`miniupnpd`)、`luci-app-ddns`、`luci-app-nlbwmon`（高频写盘统计）、`luci-app-vsftpd`、`luci-app-vlmcsd`、`luci-app-autoreboot`、`luci-app-ssr-plus`、`luci-app-turboacc`、`luci-app-wol`、`luci-app-accesscontrol`、`automount`、`coremark` |
| **3. 杜绝频繁写入 eMMC** | `zz-houyi-10-system` | 系统日志仅保存在 RAM 环形缓冲区（`log_size='256'` KiB，显式 `delete system.@system[0].log_file`）；不集成 `nlbwmon`/`collectd` 落盘；PassWall 默认 `log_node='0'`、`log_chinadns_ng='0'` |
| **4. 禁止无意义轮询与公网探测** | `zz-houyi-40-passwall` / `houyi-nss-guard` | PassWall 默认 `show_node_info='0'`（不周期查公网 IP）；`houyi-nss-guard` 与 `60-houyi-local-subnet-first` 均为纯事件触发（`procd` trigger / `ifup` hotplug），**0 个后台轮询守护循环** |
| **5. 禁用联网遥测** | `files/common/etc/init.d/tailscale` | 为 `tailscaled` 默认追加 `--no-logs-no-support`（`no_logs_no_support='1'`），禁止后台向 `log.tailscale.io` 持续上传日志流，并关闭 `log_stdout='0'` 避免刷爆内存日志 |
| **6. 禁止定时重启掩盖问题** | `base.config` + `zz-houyi-60-services` | 不编译 `luci-app-autoreboot`，并在初始化时清理 root crontab 中可能残留的 `reboot`/`sysupgrade` 任务 |
| **7. 禁止自动固件更新** | 全局配置 | 不集成任何在线自动升级插件，所有固件升级均由管理员校验 SHA256 后手动执行 |
| **8. 避免高频温度轮询** | `usr/libexec/rpcd/houyi` | 仅在用户打开 LuCI 状态页或 Homelab Portal 发起受认证 API 请求时按需读取 `/sys/class/thermal/thermal_zone*/temp` |
| **9. CPU 调频与散热平衡** | Linux 6.12 内核 | 选用保留原生 cpufreq 支持的 Linux 6.12 LTS 分支，直连大流量由 NSS 卸载降低 A53 核负载，不修改未验证电压/频率表 |
