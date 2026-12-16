# 02. 后羿 RE-CS-03 硬件架构、设备树与分区机制

## 一、设备身份与严禁混刷红线

| 项目 | 京东云后羿 AX3000（本机） | 易混淆机型对比 |
| :--- | :--- | :--- |
| **型号标识** | **RE-CS-03**（主板识别 `IPQ5018/AP-MP03.5-C2`，FIT 配置 `config@mp03.5-c2`） | **哪吒 RE-OS-03U**：同为 IPQ5018 + QCA8337，但不同批次 eMMC 容量/分区可能不同，不可照搬分区号<br>**亚瑟 RE-SS-01**：IPQ6000 平台（`ipq60xx`），**严禁混刷**<br>**雅典娜 RE-CS-02**：IPQ6010 平台（`ipq60xx`），**严禁混刷**<br>**鲁班 RE-CP-02**：MT7621 平台（`ramips`），**严禁混刷** |
| **SoC** | Qualcomm IPQ5018（双核 ARM Cortex-A53 @ 1.0 GHz + 单核 NSS NPU） | IPQ5018 原生支持 ARMv8-A 64 位（AArch64）与 AArch32（ARMv7）两种执行态 |
| **内存 / 存储** | 512 MiB DDR3 / eMMC（`sdhc_1`，常见 64 GB，通过 GPT 分区管理，无 SPI-NAND `mtd`） | 严禁按 NAND 机型的 `ubiformat` / `mtd write` 操作 |
| **有线网络拓扑** | **WAN**：IPQ5018 内部 GE PHY（`mdio0` 地址 `7`）→ `GMAC0` (`dp1` / `eth0`)<br>**LAN1~LAN3**：外置 **QCA8337** 千兆交换芯片（`mdio1`，GPIO 39 复位，PHY 0/1/2）—SGMII 1Gbps→ `GMAC1` (`dp2` / `eth1`) | 仅 4 个物理千兆网口（1 WAN + 3 LAN），无 2.5G 口，无 USB 接口 |
| **无线硬件（本固件停用）** | 2.4 GHz：IPQ5018 内置 2×2 Wi-Fi 6（AHB）<br>5 GHz：外置 QCN6102/QCN6122 2×2 Wi-Fi 6（PCIe，共享 Q6v5 WCSS MPD） | 无线校准数据位于 eMMC `0:ART` 分区（偏移 `0x1000` 与 `0x26800`），**永久只读保护** |
| **按键与指示灯** | Reset：`GPIO 25`（低有效）；WPS/JOY：`GPIO 38`（低有效）<br>三色灯：蓝 `GPIO 31`、绿 `GPIO 32`、红 `GPIO 33`（高有效） | U-Boot 按住顶面 **JOY 键（GPIO 38）** 上电进入 Web 恢复模式 |

---

## 二、ARMv7（当前 Nwrt）与 AArch64（目标固件）架构关系

1. **为什么当前 Nwrt 是 ARMv7 32 位 + Linux 5.4.250？**  
   高通官方针对 IPQ5018（256M/512M 内存级方案）早期发布的 QSDK 11.x / 12.x 参考方案采用 `ipq50xx_32`（32 位内核以节省早期 256MB 机型内存）与 Linux `5.4` 内核，当前机器运行的 `Nwrt (QSDK 12.5) / R25.6` 即基于该闭源/半开源 QSDK 体系打包。
2. **为什么现代开源固件（Lean LEDE 与 OpenWrt 主线）全面采用 AArch64 64 位？**  
   - 后羿 RE-CS-03 拥有 **512 MiB 内存**（且纯有线精简掉无线后空闲内存极为充裕），完全不存在 256MB 机型的 64 位内存瓶颈；
   - 在 `coolsnowwolf/lede` 与上游 OpenWrt 的 `qualcommax/ipq50xx` 平台中，**仅支持 `ARCH:=aarch64`（`aarch64_cortex-a53`）**，NSS 驱动同样按 `SOC="ipq50xx_64"` 编译；
   - **AArch64 对本项目场景有显著性能优势**：Xray Reality（XTLS/TLS1.3 AEAD 加密、X25519 密钥交换）与 Tailscale（WireGuard ChaCha20-Poly1305）在 ARMv8 64 位指令集与寄存器宽度下吞吐量与能效比明显优于 32 位 ARMv7。
3. **跨架构迁移的关键前提（U-Boot 兼容性）**：  
   - 在高通 IPQ5018 启动链（`SBL1` → `QSEE/TZ` → `APPSBL/U-Boot` → `HLOS/Linux`）中，U-Boot 本身运行于 32 位态，加载 FIT 镜像（`config@mp03.5-c2`）后，若 FIT 内核为 `arch = "arm64"`，U-Boot 会通过 SMC 调用（`Jumping to AARCH64 kernel via monitor`）请求 TrustZone 切换到 EL1 AArch64 进入内核。
   - **关键风险点**：部分仅针对 QSDK 32 位固件编译的早期第三方 U-Boot 在引导 64 位 FIT 内核时可能无法完成 AArch64 跳转（见 `lede#13353` / `#13882`），而 `uboot2.0 version:25.02.06`（如 `pmyy-wt` 仓库提供的 `uboot.mbn`）已验证可正常引导 AArch64 6.12 / 6.18 内核。
   - 因此**绝不允许跳过第二阶段只读检测脚本 `houyi-probe.sh`**，必须先核对当前 `0:APPSBL` 中的 U-Boot 指纹与当前 GPT 分区表，再决定是否直接复用现有 U-Boot。

---

## 三、Lean DTS 与备用方案 DTS 的差异对比

| 维度 | Lean LEDE (`ipq5018-re-cs-03.dts`) | 备用方案 `pmyy-wt` (`re-cs-03_nss-edma.patch`) |
| :--- | :--- | :--- |
| **以太网数据平面** | `ess-switch@0x39c00000` + `ess-switch1@1` (`qca83xx`) + `dp1`/`dp2` (`qcom,nss-dp`) | `&gmac0` (`label="wan"`) + `&gmac1` SGMII 固定 1G 连接 `&mdio1` 下 DSA `qca,qca8337` |
| **Linux 网卡设备** | `eth0` = WAN，`eth1` = LAN（交换机硬件二层转发 LAN1~LAN3） | `wan`、`lan1`、`lan2`、`lan3`（DSA 端口设备，依附于 `eth1` conduit） |
| **LAN 间同网段互访** | 直接在 QCA8337 交换芯片内部线速硬件交换，不经过 SGMII 与 CPU | 由 `nss-dwmac` / `qca8k` 配置交换机 VTU (`1:6t,1u,2u,3u`) 实现硬件交换 |
| **Q6 / Wi-Fi 预留内存** | `0x4B000000` 起约 `57 MiB`（`0x3900000`）预留给 Q6v5 WCSS MPD | `ipq5018.dtsi` 基础 Q6 区域 + `0x4D200000` 起 `14 MiB` 预留给 QCN6122 |
| **镜像生成规则** | `factory.bin`（内核 pad `12288k`）、`recovery.bin`（内核 pad `6144k`）、`sysupgrade.bin`、`initramfs-uImage.itb` | `factory.bin`（内核 pad `6144k`）、`sysupgrade.bin`、`initramfs-uImage.itb` |

> **重要发现（`factory.bin` vs `recovery.bin`）**：  
> Lean 的 `target/linux/qualcommax/image/ipq50xx.mk` 中：
> - `IMAGE/factory.bin := append-kernel | pad-to 12288k | append-rootfs | append-metadata`（适用于 `0:HLOS` 扩容为 **12 MiB** 的第三方 U-Boot/分区表）
> - `IMAGE/recovery.bin := append-kernel | pad-to 6144k | append-rootfs | append-metadata`（适用于原厂 **6 MiB (`6144k`)** `0:HLOS` 分区表！）
> 在 U-Boot Web 界面刷机前，**必须根据 `houyi-probe.sh` 测出的真实 `0:HLOS` 分区大小（`6144 KiB` 还是 `12288 KiB`）选择对应偏移的镜像**！这正是此前社区用户盲刷 `factory.bin` 无法启动的核心原因之一。

---

## 四、eMMC 关键分区职责与保护等级

> 注：实际分区编号（`mmcblk0p1` ~ `mmcblk0pN`）因原厂分区表或第三方大分区表而异，**所有脚本与操作一律通过 `/sys/class/block/mmcblk0p*/uevent` 中的 `PARTNAME` 动态定位，严禁硬编码分区号**。

| 分区名 (`PARTNAME`) | 职责说明 | 保护等级 |
| :--- | :--- | :--- |
| `0:SBL1` / `0:SBL1_1` | 一级引导加载器（PBL 之后运行） | **禁写红线**（写坏只能拆机救砖） |
| `0:MIBIB` | 分区信息块 | **禁写红线** |
| `0:BOOTCONFIG` / `0:BOOTCONFIG1` | 双系统启动槽位状态表 | **只读识别**（除非明确执行双槽切换） |
| `0:QSEE` / `0:QSEE_1` | TrustZone 安全监控固件（负责 AArch64 EL1 切换） | **禁写红线** |
| `0:DEVCFG` / `0:CDT` | SoC 硬件配置与 DDR 参数表（CDT） | **禁写红线**（严禁刷入其他机型 CDT） |
| `0:APPSBLENV` | U-Boot 环境变量区 | 谨慎（升级前必须完整备份） |
| `0:APPSBL` / `0:APPSBL_1` | **U-Boot 本体** | 高危（优先复用现有兼容 U-Boot） |
| `0:ART` | **无线射频校准数据 + 出厂 MAC 地址基准** | **最高禁写红线（绝对禁止修改/擦除，备份禁止公开）** |
| `0:ETHPHYFW` | 以太网 PHY 固件（如存在） | **禁写红线** |
| `0:HLOS` / `0:HLOS_1` | Linux FIT 内核分区（通常 6 MiB 或大分区 12 MiB） | 固件写入区 |
| `rootfs` / `rootfs_1` | SquashFS 只读根文件系统 + `rootfs_data` loop overlay | 固件写入区 |
| `rootfs_data` / `overlay`（视分区表） | 用户持久化配置层（UCI、Tailscale 状态等） | 升级时可选保留或重置 |
