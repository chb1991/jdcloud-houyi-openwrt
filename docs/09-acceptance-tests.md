# 09. 实机测试、性能基准与长期稳定性验收方案

> **工程严谨性声明**：**编译成功或静态检查通过 ≠ 实机稳定运行**。  
> 本验收表严格区分五种验证状态：
> 1. **源码已验证**：已通过上游/本仓源码、DTS、Makefile、脚本逻辑核实；
> 2. **编译已通过**：GitHub Actions 构建流水线完整编译生成镜像与包归档；
> 3. **静态检查已通过**：Kconfig 依赖断言 (`check-config.sh`)、Shell/Python/JSON/YAML 语法检查及镜像二进制结构校验 (`check-images.py`) 已通过；
> 4. **实机已验证**：已在用户真实的京东云后羿 RE-CS-03 硬件上实测达标（由刷机后实测填写）；
> 5. **尚未验证**：依赖物理硬件环境，当前处于待实机测试状态。

---

## 一、30 项全量验收矩阵与当前真实状态

| 编号 | 测试项目 | 当前状态 | 实机验收标准（Pass 条件）与验证命令 |
| :---: | :--- | :---: | :--- |
| 01 | **设备正常启动** | 尚未验证（静态检查已通过） | 刷入后 90s 内系统指示灯正常点亮，无反复重启，`uptime` 与 `uname -m` 显示 `aarch64` |
| 02 | **所有有线网口正常工作** | 尚未验证（源码已验证） | 物理 WAN 口 + LAN1/LAN2/LAN3 逐口插千兆设备均在 3s 内协商 `1000Mb/s Full`，无丢包 |
| 03 | **WAN / LAN 接口正确识别** | 源码已验证 & 静态检查已通过 | `0001` 补丁已修正：`br-lan` 绑定 `eth1` (LAN1~3)，`wan`/`wan6` 绑定 `eth0`，物理口与面板丝印一一对应 |
| 04 | **DHCP Server / Client 正常** | 尚未验证（静态检查已通过） | LAN 下挂电脑 3s 内获取 `192.168.10.x/24` 地址与网关；WAN 口设为 DHCP 时正常从上级获址 |
| 05 | **PPPoE 拨号正常** | 尚未验证（静态检查已通过） | WAN 切换 PPPoE 拨号成功获取公网/运营商 IP，重拨与断线自动恢复正常 |
| 06 | **802.1Q VLAN 正常** | 尚未验证（源码已验证） | 创建 `eth0.10` / `eth1.20` 标记子接口及 SSDK VLAN，带标签报文收发正常 |
| 07 | **IPv4 / IPv6 双栈访问正常** | 尚未验证（静态检查已通过） | LAN 客户端 `ping -4`、`ping -6` 正常，DHCPv6-PD / SLAAC 下发正常，WAN 未授权 IPv6 入站被 `fw4` 拒绝 |
| 08 | **NSS 硬件加速状态正确** | 尚未验证（源码/配置已验证） | `houyi-nss status` 显示 `qca_ssdk`/`qca_nss_dp`/`qca_nss_drv`/`ecm` 全部 `loaded`，`qca-nss0.bin` 加载成功，`flow_offloading=0` |
| 09 | **普通有线单向 NAT 吞吐量** | 尚未验证 | WAN↔LAN `iperf3 -c <WAN侧服务器> -P 4 -t 60` 稳定达到 **930~945 Mbps**（千兆线速） |
| 10 | **有线网络双向并发吞吐量** | 尚未验证 | `iperf3 --bidir -P 4 -t 60` 上下行总和稳定 **≥ 1800 Mbps**，无断流或网卡 reset |
| 11 | **千兆 NAT 满负载 CPU 占用** | 尚未验证 | 直连千兆 `iperf3` 满速持续 60s 时，由于 NSS 卸载，双核 A53 总繁忙度 **`< 10%`**（对比 `houyi-nss disable` 关闭加速后软转发高占用形成鲜明差异） |
| 12 | **空闲 CPU 占用** | 尚未验证 | 无业务流量静置 5 分钟后，`ubus call houyi status` 中 `cpu_busy_pct` **`≤ 2%`**，`load1 < 0.10` |
| 13 | **空闲内存占用** | 尚未验证 | 启动稳定 10 分钟后，`MemAvailable` 在 Standard 版 **≥ 250 MiB**，在 Wired 版 **≥ 280 MiB**（总内存约 420~450 MiB 可见，扣除预留区） |
| 14 | **设备工作温度** | 尚未验证 | 室温 25°C 自然散热下，空闲 SoC 温度 **`< 58°C`**，长期高负载 **`< 75°C`**（`houyi-nss` / `ubus call houyi status` 读取 `tsens`） |
| 15 | **空闲及满载整机功耗** | 尚未验证 | 使用 DC/AC 功率计实测：Wired NSS 版有线插满 4 口空闲功耗建议基准 **`< 4.5W`**，满载 **`< 7.5W`**（明显低于双频 Wi-Fi 开启时的 7~11W） |
| 16 | **PassWall TCP / UDP 透明转发** | 尚未验证（源码已验证） | 局域网客户端零代理配置下，国外 TCP 网站及 UDP（如 NTP/QUIC/游戏测试）按分流规则正常经节点转发 |
| 17 | **Xray VLESS Reality 节点连接** | 尚未验证（静态检查已通过） | 导入自建 VLESS + Reality (`xtls-rprx-vision`) 节点，握手延迟正常，多并发压测 `xray` 进程不崩溃、不触发 OOM |
| 18 | **DNS 分流与防泄漏正确性** | 尚未验证（源码已验证） | 国内域名返回国内 CDN IP 且延迟 `< 20ms`；国外域名在 `dnsleaktest.com` / `ipleak.net` 仅显示远端服务器出口 DNS，**0 条本地运营商 DNS 泄漏** |
| 19 | **Tailscale P2P 直连** | 尚未验证（源码已验证） | `tailscale status` 与 `tailscale ping <对端>` 在具备打洞条件下由 `via DERP` 升级为直接 IP:Port P2P 直连；打洞受阻环境下 DERP 备用稳定可用 |
| 20 | **Tailscale 子网路由** | 尚未验证（源码已验证） | 按 `docs/06-passwall-tailscale.md` 发布本站点子网后，远端嘉森(`192.168.31.0/24`)/金叶(`192.168.2.0/24`)与本机 LAN (`192.168.10.0/24`) 双向互通，无跨网段路由冲突 |
| 21 | **PassWall + Tailscale + NSS 三者并发** | 尚未验证（源码已验证） | 三者同时开启时：① 国内直连走 NSS 满速且 CPU `<10%`；② 国外流量走 Xray Reality；③ `100.64.0.0/10` 与家庭三网段互访直连不进 Xray；④ 切换 PassWall 开关瞬间 `houyi-nss-guard` 自动刷新存量连接（日志可见 `ECM flows defuncted`） |
| 22 | **重启后配置完整持久化恢复** | 尚未验证 | 修改密码/网络/防火墙并 `reboot` 及冷断电重启后，`mount` 显示 `/overlay` 挂载在持久化 eMMC 分区（绝非 `/tmp/root`），所有设置 100% 保留 |
| 23 | **24 小时连续运行稳定性** | 尚未验证 | 连续运行 24h，混合代理 + Tailscale + 直连下载流量，0 次意外重启，0 次网口协商掉速 |
| 24 | **72 小时连续运行稳定性** | 尚未验证 | 连续运行 72h，对比第 1h 与第 72h 的 `MemAvailable`、句柄数与 `conntrack` 回收正常 |
| 25 | **168 小时（7 天）长期稳定性** | 尚未验证 | 连续运行 168h 达到长期无人值守生产验收标准 |
| 26 | **eMMC 写入频率检查** | 尚未验证（源码已验证） | 静置及常规转发 1 小时前后对比 `/sys/block/mmcblk0/stat` 第 7 列（sectors written），除首次 `uci commit` 与 Tailscale 密钥更新外**几乎为 0 扇区增长** |
| 27 | **内存泄漏监测** | 尚未验证 | 每 12h 记录 `/proc/meminfo` 中 `MemAvailable`、`Slab`、`SUnreclaim` 及 `ps` 各进程 VSZ/RSS，无单调持续恶化趋势 |
| 28 | **有线断流监测** | 尚未验证 | LAN→网关、LAN→国内公网、LAN→Tailscale 对端连续 `ping -i 0.5` 24h，LAN→网关丢包率 **0.00%** |
| 29 | **内核异常日志审计** | 尚未验证 | `dmesg` 无 `Oops`、`BUG:`、`WARNING:`、`Out of memory`、`NETDEV WATCHDOG`、`nss_coredump` |
| 30 | **Homelab Portal 状态查询兼容性** | 尚未验证（静态检查已通过） | 使用 `portal` 只读账号通过 HTTP JSON-RPC `POST /ubus` 调用 `houyi.status` / `houyi.nss` / `houyi.ports` 返回合法 JSON，未认证请求返回 `Access denied` |

---

## 二、实机一键基线采样命令（刷入后每阶段粘贴执行）

```sh
echo "=== 时间与运行时长 ===" && date && uptime
echo "=== 架构与内核 ===" && uname -a && cat /etc/houyi_build 2>/dev/null
echo "=== 持久化挂载检查（严禁出现 /tmp/root） ===" && mount | grep overlay && df -h /overlay
echo "=== 内存与 Slab ===" && grep -E '^(MemTotal|MemFree|MemAvailable|Slab|SUnreclaim):' /proc/meminfo
echo "=== eMMC 累计写扇区统计 ===" && awk '{print "read_sectors="$3, "write_sectors="$7}' /sys/block/mmcblk0/stat
echo "=== NSS 与有线网口状态 ===" && houyi-nss status && houyi-nss ports
echo "=== ubus Homelab Portal 接口自检 ===" && ubus call houyi status && ubus call houyi nss
echo "=== 内核异常告警扫描 ===" && dmesg | grep -iE 'oops|bug:|Call trace|out of memory|watchdog|coredump|fatal' || echo "无内核异常"
```
