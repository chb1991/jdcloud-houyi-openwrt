# 07. 从 Nwrt (QSDK 12.5 / ARMv7) 迁移与安全刷机方案

> **最高安全准则**：  
> 1. **读写严格分离**：在未运行只读检测脚本 [`houyi-probe.sh`](../scripts/device/houyi-probe.sh) 和全量只读备份 [`Backup-Houyi.ps1`](../scripts/host/Backup-Houyi.ps1)、且未完成人工核对前，**禁止执行任何刷机、写分区或重启操作**。  
> 2. **严禁强制跨平台升级**：**绝对禁止执行 `sysupgrade -F`**！当前 Nwrt 为 ARMv7 32 位 (`ipq50xx/ipq50xx_32`, Linux 5.4.250)，目标固件为 AArch64 64 位 (`qualcommax/ipq50xx`, Linux 6.12)，两者的 `board_name`、分区预期与配置结构均不同，强刷或勾选“保留配置”极易导致变砖或网络配置冲突。  
> 3. **优先复用现有 U-Boot**：只要检测确认当前 U-Boot 支持引导 AArch64 FIT 镜像且具备 Web 恢复界面，**坚决不重刷 `0:APPSBL` (U-Boot)、不改 GPT、绝不碰 `0:ART`**。

---

## 一、第一阶段（只读，零风险）：运行设备探测与全量备份

在您的 Windows 电脑 PowerShell 中依次执行以下**纯只读**步骤（假设当前 Nwrt 管理 IP 为 `192.168.1.1` 或您的实际 IP）：

```powershell
# 1. 上传并运行只读硬件/分区/U-Boot 探测脚本（仅写路由器内存 /tmp）
scp -O .\scripts\device\houyi-probe.sh root@<当前Nwrt_IP>:/tmp/
ssh root@<当前Nwrt_IP> "sh /tmp/houyi-probe.sh"

# 2. 取回探测包（含完整私密包与脱敏包）
scp -O root@<当前Nwrt_IP>:/tmp/houyi-probe-*.tar.gz .

# 3. 执行全量 eMMC 分区只读流式备份（自动按真实 PARTNAME 备份并双向校验 SHA256）
powershell -ExecutionPolicy Bypass -File .\scripts\host\Backup-Houyi.ps1 -Router <当前Nwrt_IP>
```

---

## 二、第二阶段：根据 `report.txt` 判定兼容性与镜像选择（必读决策树）

打开 `houyi-probe-*-PRIVATE.tar.gz` 中的 `report.txt`，重点核查以下 **3 项关键指标**：

### 核查点 A：当前 U-Boot 版本与 AArch64 引导能力（见报告第 5 节）
- **情况 A1（理想，直接复用现有 U-Boot）**：
  - 报告显示 `0:APPSBL` 与 `pmyy uboot.mbn` SHA256 一致（`uboot2.0 version:25.02.06`），或字符串中包含 `Jumping to AARCH64 kernel via monitor` + `u-boot_mod` / `httpd` Web 升级界面。
  - **结论**：现有 U-Boot 原生支持 AArch64 64 位 FIT 内核（`config@mp03.5-c2`）及 JOY 键 Web 救砖，**无需、也禁止修改 U-Boot**。
- **情况 A2（谨慎，32 位旧版或未知 U-Boot）**：
  - 报告中 `0:APPSBL` 未检出 `AARCH64` 相关字符串，或版本早于 2024 年且来源不明。
  - **结论**：切勿直接刷写 eMMC！应优先采用下方 **路径 0（TTL + TFTP 引导 `initramfs-uImage.itb` 内存试运行）** 验证当前 U-Boot 能否完成 `Jumping to AARCH64 kernel via monitor` 跳转。只有在实测卡死于 `Jumping to AARCH64 kernel` 且已备妥 TTL 线与完整 `0:APPSBL` 备份的前提下，才评估更新支持 64 位的 U-Boot。

### 核查点 B：`0:HLOS` 内核分区大小与 GPT 分区表形态（见报告第 2 节与第 14 节）
这是决定 U-Boot Web 刷机时选 **`recovery.bin`** 还是 **`factory.bin`** 的核心依据：

| `report.txt` 中 `0:HLOS` 大小 | 分区表类型 | Lean 源码编译产物应选哪个底包（U-Boot Web 刷入） | 备用源码 (`backup-nss-edma`) 应选哪个底包 |
| :--- | :--- | :--- | :--- |
| **`6144 KiB` (6,291,456 字节，12288 扇区)** | **原厂标准 GPT 分区表**（通常共约 25~27 个分区，`rootfs` ≥ 64 MiB） | 选 **`*-squashfs-recovery.bin`**<br>（内核区填充恰好为 `6144k`，紧接 SquashFS rootfs！） | 选 **`*-squashfs-factory.bin`**<br>（备用源 `factory.bin` 填充即为 `6144k`） |
| **`12288 KiB` (12,582,912 字节，24576 扇区)** | **第三方扩容内核 GPT（大分区表）** | 选 **`*-squashfs-factory.bin`**<br>（Lean 的 `factory.bin` 内核区填充恰好为 `12288k`！） | 不建议直接刷（需调整 pad 为 `12288k` 或恢复原厂 GPT，否则 rootfs 偏移错位） |
| 其他非常规大小（如 `8192 KiB`） | 非标魔改 GPT | **暂停通过 U-Boot Web 刷合并包**！先用 `initramfs` 启动或在已知现系统 `platform.sh` 安全前提下按分区分写 `kernel` + `root` | 同左 |

> **原理解释**：高通 IPQ50xx eMMC 的 U-Boot Web 刷机将整包从 `0:HLOS` 起始扇区连续写入 eMMC，而 `0:HLOS` 紧邻的下一个分区就是 `rootfs`。只有当镜像内的内核填充长度（`pad-to 6144k` 或 `pad-to 12288k`）**严格等于**设备 `0:HLOS` 分区长度时，镜像后半段的 SquashFS 才会精准落在 `rootfs` 分区第 0 字节！

### 核查点 C：能否从当前 Nwrt LuCI 后台直接 `sysupgrade`？
- **结论：首次跨体系迁移（Nwrt 32 位 QSDK → HouyiWrt 64 位）强烈不建议在 Nwrt LuCI 直接点升级，更严禁 `sysupgrade -F`。**
- **原因**：
  1. Nwrt 的 `board_name` 识别为 `jdc ax3000 IPQ5018/AP-MP03.5-C2`（非标准 OpenWrt 的 `jdcloud,re-cs-03`），标准元数据校验会直接拦截拒绝（这是保护机制，不是故障）；
  2. Nwrt 自身的 `/lib/upgrade/platform.sh` 针对 QSDK 12.5 定制，不同版本 Nwrt 对 `sysupgrade-tar` 目录名或 FIT 镜像的处理存在差异；
  3. **正确做法**：首次迁移使用 **U-Boot Web 恢复界面** 刷入与 `0:HLOS` 大小匹配的底包（`6144k` 选 `recovery.bin`，`12288k` 选 `factory.bin`）。一旦刷入本项目的 **Standard NSS** 版之后，未来在本项目各版本（如 **Standard NSS → Wired NSS**，或后续版本更新）之间升级，即可全程在 **LuCI → 系统 → 备份与升级** 直接刷入 `*-squashfs-sysupgrade.bin`！

---

## 三、第三阶段（实际写入操作，确认备份无误后执行）：标准刷机步骤

### 推荐路径 1：通过 U-Boot Web 恢复界面首次刷入 **Standard NSS**（免拆机，最稳妥）

1. **校验下载固件的 SHA256**（必须与构建产物中的 `sha256sums` 完全一致）：
   ```powershell
   Get-FileHash -Algorithm SHA256 .\openwrt-qualcommax-ipq50xx-jdcloud_re-cs-03-squashfs-*.bin
   ```
2. **准备电脑有线网卡**：
   - 拔掉路由器 WAN 口外网网线，用一根确认完好的超五类/六类网线连接 **电脑网口 ↔ 路由器 LAN 口**（若 U-Boot 为特定版本要求插 WAN 口，以您当初刷入 Nwrt 时的网口为准；常见 `uboot2.0 25.02.06` 支持 LAN 口访问 `192.168.1.1`）。
   - 将电脑以太网 IPv4 手动设为静态 IP：`192.168.1.11`，子网掩码 `255.255.255.0`，网关 `192.168.1.1`。
3. **进入 U-Boot Web 刷机模式**：
   - 拔掉后羿电源线；
   - 按住机身顶部的 **JOY 按键（WPS 键）** 不放，插上电源；
   - 持续按住约 **5~8 秒**，观察机身指示灯变化（通常红灯闪烁后变蓝/绿常亮或进入快闪），松开按键；
   - 电脑浏览器访问 `http://192.168.1.1`（确保能打开 `FIRMWARE UPDATE` 页面，**切勿误入 `/uboot.html`、`/art.html` 或 `/mibib.html`**！）。
4. **上传并刷入 Standard NSS 底包**：
   - 根据第二节核查点 B 的结论，选择对应的 **`standard`** 版底包（原厂 `6144k` `0:HLOS` 选 `*-squashfs-recovery.bin`；`12288k` `0:HLOS` 选 `*-squashfs-factory.bin`）；
   - 点击 **Update firmware**，等待机身自动写入并重启（期间**严禁断电**，约需 2~3 分钟）。
5. **首次登录与基础验收**：
   - 将电脑网卡改回 **自动获取 IP (DHCP)**（或手动设为 `192.168.10.11/24`）；
   - 电脑应获取到 `192.168.10.x` 地址，浏览器访问 `http://192.168.10.1`：
     - 立即进入 **系统 → 管理权** 设置高强度管理员密码与 SSH 公钥；
     - SSH 登录 `ssh root@192.168.10.1`，执行 `houyi-nss status` 与 `df -h`（确认 `/overlay` 为持久化 eMMC 分区而非 `/tmp/root`）。

### 可选路径 0（若有 TTL 串口已接好）：TFTP 启动 `initramfs-uImage.itb` 零写入实机测试
如果设备已引出 TTL（`115200 8N1`，无流控），可在**完全不改写 eMMC 任何字节**的前提下先在内存中试运行新固件：
```text
# 在 TTL 看到 U-Boot 提示时中断启动（常见中断词为回车或 jdqca），执行：
setenv ipaddr 192.168.1.2
setenv serverip 192.168.1.11
tftpboot 0x44000000 openwrt-qualcommax-ipq50xx-jdcloud_re-cs-03-initramfs-uImage.itb
bootm 0x44000000
```
内存系统启动后可完整验证 AArch64 内核跳转、4 个有线千兆网口与 NSS 驱动加载；断电重启即 100% 回到原 Nwrt 系统！

---

## 四、第四阶段：从 Standard NSS 平滑升级到长期目标版 **Wired NSS**

在 **Standard NSS** 版实机验证有线 WAN/LAN、NSS 加速、配置持久化（重启不丢配置）、PassWall 与 Tailscale 均正常后：

1. 校验 **Wired NSS** 版 `*-squashfs-sysupgrade.bin` 的 SHA256。
2. 打开 LuCI `http://192.168.10.1` → **系统 → 备份与升级 → 刷写新的固件**。
3. 上传 Wired NSS 的 `*-squashfs-sysupgrade.bin`（同源同架构从 Standard NSS 升 Wired NSS **可以勾选“保留配置”**；系统内置的 `zz-houyi-70-wired` 会在启动后自动清理残留的 `/etc/config/wireless`）。
4. 重启完成后执行 `lsmod | grep -E 'ath11k|mac80211'`（应为空）与 `houyi-nss status`（应显示 `Active` / `loaded`），即正式进入纯有线长期稳定运行状态。
