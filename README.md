# HouyiWrt —— 京东云后羿 AX3000 (`RE-CS-03`) 纯有线专属 OpenWrt 固件工程

专为 **京东云无线宝后羿 AX3000（型号：`RE-CS-03`，SoC：Qualcomm IPQ5018，主板：`AP-MP03.5-C2`）** 定制的高性能、低功耗、24×7 长期稳定运行纯有线网关固件工程。

> **安全第一声明**：  
> - 后羿 `RE-CS-03`（IPQ5018 + eMMC）与亚瑟 `RE-SS-01`（IPQ6000）、雅典娜 `RE-CS-02`（IPQ6010）、鲁班（MT7621）**硬件完全不同，严禁混刷固件、设备树、CDT、分区表或 U-Boot**；即便是同平台的哪吒 `RE-OS-03U`，不同批次 eMMC 分区表也可能存在差异，**严禁照搬固定分区编号**。  
> - 在从当前 **Nwrt (QSDK 12.5 / ARMv7 32 位 / Linux 5.4.250)** 迁移前，**必须**先运行只读检测脚本 [`scripts/device/houyi-probe.sh`](scripts/device/houyi-probe.sh) 与全量只读备份脚本 [`scripts/host/Backup-Houyi.ps1`](scripts/host/Backup-Houyi.ps1)，**严禁使用 `sysupgrade -F` 强刷**。

---

## 一、设计定位与核心特性

- **纯有线高性能转发**：启用高通 IPQ5018 **NSS 协处理器 (`12.1-022`) + EDMA (`qca-nss-dp`) + SSDK (`QCA8337`) + ECM** 硬件卸载（支持 IPv4 NAT、IPv6 路由转发、PPPoE 硬件加速），彻底关闭冲突的 `fw4 Flow Offloading` 与 `Shortcut-FE / TurboACC`。
- **双版本递进架构**：
  - **`Standard NSS`（标准兼容版，`configs/standard.config`）**：保留无线驱动但首次启动强制默认关闭全部射频，用于首刷硬件与引导兼容性验证；
  - **`Wired NSS`（纯有线精简版，`configs/wired.config`）**：在不动设备树 Q6/预留内存与 `0:ART` 校准分区的前提下，彻底移除 `ath11k`、`mac80211`、`cfg80211`、`wpad/hostapd` 与无线固件，降低内存占用、功耗与发热，作为 24×7 长期运行目标版。
- **单一干净代理与异地组网栈**：
  - **PassWall (`nftables` 模式) + `xray-core`**：原生支持 VLESS Reality、TCP/UDP 分流、ChinaDNS-NG 防 DNS 泄漏；内置 `houyi-nss-guard` 事件驱动机制，在规则或开关变更时自动刷新存量 NSS 加速连接，杜绝硬件卸载绕过透明代理；
  - **Tailscale + LuCI 管理页**：默认 `fw_mode=nftables`、`--no-logs-no-support` 禁遥测，默认不自动广播任何子网、不启用 Exit Node；内置 `60-houyi-local-subnet-first` 保护本地直连网段最高路由优先级，兼容家庭多网段（`192.168.31.0/24`、`192.168.2.0/24`、`192.168.10.0/24`、`100.64.0.0/10`）。
- **低功耗与 eMMC 寿命保护**：RAM 环形日志（256 KiB，不落盘）、零无意义后台轮询、移除 UPnP/DDNS/FTP/Samba/Docker/KMS/流量落盘统计/定时重启、移除硬编码通用弱密码。
- **Homelab Portal 原生接入**：内置受 RPCD 认证保护的 `ubus` 对象 `houyi`（`status` / `nss` / `ports`）与只读最小权限角色 `houyi-monitor`，以及 CLI 诊断工具 `houyi-nss`。
- **可复现锁版本自动化构建**：[`sources.lock`](sources.lock) 锁定主源码及全部 5 个软件源 Commit SHA，GitHub Actions 仅手动触发，自动执行 Kconfig 契约检查（`check-config.sh`）与镜像二进制结构校验（`check-images.py`），并归档 100% `vermagic` 匹配的 KMOD 仓库。

---

## 二、仓库目录结构

```text
jdcloud-houyi-openwrt/
├── .github/workflows/
│   └── build.yml                 # 手动触发可复现构建 + 静态门禁 + Draft Release 工作流
├── configs/
│   ├── base.config               # Lean LEDE 双版本共享核心配置种子
│   ├── standard.config           # Standard NSS 标准兼容版增量配置
│   ├── wired.config              # Wired NSS 纯有线精简版增量配置
│   └── backup-nss-edma/          # 备用源码 (kuncy7/openwrt-nss-edma + pmyy 补丁) 配置集
├── files/
│   ├── common/                   # 公共配置覆盖 (uci-defaults, houyi-nss, rpcd/ubus, LuCI 状态卡)
│   ├── standard/                 # Standard 版射频默认关闭策略
│   └── wired/                    # Wired 版无线残留配置清理策略
├── patches/lean/
│   ├── 0001-qualcommax-ipq50xx-re-cs-03-fix-network-interfaces.patch
│   └── 0002-qualcommax-ipq50xx-re-cs-03-bootconfig-aware-sysupgrade.patch
├── scripts/
│   ├── prepare-source.sh         # 拉取锁定源码、应用补丁、固定 feeds、生成并校验 .config
│   ├── check-config.sh           # Kconfig 展开结果强契约检查（防静默丢包/防降级为 =m/防违禁包）
│   ├── check-images.py           # FIT / SquashFS 偏移 / fwtool 元数据 / sysupgrade tar 结构校验
│   ├── collect-artifacts.sh      # 产物、KMOD 归档与 SHA256 清单收集
│   ├── device/houyi-probe.sh     # 【先跑这个】现网 Nwrt 纯只读硬件/GPT/U-Boot/槽位检测脚本
│   └── host/Backup-Houyi.ps1     # 【刷前必跑】Windows 端按真实 PARTNAME 流式全量备份与双向 SHA256 校验
├── docs/
│   ├── 01-source-audit.md        # 源码选型报告、Issue 核查与 Lean 三大后羿缺陷修复分析
│   ├── 02-hardware-architecture.md # 后羿硬件拓扑、64位架构依据、DTS 对比与分区表红线
│   ├── 03-nss-acceleration.md    # NSS/EDMA/SSDK/ECM 加速机理、代理防绕过机制与排障命令
│   ├── 04-wired-trimming.md      # 纯有线移除可行性边界与 24×7 低功耗优化清单
│   ├── 05-luci-homelab-portal.md # LuCI 后台规范与 Homelab Portal 只读 ubus API 接入指南
│   ├── 06-passwall-tailscale.md  # VLESS Reality 防泄漏配置与家庭四网段 Tailscale 子网路由方案
│   ├── 07-flashing.md            # Nwrt 迁移决策树（6144k recovery.bin vs 12288k factory.bin）与刷机步骤
│   ├── 08-backup-rollback.md     # 全量备份、1:1 回滚 Nwrt、U-Boot Web 与 TTL 救砖 SOP
│   ├── 09-acceptance-tests.md    # 30 项实机性能与 24h/72h/168h 稳定性验收矩阵
│   └── 10-maintenance-feeds.md   # 本地配套 KMOD 软件源挂载与后续锁版本升级维护流程
├── sources.lock                  # 源码与全部 Feeds 的精确 Commit SHA 锁文件
├── CHANGELOG.md
└── LICENSE
```

---

## 三、标准落地执行路线（严禁跳步）

1. **只读探测现机**：按 [`docs/07-flashing.md`](docs/07-flashing.md) 第一节在现有 Nwrt 上运行 `houyi-probe.sh`，确认 `0:APPSBL` U-Boot AArch64 兼容性与 `0:HLOS` 真实大小（`6144 KiB` 或 `12288 KiB`）。
2. **离线双份备份**：运行 `Backup-Houyi.ps1` 完成全分区只读备份并通过 `SHA256SUMS` 校验，离线保存 2 份（**严禁上传公开仓库**）。
3. **触发云编译**：将本仓库推送至您的 GitHub（私有或公开仓库均可，仓库内不含任何密钥），在 **Actions → Build HouyiWrt (JDCloud RE-CS-03)** 手动触发：
   - 首次验证选：`edition=standard`、`source=lean`、`kernel=6.12`；
   - 下载产物后核对 `sha256sums` 与 `image-check.txt`。
4. **首刷 Standard NSS → 验收 → 升级 Wired NSS**：
   - 按 `0:HLOS` 分区大小在 U-Boot Web 刷入匹配的底包（`6144k` 选 `recovery.bin`；`12288k` 选 `factory.bin`）；
   - 按 [`docs/09-acceptance-tests.md`](docs/09-acceptance-tests.md) 验证有线、NSS、持久化、PassWall 与 Tailscale 正常后，在 LuCI 直接通过 `sysupgrade.bin` 平滑升级至长期运行版 **`Wired NSS`**。
