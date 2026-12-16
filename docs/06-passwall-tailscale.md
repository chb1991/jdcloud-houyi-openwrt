# 06. PassWall（Xray Reality）与 Tailscale 异地组网配置规范

## 一、PassWall + Xray Reality 专项设计

### 1. 编译期精简与预置安全基线
- **唯一代理前端**：仅集成 `luci-app-passwall`（`nftables` 透明代理模式），**不集成** `passwall2`、`ssr-plus`、`openclash`、`homeproxy`。
- **唯一核心二进制**：仅开启 `INCLUDE_Xray`（`xray-core`，已关闭需下载第三方预编译 Clang 的 `CONFIG_XRAY_CORE_NAIVE`）及分流必需的 `chinadns-ng`、`dns2socks`、`ipt2socks`、`geoview`、`v2ray-geoip`/`v2ray-geosite`；**全部关闭** `SingBox`、`Hysteria`、`NaiveProxy`、`Haproxy`、`SmartDNS`、`Shadowsocks-Rust`、`SSR-Libev`、`Simple-Obfs`，杜绝多进程内存膨胀。
- **出厂零敏感信息与零公网暴露**：
  - 默认 `enabled='0'`（关闭状态，导入自建节点后再开启）；
  - 默认 `socks_enabled='0'`，且防火墙 `wan` 区域 `input=REJECT`，**不在公网开放任何代理监听端口**；
  - 不预置任何订阅链接、节点或账号信息。

### 2. VLESS Reality 推荐配置要点（首次进入 LuCI → 服务 → PassWall）
1. **添加自建节点**：类型选 `Xray`，协议选 `VLESS`，传输层 `TCP`（或 `XHTTP`/`gRPC`），流控 `xtls-rprx-vision`，TLS 勾选 `REALITY`，填入自建服务器的 `ServerName (SNI)`、`PublicKey`、`ShortId` 与指纹 `chrome`。
2. **DNS 防泄漏设置**：
   - 分流方式保持默认 `ChinaDNS-NG`；
   - 国内 DNS 设为运营商 DNS 或 `223.5.5.5`；
   - 远程 DNS 模式选 **通过代理请求 TCP DNS**（如 `1.1.1.1` 或 `8.8.8.8`），开启 `DNS 重定向`，确保国外域名解析全程经由 Xray Reality 加密隧道发出，杜绝运营商 DNS 抢答与泄漏。
3. **本机与 Tailscale 流量保护（固件已预置）**：
   - `zz-houyi-40-passwall` 已默认设置 **`localhost_proxy='0'`（路由器本机不代理）**，确保路由器自身的 `tailscaled` 控制面、DERP 探测、STUN 打洞与 NTP 校时永远直连，绝不会被错误送入 Xray 造成环路或 P2P 打洞失败；
   - 已预置 **`udp_no_redir_ports='3478,41641'`**，确保局域网内其他运行 Tailscale 客户端的电脑/手机发出的 STUN (`3478`) 与 WireGuard P2P (`41641`) UDP 报文不被透明代理劫持，保障 P2P 直连成功率；
   - `tailscale.com`、`tailscale.io`、`ts.net` 已写入 `/usr/share/passwall/rules/direct_host`。

---

## 二、家庭四网段与 Tailscale 子网路由规划

### 1. 家庭网络地址空间核对
| 网段名称 | CIDR | PassWall 内置直连规则核查 |
| :--- | :--- | :--- |
| **嘉森** | `192.168.31.0/24` | 属于 `192.168.0.0/16`，已在 PassWall `lanlist_ipv4` (`@psw_lan`) 中，**强制直连不进代理** |
| **金叶** | `192.168.2.0/24` | 属于 `192.168.0.0/16`，已在 `@psw_lan` 中，**强制直连不进代理** |
| **OpenWrt（本机默认）** | `192.168.10.0/24` | 本机默认 LAN IP 已设为 `192.168.10.1/24`（编译时亦可通过 `lan_ip` 参数调整），在 `@psw_lan` 中**强制直连** |
| **Tailscale** | `100.64.0.0/10` | CGNAT 网段已在 PassWall `lanlist_ipv4` 第 3 行（`100.64.0.0/10`）及 IPv6 `fc00::/7`/`fd7a:115c:a1e0::/48` 中，**强制直连不进代理** |

### 2. 固件预置的防冲突与安全机制
1. **绝不自动发布任何子网**：固件出厂仅完成 `tailscaled` 服务（`fw_mode='nftables'`、`--no-logs-no-support`）与 `tailscale` 防火墙区域（允许 `lan <-> tailscale` 互访，**禁止 `tailscale -> wan` 转发**，即默认**不作为 Exit Node**）的基础设施准备。未执行 `tailscale up` 前不加入任何网络、不广播任何网段。
2. **本机直连网段最高优先级保护（防 `--accept-routes` 抢路由）**：
   - 若远端其他节点失误发布了与本机直连 LAN 相同的网段，Tailscale 表 `52`（`ip rule pref 5270`）可能截胡本地局域网流量。
   - 固件内置热插拔脚本 `/etc/hotplug.d/iface/60-houyi-local-subnet-first`：当 `lan` 接口启动时自动插入 `ip rule pref 5200: to <本机LAN网段> lookup main`（优先级高于 Tailscale 的 `5210~5270`），确保直连网段永远走本地二层交换。

### 3. 不同部署位置下的 Tailscale 启动命令规范

> **黄金铁律**：哪台设备物理处在哪一个家庭站点，就**只发布该站点本地独有的网段**，绝不重复发布远端站点的网段！

#### 场景 A：后羿作为独立主路由（WAN 拨号/上级光猫，下挂 `192.168.10.0/24`）
需要发布本机 LAN `192.168.10.0/24`，并接受嘉森（`192.168.31.0/24`）与金叶（`192.168.2.0/24`）节点发布的子网路由：
```sh
tailscale up \
  --advertise-routes=192.168.10.0/24 \
  --accept-routes=true \
  --accept-dns=false \
  --advertise-exit-node=false
```
> 若上级光猫为桥接、后羿自身拥有公网 IPv4/IPv6，欲提升 P2P 直连率，可在确认安全后按需在防火墙放行 WAN UDP `41641` 入站（默认不开放）；在 NAT 后方时无需开端口，Tailscale 会通过 STUN 自动打洞并在失败时无缝回退 DERP 中继。

#### 场景 B：后羿部署在「嘉森 (`192.168.31.0/24`)」内作为旁路由 / 有线代理网关
1. 先将后羿 LAN IP 改为同网段固定地址（如 `192.168.31.2/24`，网关指向主路由 `192.168.31.1`），关闭后羿 LAN 的 DHCP Server（或由主路由下发网关/DNS 指向 `192.168.31.2`）。
2. 若嘉森网内**尚无其他设备**发布 `192.168.31.0/24`，则由后羿发布 `192.168.31.0/24`（并在嘉森主路由添加静态路由：`192.168.2.0/24`、`192.168.10.0/24`、`100.64.0.0/10` 下一跳指向 `192.168.31.2`）：
```sh
tailscale up \
  --advertise-routes=192.168.31.0/24 \
  --accept-routes=true \
  --accept-dns=false \
  --advertise-exit-node=false \
  --snat-subnet-routes=true
```
3. 若嘉森网内**已有另一台设备**发布了 `192.168.31.0/24`，则后羿仅作为客户端接入（`--advertise-routes=""`），避免双节点争抢同一子网路由。

#### 场景 C：后羿部署在「金叶 (`192.168.2.0/24`)」内作为旁路由 / 有线代理网关
与场景 B 同理，仅将网段替换为 `192.168.2.0/24`（如本机 IP `192.168.2.2/24`），且只发布 `192.168.2.0/24`。

> 注：以上所有选项均可在 **LuCI → 服务 → Tailscale** 图形界面中勾选配置，始终保持 **`--accept-dns=false`（禁用 MagicDNS 覆盖，防止破坏 Dnsmasq + PassWall ChinaDNS-NG 分流链）** 与 **`--advertise-exit-node=false`**。
