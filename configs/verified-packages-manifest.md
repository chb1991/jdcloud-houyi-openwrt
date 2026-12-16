# 经 Ubuntu 24.04 `make defconfig` 实测展开的软件包与移除清单

> 验证基准：`coolsnowwolf/lede@acdca39b55fe9c15d4c1a06f8bfdb41a3e72b66a` + 锁定 Feeds (`sources.lock`) + Linux `6.12` (`CONFIG_TESTING_KERNEL=y`) + `CONFIG_ALL_KMODS=y`。

## 一、核心预装软件包清单（`Standard NSS` 与 `Wired NSS` 共同内置 `=y`）

| 功能分类 | 实际展开包名 (`=y`) |
| :--- | :--- |
| **高通 NSS / 有线硬件加速** | `nss-firmware-ipq5018` (`12.1-022`), `kmod-qca-ssdk`, `qca-ssdk-shell` (`ssdk_sh`), `kmod-qca-nss-dp` (EDMA), `kmod-qca-nss-drv`, `kmod-qca-nss-ecm`, `kmod-qca-nss-drv-pppoe`, `kmod-bonding`, `kmod-tls`, 内置 `/usr/sbin/houyi-nss`, `/etc/init.d/houyi-nss-guard` |
| **基础网络与防火墙 (`nftables`)** | `netifd`, `firewall4`, `nftables-json`, `kmod-nft-core`, `kmod-nft-nat`, `kmod-nft-nat6`, `kmod-nft-fib`, `kmod-nft-tproxy`, `kmod-nft-socket`, `kmod-nf-conntrack`, `kmod-nf-conntrack6`, `dnsmasq-full` (含 `dhcpv6`/`nftset`), `ppp`, `ppp-mod-pppoe`, `odhcp6c`, `odhcpd-ipv6only`, `kmod-tcp-bbr` |
| **SSH / HTTPS / 诊断与系统维护** | `dropbear`, `openssh-sftp-server`, `uhttpd`, `uhttpd-mod-ubus`, `luci-ssl-openssl`, `apk-openssl`, `luci-app-package-manager`, `ip-full`, `ethtool`, `curl`, `ca-bundle`, `ca-certificates`, `tcping`, `resolveip`, `uboot-envtools`, `e2fsprogs`, `f2fsck`, `mkf2fs`, `losetup`, `autocore-arm`, `logd`, `busybox` (开启 `ping`/`traceroute`/`traceroute6`) |
| **LuCI 中文管理后台** | `luci`, `luci-light`, `luci-mod-admin-full`, `luci-mod-status`, `luci-mod-system`, `luci-mod-network`, `luci-theme-bootstrap`, `luci-app-firewall`, `luci-proto-ppp`, `luci-proto-ipv6`, `luci-i18n-base-zh-cn`, `luci-i18n-firewall-zh-cn`, `luci-i18n-package-manager-zh-cn`, 内置 `25_houyi.js` 状态卡与 `rpcd` `houyi` 只读接口 |
| **PassWall + Xray Reality** | `luci-app-passwall` (`Nftables_Transparent_Proxy=y`), `luci-i18n-passwall-zh-cn`, `xray-core`, `chinadns-ng`, `dns2socks`, `ipt2socks`, `microsocks`, `geoview`, `v2ray-geoip`, `v2ray-geosite` |
| **Tailscale 异地组网** | `tailscale` (`tailscaled` + CLI), `luci-app-tailscale-community`, `luci-i18n-tailscale-community-zh-cn`, `kmod-tun` |

## 二、可选独立扩展包（以 `=m` 编译归档在 `packages-*.tar.gz`，不占固件体积）

- `luci-theme-argon`（轻量 Argon 主题）
- `tcpdump`（抓包诊断）
- `iperf3`（吞吐量基准压测）
- `kmod-wireguard` + `wireguard-tools` + `luci-proto-wireguard`（原生 WireGuard 协议支持）
- 全量 `1,100+` 个与当次内核 `vermagic` 严格匹配的 `kmod-*` 内核模块包

## 三、已移除组件清单

### 1. 双版本共同从 Lean 默认配置中剔除的冗余/冲突组件
- **冲突加速与遗留防火墙**：`luci-app-turboacc`, `kmod-shortcut-fe`, `kmod-fast-classifier`, `iptables`, `ip6tables`, `iptables-zz-legacy`, `ipset`, `kmod-ipt-nat6`, `kmod-ipt-raw`
- **重复代理与冗余代理内核**：`luci-app-ssr-plus`, `luci-app-passwall2`, `luci-app-openclash`, `luci-app-homeproxy`, `sing-box`, `hysteria`, `naiveproxy`, `haproxy`, `smartdns`, `shadowsocks-rust`, `shadowsocksr-libev`, `simple-obfs`, `v2ray-plugin`, `xray-plugin`
- **高功耗/写盘/安全风险服务**：`default-settings`（移除硬编码弱密码 `password`）、`luci-app-upnp` (`miniupnpd`)、`luci-app-autoreboot`、`luci-app-nlbwmon`、`luci-app-ddns` (`ddns-scripts_*`)、`luci-app-vsftpd` (`vsftpd-alt`)、`luci-app-filetransfer`、`luci-app-vlmcsd` (`vlmcsd`)、`luci-app-accesscontrol`、`luci-app-arpbind`、`luci-app-wol` (`etherwake`)、`luci-app-samba4`、`luci-app-dockerman`、`luci-app-diskman`、`luci-app-oui`、`automount`、`coremark`、`luci-theme-design`

### 2. `Wired NSS` 相比 `Standard NSS` 进一步精确移除的 30 个无线相关包（实测 `comm -23` 结果）
- **驱动与固件**：`kmod-ath11k-ahb`, `kmod-ath11k`, `kmod-ath`, `kmod-mac80211`, `kmod-cfg80211`, `ath11k-firmware-ipq5018`, `ath11k-firmware-qcn6122`, `wireless-regdb`
- **用户态无线守护与工具**：`wpad-openssl`, `hostapd-common`, `iw`, `ucode-mod-nl80211`, `libopenssl-legacy`
- **仅被 `ath11k`/`mac80211` 拉取的无线加密与 IPC 模块**：`kmod-qrtr`, `kmod-qrtr-smd`, `kmod-qcom-qmi-helpers`, `kmod-crypto-ccm`, `kmod-crypto-cmac`, `kmod-crypto-ctr`, `kmod-crypto-gcm`, `kmod-crypto-geniv`, `kmod-crypto-gf128`, `kmod-crypto-ghash`, `kmod-crypto-michael-mic`, `kmod-crypto-seqiv` 等（SoC 温度驱动 `CONFIG_QCOM_TSENS=y` / `CONFIG_THERMAL=y` 已直接内建于内核主镜像，不受无线移除影响）。
