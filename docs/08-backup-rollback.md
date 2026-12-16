# 08. 刷机前全量备份、SHA256 校验与分级救砖回滚手册

> **保密警告**：备份目录中包含本机独有的 **`0:ART`（无线校准与出厂 MAC）**、**eMMC 序列号** 以及 **`sysupgrade-config-backup.tar.gz`（含宽带账号密码、SSH 密钥、代理节点等）**。  
> - 必须在本地电脑与独立离线介质（如 U 盘/NAS）各保存一份（共 2 份）；  
> - **严禁将备份文件上传至 GitHub 仓库、公开网盘或论坛附件**（本项目 `.gitignore` 已默认拦截常见备份文件名）。

---

## 一、刷机前完整备份方案（只读，按真实分区名识别）

### 方案 A（推荐）：Windows 端一键全量流式备份脚本 `Backup-Houyi.ps1`
在 Windows PowerShell 执行：
```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\host\Backup-Houyi.ps1 -Router <当前路由IP>
```
脚本自动完成以下工作（全程**不向路由器 eMMC 写入任何数据**）：
1. 读取路由器 `/sys/class/block/mmcblk*p*/uevent` 中的真实 `PARTNAME`、`START_LBA` 与扇区长度，生成 `partition-map.txt`（同时附带供 U-Boot `mmc write` 急救参考的十六进制起始扇区与扇区数，彻底杜绝照搬他人分区编号）；
2. 完整备份 **主 GPT 表 (`GPT-primary.bin`, LBA `0..33`)** 与 **备份 GPT 表 (`GPT-backup.bin`, 末尾 33 扇区)**；
3. 自动备份所有 `≤ 600 MiB` 的系统与专有硬件分区（涵盖 `0:SBL1`、`0:MIBIB`、`0:BOOTCONFIG`、`0:BOOTCONFIG1`、`0:QSEE`、`0:DEVCFG`、`0:CDT`、`0:APPSBLENV`、`0:APPSBL`、`0:ART`、`0:ETHPHYFW`、以及**当前正在运行的整套 Nwrt 内核与根文件系统 `0:HLOS` / `rootfs` / `0:HLOS_1` / `rootfs_1`**！）；
4. 调用 `sysupgrade -b` 导出当前 Nwrt 的系统配置压缩包 `sysupgrade-config-backup.tar.gz`；
5. **端到端 SHA256 双重校验**：路由器端在发送前计算一次 `sha256sum`，Windows 接收落盘后用 `.NET SHA256` 重新计算比对，任何 1 比特不一致立即报错退出，并生成标准 `SHA256SUMS` 清单。

### 备份完整性复核命令
每次刷机前，在备份目录内执行以下命令确认所有 `.bin` 文件完好无损：
```powershell
# Windows PowerShell 复核全部备份文件 SHA256
Get-Content .\SHA256SUMS | ForEach-Object {
  $want, $file = $_ -split '\s+', 2
  $got = (Get-FileHash -Algorithm SHA256 $file).Hash.ToLower()
  if ($got -ne $want) { Write-Error "校验失败: $file" } else { "OK  $file" }
}
```

---

## 二、现有 Nwrt 固件 1:1 无损回滚方案

因为 `Backup-Houyi.ps1` 已经把当前机器上实际运行的 `0_HLOS.bin` 与 `rootfs.bin`（以及如有副槽位 `0_HLOS_1.bin` / `rootfs_1.bin`）按原样扇区完整保存了下来，您**甚至不需要寻找当年刷入的 Nwrt 原始安装包**，即可随时 100% 字节级还原回现在的 Nwrt 系统！

### 回滚方式 1：无需拆机，通过 U-Boot Web 界面一键回滚到当前 Nwrt
在您的电脑备份目录中，根据 `partition-map.txt` 记录的 `0:HLOS` 字节大小（例如原厂 `6,291,456` 字节 = `6144 KiB`，或大分区 `12,582,912` 字节 = `12288 KiB`），将备份好的 `0_HLOS.bin` 与 `rootfs.bin` 拼接成一个可供 U-Boot Web 直接刷入的 `nwrt-rollback-factory.bin`：

```powershell
# 在备份目录内运行（自动读取备份下来的 0_HLOS.bin 真实大小，零硬编码！）
$hlos = [IO.File]::ReadAllBytes("$PWD\0_HLOS.bin")
$root = [IO.File]::ReadAllBytes("$PWD\rootfs.bin")
$out  = "$PWD\nwrt-rollback-factory.bin"
$fs = [IO.File]::Open($out, [IO.FileMode]::Create)
$fs.Write($hlos, 0, $hlos.Length)
$fs.Write($root, 0, $root.Length)
$fs.Close()
Get-FileHash -Algorithm SHA256 $out
```
> **原理**：`0_HLOS.bin` 是对整个 `0:HLOS` 分区的全长镜像（本身长度即精确等于 `0:HLOS` 分区大小），紧接拼上 `rootfs.bin` 后，U-Boot Web 从 `0:HLOS` 起点连续写入时，`0_HLOS.bin` 精确填满 `0:HLOS`，`rootfs.bin` 精确从 `rootfs` 分区第 0 扇区开始还原！刷完进入 Nwrt 后，在 Nwrt 后台上传 `sysupgrade-config-backup.tar.gz` 恢复配置（或连 `rootfs_data.bin` 一并恢复），即可原样回到刷机前状态。

---

## 三、异常场景分级恢复操作规程（SOP）

### 场景 1：刷入新固件后无法启动（指示灯异常、长时间无法进系统）
1. **不要慌张，只要未动 `0:SBL1`/`0:QSEE`/`0:APPSBL`，U-Boot 100% 完好。**
2. 拔电 → 电脑有线网卡设静态 IP `192.168.1.11/24` → 按住机身 **JOY 键** 插电 6 秒 → 浏览器打开 `http://192.168.1.1`。
3. 检查之前所刷镜像是否选错了 `6144k` (`recovery.bin`) 与 `12288k` (`factory.bin`)：
   - 若选错，改刷正确填充尺寸的镜像；
   - 若仍无法启动，直接在 `http://192.168.1.1` 上传第二节合成的 **`nwrt-rollback-factory.bin`**，3 分钟内即可无损回到原 Nwrt 系统，随后检查原因。

### 场景 2：新固件已启动（指示灯变蓝常亮），但有线网口拿不到 DHCP / 无法访问后台
1. **第一步：测试静态 IP 直连**  
   将电脑网卡手动设为 `192.168.10.11`（掩码 `255.255.255.0`，网关 `192.168.10.1`），依次把网线插在机身 **3 个 LAN 口** 及 **WAN 口** 上分别 `ping 192.168.10.1` 与 `ping 192.168.1.1`（排查物理口顺序差异或默认网段未生效）。
2. **第二步：进入 OpenWrt Failsafe 安全模式（免拆机）**  
   断电重插，待启动指示灯开始闪烁时连按 **Reset 键**（指示灯变为极快频闪即进入 Failsafe），电脑设静态 IP `192.168.1.2/24`，尝试 `ssh root@192.168.1.1`（Failsafe 下固定 `192.168.1.1` 无密码）。若能进入，执行 `firstboot -y && reboot` 或导出 `dmesg` 排查。
3. **第三步：一键 U-Boot Web 回滚**  
   若物理有线驱动在当前版本未正常初始化，直接断电按住 **JOY 键** 进入 U-Boot Web（U-Boot 使用自身独立的精简 PHY 驱动，不受 Linux 固件影响），刷回 `nwrt-rollback-factory.bin` 或切换到本项目备用源码 (`source=backup-nss-edma`) 构建的 DSA 版固件。

### 场景 3：极端故障 —— TTL 串口 + TFTP 终极救砖方案
若需通过板载 UART TTL 救砖（仅在 Web 恢复也无法进入时才需要拆机）：
- **串口参数**：`3.3V` TTL 电平（**严禁接 5V 或 VCC 针脚！仅接 GND / TX / RX**），波特率 `115200`，数据位 `8`，无校验 `N`，停止位 `1`，**关闭硬件/软件流控**。
- **中断 U-Boot**：上电瞬间根据 U-Boot 提示输入回车或 `jdqca` 进入 `IPQ5018#` 命令行。
- **在 U-Boot 中临时开启 Web 刷机页面**：
  ```text
  setenv ipaddr 192.168.1.1
  setenv serverip 192.168.1.11
  httpd 192.168.1.1/24
  ```
- **或通过 TFTP 按 `partition-map.txt` 记录的本机精确扇区号恢复备份分区**（以下 `<START_HEX>` 与 `<COUNT_HEX>` **必须取自您自己备份目录中的 `partition-map.txt`**，严禁盲抄示例数值）：
  ```text
  mmc dev 0
  setenv ipaddr 192.168.1.1
  setenv serverip 192.168.1.11
  tftpboot 0x44000000 0_HLOS.bin
  mmc write 0x44000000 <0:HLOS的START_HEX> <0:HLOS的COUNT_HEX>
  tftpboot 0x44000000 rootfs.bin
  mmc write 0x44000000 <rootfs的START_HEX> <rootfs的COUNT_HEX>
  reset
  ```
