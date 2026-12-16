# 03. IPQ5018 NSS / EDMA / PPE 硬件加速与代理兼容性专项

## 一、IPQ5018 硬件加速架构与本固件支持矩阵

高通 IPQ5018 属于 Maple 架构，片内集成单核 **NSS (Network Subsystem)** 网络协处理器、**EDMA (Enhanced DMA)** 数据通路与二层交换引擎。在 Lean LEDE (`qualcommax/ipq50xx_64`) 中，完整加速链由以下组件协同完成：

| 组件 / 功能 | 驱动 / 软件包名 | 本固件策略 | 硬件与源码实证说明 |
| :--- | :--- | :--- | :--- |
| **NSS 协处理器固件** | `nss-firmware-ipq5018` | **预装启用 (`=y`)** | 安装 `BIN-NSS.FW.12.1-022-MP.R` (`retail_router0.bin` → `/lib/firmware/qca-nss0.bin`)，修复 Lean `ipq50xx/target.mk` 默认未打包问题 |
| **交换机与 PHY 控制** | `kmod-qca-ssdk` + `qca-ssdk-shell` | **预装启用 (`=y`)** | 驱动片内 `ess-switch` 与外置 `QCA8337`（`mdio1`，GPIO 39 复位），提供 `ssdk_sh` 链路状态查询 |
| **有线数据平面 (EDMA)** | `kmod-qca-nss-dp` | **预装启用 (`=y`)** | 接管 `dp1` (`eth0`/WAN) 与 `dp2` (`eth1`/LAN SGMII 上联口) 收发包环 |
| **NSS 核心驱动** | `kmod-qca-nss-drv` | **预装启用 (`=y`)** | 负责 NSS NPU 引导、RPS 多核分发与 N2H（NSS-to-Host）队列通信；编译开启 `NSS_DRV_PPE_ENABLE`、`NSS_DRV_IPV6_ENABLE`、`NSS_DRV_PPPOE_ENABLE`、`NSS_DRV_VIRT_IF_ENABLE` |
| **连接分类与下发引擎 (ECM)** | `kmod-qca-nss-ecm` | **预装启用 (`=y`)** | 基于 Linux `nf_conntrack` 事件跟踪连接，默认延迟 **24 个包 (`accel_delay_pkts=24`)** 后将合规连接下发至 NSS 硬件卸载 |
| **IPv4 NAT / 路由加速** | `ecm_nss_ipv4` | **开启** | 普通直连 TCP/UDP NAT 与三层路由在首 24 个包建连及策略判定完成后由 NSS 线速转发，CPU 接近 0% 占用 |
| **IPv6 转发加速** | `ecm_nss_ipv6` | **开启** | 原生 IPv6 路由转发连接经 conntrack 放行后下发 NSS（不绕过未放行的 WAN 入站防火墙规则） |
| **PPPoE 硬件卸载** | `kmod-qca-nss-drv-pppoe` | **预装启用 (`=y`)** | 主路由 PPPoE 拨号场景下由 NSS 硬件完成 PPPoE 封装/解封装，消除单核软中断瓶颈 |
| **802.1Q VLAN 加速** | `kmod-qca-ssdk` + `kmod-qca-nss-ecm` | **开启** | IPQ5018（Maple）无 IPQ60xx/807x 专属 PPE VSI 表（`qca-nss-drv-vlan-mgr` 仅限 `ipq60xx`/`ipq807x`）；由 QCA8337 硬件 VLAN 表与 ECM 802.1Q 跟踪加速 |
| **Bridge 二层桥接加速** | `kmod-qca-ssdk` + `kmod-qca-nss-ecm` | **开启** | 同上，`qca-nss-drv-bridge-mgr` 仅限 `ipq60xx`/`ipq807x`；后羿 LAN1~LAN3 同网段流量直接在 QCA8337 交换芯片内线速硬件转发，跨桥流量由 ECM `enable_bridge_filtering` 处理 |
| **fw4 软件 / 硬件 Flow Offloading** | `firewall.@defaults[0].flow_offloading` | **强制关闭 (`0`)** | Linux `nft_flow_offload` 与 `qca-nss-ecm` 会同时争抢同一条 `nf_conntrack` 状态并破坏统计与连接回收，**严禁与 ECM 同时开启** |
| **Shortcut-FE (SFE) / TurboACC** | `luci-app-turboacc` / `kmod-shortcut-fe` | **彻底移除** | 与 NSS ECM 属于互斥加速栈，同时存在会导致内核崩溃或透明代理全面失效 |

---

## 二、NSS 与 PassWall / TProxy / 策略路由 / Tailscale / 防火墙兼容性深度排查

这是高通 NSS 路由作为透明代理网关时最核心的技术难点。逐项核查机理与本固件防护设计如下：

### 1. NSS 是否会绕过 PassWall 的透明代理规则（Redirect / TProxy）？
- **正常运行机理（不会绕过新连接）**：
  - PassWall (`nftables` 模式) 在 `dstnat`（TCP Redirect）或 `mangle prerouting`（UDP/TCP TProxy，打 `fwmark 0x50005731` 并策略路由至 `local` 表送入本地 `xray` 套接字）拦截需要代理的流量。
  - 对于被 Redirect 或 TProxy 接管的连接，实际上拆分为两段独立 Socket：**「局域网客户端 ↔ 路由器本机 `xray` 进程」** 与 **「路由器本机 `xray` 进程 ↔ 远端 VLESS Reality 服务器」**。这两段都是终结于路由器本机用户态（Local-In / Local-Out）的流量，而不是直通转发（Forwarding）流；ECM 不会将发往本机 TProxy 套接字的流量直接短路到 WAN 口，远端加密连接则只是本机发往 VPS IP 的普通 TLS 流。
  - 对于命中 `chnroute` / `direct_list` 的**国内直连连接**，首包在 Linux 协议栈走完 `nftables` `PSW` 链（判定 `return` 不打标）与 `fw4` NAT 后，累计满 `24` 个数据包（`accel_delay_pkts=24`）才由 ECM 下发到 NSS 硬件加速。因此：**国外代理流量精准走 Xray，国内直连大流量自动走 NSS 硬件卸载**。
- **真实风险场景（规则切换瞬间的「存量已加速连接」绕过）及本固件修复**：
  - **问题根源**：一旦某条长连接（如 QUIC/长效 TCP）在 PassWall **未开启**或处于**直连规则**时已经被下发到 NSS NPU，后续数据包由 NSS 硬件直接转发，**不再经过 Linux `nftables` 钩子**。此时若用户在 LuCI 启动 PassWall 或把某域名/IP 改为代理，存量 NSS 连接会继续直连直到超时！反之亦然。
  - **本固件根治机制（事件驱动，零轮询）**：
    1. 内置 `/usr/share/houyi/ecm-flush.sh` 并注册为 `firewall4` 脚本包含项（`firewall.houyi_ecm_flush`，`fw4_compatible=1`）；
    2. 内置 `procd` 触发服务 `/etc/init.d/houyi-nss-guard`：开机在 PassWall 启动延迟结束后自动执行一次清理，并通过 `procd_add_config_trigger` 监听 `passwall`、`firewall`、`network` 配置变更——一旦配置保存应用，立即向 `/sys/kernel/debug/ecm/ecm_db/defunct_all` 写入 `1`，强制所有已加速流退回 Linux 慢路径按最新 `nftables` 规则重新分类！

### 2. NSS 是否导致 TProxy、策略路由、`fwmark` 流量标记失效？
- **结论**：不会。
  - TProxy 依赖 `kmod-nft-tproxy`、`kmod-nft-socket`、`ip rule fwmark 0x50005731 lookup 100` 以及 `rp_filter=0` + `src_valid_mark=0`。
  - 本固件已在 `check-config.sh` 中强制校验 `kmod-nft-tproxy=y` 与 `kmod-nft-socket=y`；PassWall `nftables.sh` 启动时自动设置 `rp_filter=0` 并清除 `src_valid_mark=0`（专门规避与 Tailscale 标记校验的冲突），且 `FWMARK="0x50005731"` 故意留空 `0x00ff0000` 比特域，不与 Tailscale 的 `0x80000` 掩码冲突。

### 3. NSS 是否影响 Tailscale 子网路由？
- **结论**：不会。
  - Tailscale 使用虚拟 TUN 接口 `tailscale0`（三层点对点用户态 WireGuard 隧道）。ECM 无法跨越用户态加密的 `tailscale0` TUN 设备做二层/三层硬件短路，因此进出 `tailscale0` 的子网路由包自然留在 Linux 内核与 `tailscaled` 处理；而 `tailscaled` 与对端节点在公网/局域网之间建立的外部 UDP `41641` WireGuard 密文长连接本身是标准 UDP 流，不与子网路由策略冲突。

### 4. NSS 是否造成 DNS 分流异常？
- **结论**：不会。
  - 局域网客户端默认将 DNS 发往路由器 `192.168.10.1:53`（本机 `dnsmasq-full` → `ChinaDNS-NG` / `xray` 远程 TCP DNS），或被 PassWall `PSW_DNS` `dstnat` 重定向到本机端口。终结于本机端口的 UDP/TCP 53 短报文既不满足转发拓扑，也通常远少于 `24` 个包的 ECM 加速阈值，完全走 Linux 本地协议栈。

### 5. NSS 是否影响 IPv6 防火墙、连接跟踪状态或设备管理流量？
- **IPv6 防火墙**：ECM 仅在 Linux `nf_conntrack` 已确认建连（`ESTABLISHED`）且转发路径走通 24 个包后才建立 NSS 规则。WAN 口主动发起的未授权 IPv6 入站连接在首包即被 `fw4` `wan` 区域 `input=REJECT / forward=REJECT` 丢弃，绝不会被 ECM 放行。
- **连接跟踪（Conntrack）状态同步**：`kmod-qca-nss-ecm` 编译时强制开启内核 `CONFIG_NF_CONNTRACK_EVENTS=y`，NSS 硬件周期性向 Linux conntrack 回写字节计数与保活时间戳，不会出现“硬件还在跑、Linux conntrack 已超时断开”的假死现象。
- **设备管理流量（SSH / LuCI HTTP & HTTPS / ubus）**：全部属于发往路由器自身 IP 的 Local-In 流量，不进入 NSS 转发卸载，管理会话绝对安全。

---

## 三、NSS 运维、状态查询、临时关闭与故障排查命令手册

固件内置专用管理工具 **`/usr/sbin/houyi-nss`**（同时为 LuCI 首页状态面板与 Homelab Portal `ubus call houyi nss` 提供数据）：

```sh
# 1. 一键查看 NSS/SSDK/DP/DRV/ECM 模块状态、固件加载、ECM 跟踪连接数与冲突检查
houyi-nss status

# 2. 查看 NSS 协处理器底层硬件包计数（ipv4 / ipv6 / pppoe / n2h / gmac / eth_rx）
houyi-nss stats

# 3. 查看当前被 ECM 跟踪/加速的具体连接明细（前 40 条，可指定行数）
houyi-nss conns 60

# 4. 查看有线 WAN (eth0) 与 LAN 交换芯片 (QCA8337 Port 1~3) 协商速率和双工状态
houyi-nss ports

# 5. 强制清空所有已卸载的硬件连接（令所有流量立即回退 Linux 重新走防火墙/代理规则）
houyi-nss flush

# 6. 临时关闭 NSS 硬件加速（排障黄金手段：立即卸载 ECM，所有流量走纯 Linux 内核，重启恢复）
houyi-nss disable

# 7. 永久关闭 / 重新开启 NSS 硬件加速（写入开机自启配置）
houyi-nss disable --persist
houyi-nss enable --persist

# 8. 一键导出完整排障诊断包（含 status/stats/ecm_dump/dmesg/logread/nftables/策略路由）
houyi-nss diag
```

### 代理或网络异常时的 30 秒定位法
若怀疑某个连接异常由 NSS 引起，无需重刷固件：直接 SSH 执行 **`houyi-nss disable`**。
- 若关闭 ECM 后现象立即消失 → 确认为 ECM 分类兼容问题，执行 `houyi-nss diag` 保存现场；
- 若关闭 ECM 后现象依旧 → 100% 排除 NSS 加速原因，直接按常规 `nft list ruleset` / PassWall 日志 / `ip rule` 排查。
