# 01. 源码选型与前置调查审计报告

> 审计基准日期：2026-12-15 / 2026-12-16  
> 审计原则：全部结论均以实际 Git 仓库源码、提交历史、设备树（DTS）、Makefile 构建规则及上游 Issue 原始记录为依据，不将其他 IPQ5018 机型的支持状态直接推导为京东云后羿 RE-CS-03 已支持。

---

## 一、候选源码仓库实证核查总表

| 评估维度 | 主选方案：Lean LEDE (`coolsnowwolf/lede`) | 备用方案：`kuncy7/openwrt-nss-edma` + `pmyy-wt/jdc_re-cs-03` |
| :--- | :--- | :--- |
| **锁定 Commit** | `acdca39b55fe9c15d4c1a06f8bfdb41a3e72b66a` (2026-12-15) | 主仓 `5b38de02a196...` (`c3po-tag-8021q`) + NSS 包 `d52b55b9...` + 设备补丁 `37753b78...` |
| **目标平台** | `qualcommax/ipq50xx`，设备 `jdcloud_re-cs-03` | `qualcommax/ipq50xx`，设备 `jdcloud_re-cs-03`（由补丁注入） |
| **CPU 架构** | `aarch64_cortex-a53`（64 位内核 + 64 位用户态） | `aarch64_cortex-a53`（64 位内核 + 64 位用户态） |
| **Linux 内核** | 默认 `6.18`，Testing 内核 `6.12`（**本项目默认选 6.12**） | `6.18` |
| **后羿设备树** | 仓库内置 `target/linux/qualcommax/dts/ipq5018-re-cs-03.dts` | 需打入 `re-cs-03_nss-edma.patch` 生成 `ipq5018-re-cs-03.dts` |
| **有线交换架构** | **QSDK 传统架构**：`qca-ssdk` + `qca-nss-dp`（`dp1`=`eth0`, `dp2`=`eth1`） | **DSA 架构**：`qca8k`/`nss-dwmac`（单端口独立 `lan1`~`lan3`, `wan`） |
| **NSS 有线加速** | 完整包含 `nss-firmware-ipq5018` (`12.1-022`)、`qca-nss-dp`、`qca-nss-drv`、`qca-nss-ecm`、`qca-nss-drv-pppoe`、`qca-ssdk` | 完整包含 `nss-firmware` (`12.2`)、`qca-nss-drv`、`qca-nss-ecm`、`qca-nss-drv-pppoe`、`nss-tools-dwmac` |
| **包管理器** | `apk-openssl`（当前 Lean master 跟随 OpenWrt 25.12 默认启用 `CONFIG_USE_APK=y`，配套 `luci-app-package-manager`） | `apk-openssl`（OpenWrt Snapshot 新包管理器） |
| **无线驱动状态** | **不完整**：缺 `ipq-wifi-jdcloud_re-cs-03` BDF 文件，且 `11-ath11k-caldata` 无 `jdcloud,re-cs-03` 分支（本项目纯有线不受影响） | **完整**：补丁自带 `board-jdcloud_re-cs-03.ipq5018` / `.qcn6122` 及 `0:ART` 提取脚本 |
| **已发现源码缺陷** | **3 项关键问题**（均已在本项目通过补丁与配置修复，详下） | 强依赖原厂 GPT 分区表与 `uboot2.0 25.02.06`，刷过第三方「大分区表」会丢失配置 |

---

## 二、上游关键 Issue 与提交记录逐项核实

### 1. `coolsnowwolf/lede#13231`（用户指定核实项）
- **原始标题**：《最新版 京东云鲁班AX3000编译失败》（2024-12-23 创建，已关闭）。
- **实际内容核查**：虽然提问者标题误写为“鲁班”，但其编译日志针对的正是 `linux-qualcommax_ipq50xx`（当时为 Linux `6.1.119`），报错为编译 `ipq5018-gl-b3000.dts` 时找不到 `crypto`、`ge_phy`、`prng`、`q6v5_wcss`、`wifi0`、`wifi1` 节点标签。
- **官方修复与验证**：`coolsnowwolf` 于 2026-09-05 在 Commit `c1dc394ac6a`（Linux `6.12.108`）下复测确认：`qualcommax/ipq50xx/jdcloud_re-cs-03` 的 `make target/linux/compile` 及 `ipq5018-re-cs-03.dts` DTB 编译（生成 26,674 字节 DTB）均已通过，旧 `6.1` 内核时期的符号缺失已彻底修复。

### 2. `coolsnowwolf/lede#13882`（后羿实机启动报告）
- **原始标题**：《`jdcloud_re-cs-03` 无法启动》（2026-01-31 创建）。
- **根因分析**：提问者仅勾选型号编译 6.12 内核但无 TTL 日志，无法启动的常见原因为：
  1. **U-Boot 架构不匹配**：原厂或早期 32 位第三方 U-Boot（如部分仅适配 QSDK 32 位 `ipq50xx_32` 的引导或 TZ/ monitor 异常版本）在 `Jumping to AARCH64 kernel via monitor` 阶段卡死（详见 `#13353` 对 IPQ50xx 32 位与 64 位引导的讨论）；
  2. **镜像与分区大小不匹配**：Lean 的 `EmmcImage` 中 `factory.bin` 将内核填充至 `12288k`（12 MiB），而 `recovery.bin` 将内核填充至 `6144k`（6 MiB）。若设备采用原厂 `6144k` 的 `0:HLOS` 分区，刷入 12 MiB 偏移的 `factory.bin` 会导致 rootfs 偏移错位；
  3. **有线网口未桥接假死**（本项目代码审计新发现，见第三节缺陷 1）：即使内核正常启动，因 `02_network` 接口名写错，`br-lan` 没有绑定真实网卡 `eth1`，表现为“插网线无 DHCP、ping 不通后台”，无 TTL 时极易被误判为“无法启动”。

### 3. `coolsnowwolf/lede#14168` 与内核版本选型（为什么默认选 Linux 6.12 而非 6.18）
- Lean 于 `2026-11-01`（Commit `01ed1dff1`）将 `qualcommax` 默认内核切到 `6.18`，保留 `6.12` 为 `KERNEL_TESTING_PATCHVER`。
- 但在 Commit `8ea978aad`（2026-09-15）及 Issue `#14168` 中明确记录：`6.18` 曾漏掉 `CONFIG_NET_SWITCHDEV=y` 导致 `qca-nss-dp` 二层交换端口状态不同步（已在 `8ba954349` 补回），同时 `6.18` 下仍观察到 `skb_try_coalesce` 内核告警及部分机器有线二层收包待做 6.12/6.18 A/B 对比，且 `patches-6.18/0912-arm64-dts-qcom-ipq5018-remove-cpufreq-scaling.patch` 移除了 IPQ5018 CPU 动态调频。
- **工程决策**：遵循“优先选择成熟稳定的源码提交，不盲目追求最新内核”的原则，本项目在 Lean 源码上**默认启用 `CONFIG_TESTING_KERNEL=y`（即成熟的 Linux 6.12 LTS 分支）**，同时在 GitHub Actions 工作流中保留 `kernel=6.18` 选项供后续对比测试。

### 4. `pmyy-wt/jdc_re-cs-03` 仓库及 Issue `#1/#3/#4/#6/#10/#14` 核查
- 该仓库本身不存放 OpenWrt 主源码，而是基于 `kuncy7/openwrt-nss-edma`（分支 `c3po-tag-8021q`）+ `kuncy7/nss-packages`（分支 `ipq50xx-rebase`）外加 `patches/re-cs-03_nss-edma.patch` 构建，并提供了一版支持 AArch64 引导与 Web 刷机的 `uboot.mbn`（`543,506` 字节，`uboot2.0 version:25.02.06`，SHA256: `8097946c587389c4b1c80d9f1779f3c454136188ca598b2cf8052c799d3ac996`）。
- 其多个 Issue（`#1`、`#3`、`#6`、`#10`、`#14`）证实了一个关键刷机陷阱：**若设备此前刷过第三方“大分区表”（修改了原厂 GPT），刷入按原厂分区预期设计的固件会出现 overlay 落入 `/tmp/root`（内存盘）、重启配置清空的问题**。因此刷机前**必须先用只读脚本确认真实 GPT 分区布局**。

---

## 三、Lean LEDE 源码审计发现的 3 项后羿专属阻碍及本项目修复方案

通过对 `coolsnowwolf/lede@acdca39b5` 逐文件交叉审计，确认 Lean 源码**不能零修改直接用于后羿 RE-CS-03 生产运行**，存在以下 3 项具体问题，本项目已全部通过最小化补丁与配置予以修正：

### 阻碍 1（致命，会导致有线 LAN/WAN 完全失联）：`02_network` 接口名与 DTS 驱动模型不匹配
- **源码实证**：
  - `target/linux/qualcommax/dts/ipq5018-re-cs-03.dts` 定义的是 QSDK `qcom,nss-dp` + `qcom,ess-switch` 模型（`dp1` 对应内部 GE PHY MDIO addr 7，`dp2` 对应 SGMII 连接 QCA8337 交换芯片），**没有使用 DSA 驱动，也没有任何 `label = "lan1"` / `"wan"` 定义**。内核启动后生成的网络设备名为 **`eth0`（`dp1`，物理 WAN 口）和 `eth1`（`dp2`，物理 LAN1~LAN3 所在的 QCA8337 交换机上联口）**。（注：在 `qualcommax/ipq50xx` 的 9 款机型 DTS 中，其余 8 款均为 DSA，唯独 `ipq5018-re-cs-03.dts` 是 `nss-dp`）。
  - 然而 `target/linux/qualcommax/ipq50xx/base-files/etc/board.d/02_network` 却将 `jdcloud,re-cs-03` 与 Linksys/Xiaomi 的 DSA 机型合并写成了：
    `ucidef_set_interfaces_lan_wan "lan1 lan2 lan3" "wan"`
  - 结果：系统首次启动生成的 `/etc/config/network` 会尝试桥接根本不存在的 `lan1 lan2 lan3`，导致 `eth1` 与 `eth0` 均未加入 LAN/WAN，所有有线网口无法通信！
- **本项目修复**：[`0001-qualcommax-ipq50xx-re-cs-03-fix-network-interfaces.patch`](../patches/lean/0001-qualcommax-ipq50xx-re-cs-03-fix-network-interfaces.patch) 将 `jdcloud,re-cs-03` 独立为 `ucidef_set_interfaces_lan_wan "eth1" "eth0"`。

### 阻碍 2（高危，影响双槽位机器升级）：`platform.sh` 未识别 `0:BOOTCONFIG` 启动槽位
- **源码实证**：
  - 后羿原厂 eMMC 采用高通双槽位设计（主槽位 `0:HLOS` + `rootfs`，副槽位 `0:HLOS_1` + `rootfs_1`），由 `0:BOOTCONFIG` 分区中的 `sbl_if_dualboot_info_type_v2` 结构记录当前激活槽位。
  - Lean 原生 `target/linux/qualcommax/ipq50xx/base-files/lib/upgrade/platform.sh` 硬编码写入 `CI_KERNPART="0:HLOS"` 与 `CI_ROOTPART="rootfs"`。若设备当前处于槽位 1，`sysupgrade` 写到了槽位 0，重启后仍会引导旧槽位 1 或造成内核与 rootfs 错位。
  - 同时，参考项目 `pmyy-wt` 的补丁虽读取了偏移 `148` 字节，但未校验结构体字段名。
- **本项目修复**：[`0002-qualcommax-ipq50xx-re-cs-03-bootconfig-aware-sysupgrade.patch`](../patches/lean/0002-qualcommax-ipq50xx-re-cs-03-bootconfig-aware-sysupgrade.patch) 先校验 `0:BOOTCONFIG` 偏移 `132`（`12 + 5*24`）处的分区名确为 `"0:HLOS"` 且副槽位分区真实存在，再根据偏移 `148` 的 `primaryboot` 标志选择 `0:HLOS_1`/`rootfs_1` 或默认回退到 `0:HLOS`/`rootfs`。

### 阻碍 3（功能缺失与 Kconfig 降级陷阱，会导致 NSS 硬件加速静默失效）：`ipq50xx/target.mk` 漏打包 NSS 固件 + `ALL_KMODS=y` 导致 ECM 被降级为 `=m`
- **源码实证**：
  1. 对比 `target/linux/qualcommax/ipq60xx/target.mk`（含 `DEFAULT_PACKAGES += ath11k-firmware-ipq6018 nss-firmware-ipq6018`）与 `ipq50xx/target.mk`（仅有 `DEFAULT_PACKAGES += ath11k-firmware-ipq5018`，**漏掉了 `nss-firmware-ipq5018`**），且 `qca-nss-ecm.init` 头部故意带有双空格 shebang（`#!/bin/sh  /etc/rc.common`）导致默认不开机自启。
  2. `qualcommax/Makefile` 的 `DEFAULT_PACKAGES` 写了不存在的包名 `kmod-qca-nss-drv-vlan` 以及仅支持 `ipq60xx/ipq807x` PPE 的 `kmod-qca-nss-drv-bridge-mgr`。
  3. **实机配置展开验证发现的隐藏陷阱**：当开启 `CONFIG_ALL_KMODS=y` 归档全量 KMOD 时，`PACKAGE_kmod-tls` 默认变为 `=m`；而 `kmod-qca-nss-ecm` 与 `kmod-qca-nss-drv-pppoe` 在 Kconfig 中含有 `depends on !(PACKAGE_kmod-tls) || PACKAGE_kmod-tls` 三态约束（`!m || m = m`），会**静默将 `kmod-qca-nss-ecm=y` 和 `kmod-qca-nss-drv-pppoe=y` 从固件镜像剔除降级为 `=m` 模块包**！
- **本项目修复**：在 `configs/base.config` 中显式锁定 `CONFIG_PACKAGE_nss-firmware-ipq5018=y`、`CONFIG_PACKAGE_kmod-tls=y`、`CONFIG_PACKAGE_kmod-bonding=y`、`CONFIG_PACKAGE_kmod-qca-nss-ecm=y`、`CONFIG_PACKAGE_kmod-qca-nss-drv-pppoe=y`，由 `scripts/check-config.sh` 在 `make defconfig` 后做强断言校验，并在 `zz-houyi-30-nss` 中显式启用 `qca-nss-ecm`。

---

## 四、主选与备用源码切换策略结论

1. **主选源码**：采用 **Lean LEDE (`coolsnowwolf/lede`) 固定 Commit + Linux 6.12 内核 + 上述两项针对性补丁**。理由：软件生态完善（原生包含更新及时的 `luci-app-passwall`、`xray-core`、`tailscale`、`luci-app-tailscale-community` 及 `opkg` 体系），QSDK `nss-dp` + `qca-ssdk` + `qca-nss-ecm` 有线转发链路开销低，且完全契合用户“优先使用 Lean LEDE 源码、纯有线网关”的诉求。
2. **备用源码**：保留 **`kuncy7/openwrt-nss-edma` + `pmyy-wt` 设备补丁** 在 `configs/backup-nss-edma/` 与 GitHub Actions `source=backup-nss-edma` 选项中（未经用户确认绝不默认替换）。若未来需要 DSA 单端口独立 VLAN 抽象或遇到 QSDK `ess-switch` 在特定批次硬件上的兼容异常，可一键构建备用分支对比验证。
