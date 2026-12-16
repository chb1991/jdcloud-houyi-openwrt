# Changelog

本工程遵循语义化版本管理，所有构建均绑定 [`sources.lock`](sources.lock) 中的固定 Commit SHA，不执行每日盲目自动追新。

## [0.1.0-rc1] - 2026-12-16

### 新增 (Added)
- 建立京东云后羿 AX3000 (`jdcloud_re-cs-03`, Qualcomm IPQ5018) 专属可复现固件构建工程，锁定主选源码 `coolsnowwolf/lede@acdca39b55fe9c15d4c1a06f8bfdb41a3e72b66a`（默认采用成熟稳定的 Linux `6.12` LTS 分支，支持切换 `6.18`）及全部 5 个软件源 Commit，同时配置 `kuncy7/openwrt-nss-edma` + `pmyy-wt` 设备补丁作为显式可选备用方案。
- 提供 **Standard NSS**（保留无线驱动但默认关闭射频）与 **Wired NSS**（纯有线移除 802.11 协议栈/驱动/固件/wpad）双版本独立构建配置。
- 新增现网 Nwrt 纯只读探测脚本 `scripts/device/houyi-probe.sh`（自动生成完整私密包与脱敏包）及 Windows 流式只读全分区备份脚本 `scripts/host/Backup-Houyi.ps1`（按真实 `PARTNAME` 备份并执行双向 SHA256 校验）。
- 新增 NSS 硬件加速运维工具 `/usr/sbin/houyi-nss`、事件驱动防代理绕过守护触发器 `/etc/init.d/houyi-nss-guard` (`/usr/share/houyi/ecm-flush.sh`) 及本地直连网段路由优先级保护脚本 `60-houyi-local-subnet-first`。
- 新增受 RPCD 认证保护的 Homelab Portal 专用只读 `ubus` 接口 `houyi` (`status` / `nss` / `ports`)、最小权限 ACL `houyi-monitor.json` 及 LuCI 状态首页 NSS/网口面板 `25_houyi.js`。
- 建立手动触发 GitHub Actions 工作流 `.github/workflows/build.yml`，集成 `check-config.sh` Kconfig 强断言门禁与 `check-images.py` 二进制镜像结构校验，并归档匹配的 KMOD 包与完整离线软件源。

### 修复 (Fixed)
- 新增补丁 `0001-qualcommax-ipq50xx-re-cs-03-fix-network-interfaces.patch`：修复 Lean LEDE `02_network` 将非 DSA 的后羿误配为 `lan1 lan2 lan3` / `wan` 导致有线网口无法桥接通信的致命缺陷，修正为 `eth1` (LAN) / `eth0` (WAN)。
- 新增补丁 `0002-qualcommax-ipq50xx-re-cs-03-bootconfig-aware-sysupgrade.patch`：修复 Lean LEDE `platform.sh` 未识别 `0:BOOTCONFIG` 双启动槽位的缺陷，增加偏移 `132` 分区名 `"0:HLOS"` 安全校验、主副槽位自动匹配与 `CI_DATAPART="rootfs_data"` 持久化分区清理支持。
- 新增补丁 `0003-qualcommax-ipq50xx-re-cs-03-enable-rootfs-data-partname-scan.patch`：在 `ipq5018-re-cs-03.dts` `bootargs-append` 中启用 `fstools_partname_fallback_scan=1`，确保独立 128 MiB `rootfs_data` (`mmcblk0p22`) 分区自动挂载并持久化 `/overlay`（配合内置 `f2fs` / `ext4` 工具链）。
- 新增补丁 `0004-qualcommax-vxlan-fix-vxlan_find_mac_tx-for-6.12.122.patch`：修复 Lean `0603-5-qca-nss-clients-add-vxlan-support.patch` 在 Linux `6.12.122` 下因上游函数重命名（`vxlan_find_mac` -> `vxlan_find_mac_tx`）引发的编译失败。
- 新增补丁 `0005-qualcommax-netdevice-move-priv_flags_ext-out-of-tx-cacheline-group.patch`：修复 Lean `0600-2-qca-nss-ecm-support-PPPOE-offload.patch` 将 `priv_flags_ext` 插入 `net_device_read_tx` 缓存行组导致超出 160 字节静态断言（`BUILD_BUG_ON` in `net/core/dev.c`）的编译失败。
- 新增补丁 `0006-qualcommax-qca-nss-ecm-avoid-dangling-module-deps-when-builtin.patch`：修复 `qca-nss-ecm/Makefile` 在 `kmod-qca-nss-ecm=y` 且存在可选 `=m` 内核模块时，将未打入固件镜像的模块符号（如 `ovpn-link`、`vxlanmgr`、`qca-mcs`、`nat46` 等）编入 `ecm.ko` 导致启动加载失败的隐患；默认构建配套精选路由 KMOD 归档（`all_kmods=false`），规避 1100+ 无关外设模块拖慢编译。
- 修复 Lean `ipq50xx/target.mk` 未默认打包 `nss-firmware-ipq5018` 以及开启 `CONFIG_ALL_KMODS=y` 时 `kmod-tls=m` 三态约束将 `kmod-qca-nss-ecm` 和 `kmod-qca-nss-drv-pppoe` 静默降级为 `=m`（移出固件镜像）的问题。
- 移除 Lean `default-settings` 硬编码通用弱密码与关闭包签名校验的行为，移除冲突的 `luci-app-turboacc` / `luci-app-ssr-plus` 及全部无关重型后台服务。
