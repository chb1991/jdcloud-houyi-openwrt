# 05. LuCI 管理后台与 Homelab Portal 接入指南

## 一、LuCI 管理后台设计

1. **主题与响应速度**：
   - 默认采用 OpenWrt 官方原生 **`luci-theme-bootstrap`**（零外部 CDN 请求、无重型 CSS 动画、桌面与手机自适应极快），彻底移除 Lean 默认的 `luci-theme-design`。
   - `luci-theme-argon` 以独立安装包（`=m`）形式随构建产物归档在 `packages-*.tar.gz` 中，如需切换可按需安装，不强制塞入基础镜像。
2. **语言与菜单精简**：
   - 默认简体中文（`zh_cn` / `CONFIG_LUCI_LANG_zh_Hans=y`），时区 `Asia/Shanghai (CST-8)`。
   - 因未预装任何冗余 NAS/下载/UPnP/DDNS/多代理插件，LuCI 顶部与二级菜单仅保留：**状态**（含 CPU 温度/负载/内存/存储/运行时间 + **NSS 硬件加速与有线网口面板**）、**系统**（管理权、软件包、启动项、挂载点、备份与升级、重启）、**服务**（**PassWall**、**Tailscale**）、**网络**（接口、路由、DHCP/DNS、防火墙、诊断）。Wired NSS 版无“无线”菜单。
3. **身份认证安全**：
   - **移除了 Lean `default-settings` 中硬编码写入 `/etc/shadow` 的通用弱密码 `password`**。
   - 首次刷入后 `root` 处于 OpenWrt 标准未设密初始态（仅限局域网 LAN 访问，LuCI 顶部横幅强提示立即修改密码），管理员首次登录后必须自行设置高强度密码与 SSH 公钥；WAN 口防火墙默认 `input=REJECT`，杜绝公网暴露。
   - 同时支持 HTTP 与 HTTPS（`luci-ssl-openssl`）访问，默认不强制将 HTTP 302 跳转至自签名 HTTPS（`redirect_https='0'`），方便局域网反代与内网探针按需选择协议。

---

## 二、Homelab Portal 兼容性与受认证只读监控接口

固件未部署任何重型 Agent（无 Prometheus node_exporter、无 Telegraf、无 Netdata、无未认证裸 HTTP 端口），而是完全复用 OpenWrt 原生轻量的 **`uhttpd-mod-ubus` + `rpcd`** 架构，并新增了只读聚合对象 `houyi` 与最小权限 ACL `houyi-monitor`。

### 1. 内置 `ubus` 监控方法（需认证 Session，匿名无法调用）

| `ubus` 对象与方法 | 返回核心指标 |
| :--- | :--- |
| `houyi` → `status` | `uptime`（秒）、`load1`/`load5`/`load15`、`cpus`、`cpu_busy_pct`（1 秒采样 CPU 繁忙百分比）、`memory_kib`（`total`/`free`/`available`）、`temperatures`（各 `thermal_zone` 毫摄氏度）、`overlay_kib`（存储总量/已用/可用）、`kernel`、`build` |
| `houyi` → `nss` | `qca_ssdk` / `qca_nss_dp` / `qca_nss_drv` / `ecm` 加载布尔值、`ecm_running`、`ecm_connections`（当前硬件跟踪连接数）、`ecm_boot_enabled`、`conntrack`、`fw4_flow_offloading` |
| `houyi` → `ports` | `wan(eth0)` 链路/速率/双工/收发字节数、`switch-port1..4`（QCA8337 各物理口链路/速率/双工）、`lan_uplink_rx_bytes`/`tx_bytes` (`eth1`) |
| 原生 `system` → `board` / `info` | 主机名、型号、内核版本、OpenWrt 发行信息、系统时间与内存概要 |
| 原生 `network.interface` → `dump` | `lan` / `wan` / `wan6` / `tailscale` IPv4/IPv6 地址、网关、DNS、在线时长 |

### 2. 为 Homelab Portal 创建专用只读账号（推荐最小权限方案）

不建议在 Homelab Portal 中直接保存 `root` 密码。可在路由器 SSH 中创建一个仅拥有 `houyi-monitor` 只读权限的 `rpcd` 账号（无法修改任何 UCI 配置、无法执行命令）：

```sh
# 在路由器上生成密码哈希（将 <STRONG_PASSWORD> 替换为随机高强度密码）
HASH="$(uhttpd -m '<STRONG_PASSWORD>')"

uci -q batch <<EOF
add rpcd login
set rpcd.@login[-1].username='portal'
set rpcd.@login[-1].password='$HASH'
add_list rpcd.@login[-1].read='houyi-monitor'
commit rpcd
EOF
/etc/init.d/rpcd reload
```

### 3. Homelab Portal 通过 HTTP JSON-RPC (`POST /ubus`) 调用示例

```bash
# 第一步：获取受限只读 ubus_rpc_session Token（默认有效期 300 秒，可复用）
curl -s http://192.168.10.1/ubus -H 'Content-Type: application/json' -d '{
  "jsonrpc": "2.0", "id": 1, "method": "call",
  "params": [ "00000000000000000000000000000000", "session", "login",
              { "username": "portal", "password": "<STRONG_PASSWORD>" } ]
}'

# 第二步：携带返回的 <SESSION_TOKEN> 查询系统状态 / NSS 状态 / 网口状态
curl -s http://192.168.10.1/ubus -H 'Content-Type: application/json' -d '{
  "jsonrpc": "2.0", "id": 2, "method": "call",
  "params": [ "<SESSION_TOKEN>", "houyi", "status", {} ]
}'

curl -s http://192.168.10.1/ubus -H 'Content-Type: application/json' -d '{
  "jsonrpc": "2.0", "id": 3, "method": "call",
  "params": [ "<SESSION_TOKEN>", "houyi", "nss", {} ]
}'

curl -s http://192.168.10.1/ubus -H 'Content-Type: application/json' -d '{
  "jsonrpc": "2.0", "id": 4, "method": "call",
  "params": [ "<SESSION_TOKEN>", "houyi", "ports", {} ]
}'
```

若 Homelab Portal 通过 **SSH 密钥方式** 采集，也可直接执行只读命令：`ssh root@192.168.10.1 "ubus call houyi status"`。
