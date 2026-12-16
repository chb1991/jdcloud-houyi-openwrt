# 10. 软件源配置、KMOD 匹配机制与后续版本升级维护方案

## 一、为什么自编译 OpenWrt 不能直接混装官方公网软件源的 KMOD？

OpenWrt 的内核模块包（`kmod-*`）包含由内核配置（`.config` 中所有内核符号哈希）计算出的严格 **`vermagic`** 指纹（例如 `kernel (= 6.12.x-1-<32位vermagic哈希>)`）。任何第三方公网镜像源（如 `downloads.openwrt.org` 或腾讯云镜像）的 `vermagic` 均与自编译定制固件不同：
- **用户态纯应用包**（`.ipk` / `.apk`，架构 `aarch64_cortex-a53`）：只要 libc / 依赖库 ABI 兼容即可安装；
- **内核模块包（`kmod-*`）**：**必须且只能**使用同一次 GitHub Actions 构建归档输出的 **`kmods-<内核版本>-<edition>.tar.gz`**（或完整 `packages-<version>-<edition>.tar.gz`）安装！**严禁使用 `opkg install --force-depends` 强装异源 `kmod-*`**，否则极易导致 `insmod` 失败甚至内核崩溃（Kernel Panic）。

---

## 二、本项目的配套软件源方案（零公网依赖、100% vermagic 匹配）

经实机 Ubuntu 24.04 `make defconfig` 验证，当前锁定的 Lean LEDE (`acdca39b5`, LuCI `openwrt-25.12`) 与备用源码均默认启用新一代 **`apk-openssl` (`CONFIG_USE_APK=y`)** 包管理器及图形界面 **`luci-app-package-manager`**（若未来切换旧分支使用 `opkg`，构建脚本亦自动兼容导出 `usign-key-build.pub`）。

本项目在 GitHub Actions 中默认开启 **`all_kmods=true` (`CONFIG_ALL_KMODS=y`)**，并将可选工具（`tcpdump`、`iperf3`、`wireguard-tools`、`kmod-wireguard`、`luci-proto-wireguard`、`luci-theme-argon`）编译为独立安装包（`=m`），每次构建自动输出：
1. `kmods-<kernel-vermagic>-<edition>.tar.gz`：与本次固件内核 100% 匹配的完整 KMOD 仓库；
2. `packages-<version>-<edition>.tar.gz`：包含 `targets/qualcommax/ipq50xx/packages`（全部 KMOD）+ `packages/aarch64_cortex-a53`（全部应用/可选包与 `packages.adb` 索引）；
3. `apk-public-key.pem`（或 `usign-key-build.pub`）：本次构建的软件包签名公钥。

### 使用方法 A：单包按需直接安装（最常用，无需搭建服务器）
例如临时排障需要抓包工具 `tcpdump` 或测速工具 `iperf3`：
1. 在电脑解压当次构建产物的 `packages-<version>-<edition>.tar.gz`；
2. 将对应的 `.apk` 包（如 `libpcap1-*.apk` 与 `tcpdump-*.apk`，或 `iperf3-*.apk`）通过 `scp -O` 传至路由器 `/tmp/`；
3. 在路由器执行（若已导入 `apk-public-key.pem` 无需 `--allow-untrusted`）：
   ```sh
   apk add --allow-untrusted /tmp/*.apk
   # 排障完毕后如需卸载保持精简：
   apk del tcpdump
   ```
   > 若处于旧版 `opkg` 环境则对应为 `opkg install /tmp/*.ipk`。

### 使用方法 B：挂载为局域网本地软件源（支持 LuCI「软件包」页面与 `apk update && apk add` 自动解析依赖）
1. 将 `packages-<version>-<edition>.tar.gz` 解压到家庭内网 HTTP 目录（例如 Homelab 服务器 `http://192.168.10.100:8080/houyi-repo/`）；
2. 将同次构建产物的 `apk-public-key.pem` 复制到路由器 `/etc/apk/keys/houyi-build.pem`（保持包签名校验开启！）；
3. 在路由器 `/etc/apk/repositories.d/customfeeds.list` 中写入本地源地址：
   ```text
   http://192.168.10.100:8080/houyi-repo/targets/qualcommax/ipq50xx/packages/packages.adb
   http://192.168.10.100:8080/houyi-repo/packages/aarch64_cortex-a53/base/packages.adb
   http://192.168.10.100:8080/houyi-repo/packages/aarch64_cortex-a53/luci/packages.adb
   http://192.168.10.100:8080/houyi-repo/packages/aarch64_cortex-a53/packages/packages.adb
   http://192.168.10.100:8080/houyi-repo/packages/aarch64_cortex-a53/routing/packages.adb
   http://192.168.10.100:8080/houyi-repo/packages/aarch64_cortex-a53/helloworld/packages.adb
   ```
4. 执行 `apk update && apk add tcpdump iperf3 wireguard-tools luci-proto-wireguard luci-theme-argon` 即可秒级校验签名并自动安装全部依赖！

---

## 三、可持续版本升级与长期维护流程

本项目采用 **Git 锁版本可复现工程化模式（`sources.lock`）**，坚决不跑每日自动追新（Daily Build）：

### 1. 何时需要升级版本？
- **不需要升级**：系统稳定运行、WAN 未暴露任何管理端口时，无需为普通无关插件更新频繁刷机；
- **建议按季度或按需升级**：当 Linux 6.12 LTS / OpenSSL / Dropbear / Dnsmasq 披露高危安全漏洞，或 Xray Reality / Tailscale 协议版本需要跨代升级时。

### 2. 标准维护四步曲
1. **锁版本推进（`sources.lock`）**：
   - 查阅 `coolsnowwolf/lede`、`coolsnowwolf/packages`、`coolsnowwolf/luci` 最新稳定 Commit SHA，更新 [`sources.lock`](../sources.lock) 中的对应哈希；
   - 更新 [`CHANGELOG.md`](../CHANGELOG.md) 与新版本号（如 `0.2.0`）。
2. **手动触发 GitHub Actions 构建与静态门禁校验**：
   - 在 GitHub Actions 页面点击 **Build HouyiWrt (JDCloud RE-CS-03) → Run workflow**，选择 `edition=wired`（或先编 `standard`）、输入新版本号 `0.2.0`；
   - 工作流自动校验补丁应用（`git apply --check`）、Kconfig 契约（`check-config.sh`）及固件结构完整性（`check-images.py`）。
3. **升级前快速备份**：
   - 在 LuCI → 系统 → 备份与升级 下载一份最新配置备份 `backup-Houyi-*.tar.gz`（大版本跨内核升级时再跑一次 `Backup-Houyi.ps1`）。
4. **刷入 `sysupgrade.bin` 与回归验证**：
   - 校验 `sha256sums` 无误后，在 LuCI 上传 `*-squashfs-sysupgrade.bin`（同源小版本更新可保留配置；跨大版本内核建议不保留配置干净重导核心设置）；
   - 升级后运行 `docs/09-acceptance-tests.md` 第二节的 **一键基线采样命令**，确认 `houyi-nss status`、PassWall、Tailscale 与 Homelab Portal 状态正常，并在 GitHub Release 中将该版本由 `Draft / Pre-release` 转为正式 `Latest Release`。
