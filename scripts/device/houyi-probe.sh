#!/bin/sh
# =============================================================================
# houyi-probe.sh  ——  京东云后羿 AX3000 (RE-CS-03) 只读检测脚本
#
# 适用：当前运行中的 Nwrt (QSDK 12.5) / 任意 OpenWrt 系统，busybox ash 即可。
#
# 安全承诺（请审阅后再运行）：
#   * 不写入任何 eMMC 分区、不修改 U-Boot 环境、不改 UCI、不重启、不加载/卸载模块。
#   * 只读取 /proc /sys /dev/mmcblk* 与系统命令输出。
#   * 唯一的写操作：把报告写到 RAM 中的 /tmp/houyi-probe-<时间>/（重启即消失）。
#   * 对分区只做「读取」：dd if=分区 of=/tmp/...（仅读取头部若干 KB）与 sha256sum。
#   * 不调用 fw_setenv / mtd write / sysupgrade / dd of=/dev/* / mkfs / reboot。
#
# 用法：
#   scp -O houyi-probe.sh root@<路由IP>:/tmp/
#   ssh root@<路由IP> "sh /tmp/houyi-probe.sh"
#   scp -O root@<路由IP>:/tmp/houyi-probe-*.tar.gz .
#
# 输出：
#   report.txt            完整报告（含 MAC / 序列号，属于隐私，勿公开）
#   report-redacted.txt   脱敏报告（MAC/序列号/密码字段已遮蔽，可用于求助）
#   devicetree.tgz        /proc/device-tree 原样打包（离线用 dtc 反编译对比）
#   bootconfig*.bin, gpt-primary.bin 等少量头部数据（KB 级）
# =============================================================================

PROBE_VERSION="1.0.0"
TS="$(date +%Y%m%d-%H%M%S 2>/dev/null || echo now)"
OUT="/tmp/houyi-probe-$TS"
REPORT="$OUT/report.txt"
DISK=""

# 已知 U-Boot 指纹（仅用于比对，不会写入设备）
# pmyy-wt/jdc_re-cs-03@37753b7 仓库中的 uboot.mbn：
PMYY_UBOOT_SIZE=543506
PMYY_UBOOT_SHA256="8097946c587389c4b1c80d9f1779f3c454136188ca598b2cf8052c799d3ac996"

# 仅对不超过该大小的分区计算整分区 SHA256（避免长时间读取大分区）
HASH_LIMIT_BYTES=$((64 * 1024 * 1024))

mkdir -p "$OUT" || { echo "无法创建 $OUT"; exit 1; }
: > "$REPORT"

have() { command -v "$1" >/dev/null 2>&1; }

sec() {
	printf '\n==================== %s ====================\n' "$1" >> "$REPORT"
}

# run "<描述>" <命令...>   —— 执行只读命令并记录输出（失败不终止）
run() {
	_d="$1"; shift
	printf '\n--- %s\n$ %s\n' "$_d" "$*" >> "$REPORT"
	"$@" >> "$REPORT" 2>&1 || printf '(exit=%s)\n' "$?" >> "$REPORT"
}

# runsh "<描述>" "<shell 字符串>"
runsh() {
	printf '\n--- %s\n$ %s\n' "$1" "$2" >> "$REPORT"
	sh -c "$2" >> "$REPORT" 2>&1 || printf '(exit=%s)\n' "$?" >> "$REPORT"
}

note() { printf '%s\n' "$*" >> "$REPORT"; }

hexhead() {
	# hexhead <文件或设备> <字节数> [偏移]
	_f="$1"; _n="$2"; _o="${3:-0}"
	if have hexdump; then
		dd if="$_f" bs=1 skip="$_o" count="$_n" 2>/dev/null | hexdump -C
	elif have od; then
		dd if="$_f" bs=1 skip="$_o" count="$_n" 2>/dev/null | od -A x -t x1z
	else
		echo "(无 hexdump/od)"
	fi
}

part_size_bytes() {
	# $1 = mmcblk0pN
	_s="$(cat /sys/class/block/$1/size 2>/dev/null)"
	[ -n "$_s" ] && echo $((_s * 512)) || echo 0
}

part_by_name() {
	# 通过 GPT 分区名找到块设备名（mmcblk0pN）
	for _u in /sys/class/block/mmcblk*p*/uevent; do
		[ -f "$_u" ] || continue
		if grep -q "^PARTNAME=$1\$" "$_u" 2>/dev/null; then
			basename "$(dirname "$_u")"
			return 0
		fi
	done
	return 1
}

echo "[houyi-probe $PROBE_VERSION] 输出目录: $OUT"
echo "只读检测进行中，请勿中断 ..."

# -----------------------------------------------------------------------------
sec "0. 探测元信息"
note "probe_version=$PROBE_VERSION"
note "time=$(date 2>/dev/null)"
note "说明: 本报告由只读脚本生成，未对设备做任何写入（除 /tmp）。"

# -----------------------------------------------------------------------------
sec "1. 系统与架构"
run "内核" uname -a
run "内核版本详情" cat /proc/version
run "内核命令行（判断 root= / 启动槽位）" cat /proc/cmdline
run "CPU" cat /proc/cpuinfo
run "内存" cat /proc/meminfo
runsh "OpenWrt 发行信息" 'cat /etc/openwrt_release; echo; cat /etc/os-release 2>/dev/null; echo; cat /etc/openwrt_version 2>/dev/null'
runsh "设备树 model/compatible" 'tr "\000" "\n" < /proc/device-tree/model; echo; tr "\000" "\n" < /proc/device-tree/compatible'
runsh "board_name（sysupgrade 设备匹配依据）" 'cat /tmp/sysinfo/board_name 2>/dev/null; cat /tmp/sysinfo/model 2>/dev/null'
have ubus && runsh "ubus system board" 'ubus call system board'
runsh "用户态架构（动态链接器/包架构）" 'ls -l /lib/ld-* 2>/dev/null; opkg print-architecture 2>/dev/null || apk --print-arch 2>/dev/null'
run "运行时间与负载" uptime
run "内存占用" free

# -----------------------------------------------------------------------------
sec "2. 存储设备与 GPT 分区（按真实分区名识别，不使用固定编号）"
run "/proc/partitions" cat /proc/partitions
runsh "/proc/mtd（eMMC 机型通常为空）" 'cat /proc/mtd 2>/dev/null || echo "无 /proc/mtd"'

for d in /sys/block/mmcblk[0-9]; do
	[ -d "$d" ] || continue
	n="$(basename "$d")"
	[ -z "$DISK" ] && DISK="$n"
	note ""
	note "### 块设备 $n"
	note "size_sectors=$(cat "$d/size" 2>/dev/null)  ($(( $(cat "$d/size" 2>/dev/null || echo 0) / 2048 )) MiB)"
	for k in name type manfid oemid date serial cid csd fwrev hwrev prv rev life_time pre_eol_info; do
		[ -f "$d/device/$k" ] && note "device/$k=$(cat "$d/device/$k" 2>/dev/null)"
	done
done
runsh "eMMC boot 分区" 'ls -l /dev/mmcblk*boot* 2>/dev/null; for b in /sys/block/mmcblk*boot*; do [ -d "$b" ] && echo "$(basename $b) size_sectors=$(cat $b/size) ro=$(cat $b/force_ro 2>/dev/null)"; done'

note ""
note "### GPT 分区表（来自 sysfs：编号 / 设备 / 分区名 / 起始扇区 / 扇区数 / 大小）"
note "IDX  DEV            PARTNAME                 START_LBA   SECTORS     SIZE"
PARTLIST="$OUT/partitions.tsv"
: > "$PARTLIST"
for p in /sys/class/block/mmcblk[0-9]p*; do
	[ -d "$p" ] || continue
	dev="$(basename "$p")"
	pn="$(grep '^PARTNAME=' "$p/uevent" 2>/dev/null | cut -d= -f2-)"
	idx="$(grep '^PARTN=' "$p/uevent" 2>/dev/null | cut -d= -f2-)"
	st="$(cat "$p/start" 2>/dev/null)"
	sz="$(cat "$p/size" 2>/dev/null)"
	kib=$(( ${sz:-0} / 2 ))
	printf '%-4s %-14s %-24s %-11s %-11s %s KiB\n' "$idx" "$dev" "$pn" "$st" "$sz" "$kib" >> "$REPORT"
	printf '%s\t%s\t%s\t%s\t%s\n' "$idx" "$dev" "$pn" "$st" "$sz" >> "$PARTLIST"
done
sort -n -o "$PARTLIST" "$PARTLIST" 2>/dev/null
note "分区总数: $(wc -l < "$PARTLIST")"
note "提示: 京东云原厂 GPT 与 Nwrt「大分区表」的分区数量/大小不同；pmyy 固件在大分区表上存在配置无法保存问题。"

if [ -n "$DISK" ]; then
	# 主 GPT：LBA0(保护 MBR) + LBA1(GPT 头) + LBA2..33(分区项) = 34 扇区
	dd if="/dev/$DISK" of="$OUT/gpt-primary.bin" bs=512 count=34 2>/dev/null
	total="$(cat /sys/block/$DISK/size 2>/dev/null)"
	if [ -n "$total" ] && [ "$total" -gt 33 ]; then
		dd if="/dev/$DISK" of="$OUT/gpt-backup.bin" bs=512 skip=$((total - 33)) count=33 2>/dev/null
	fi
	run "主 GPT 头 (LBA1) 十六进制" hexhead "$OUT/gpt-primary.bin" 96 512
	runsh "GPT 区域 SHA256" "sha256sum $OUT/gpt-primary.bin $OUT/gpt-backup.bin 2>/dev/null"
	have fdisk && runsh "fdisk -l（如 busybox 支持 GPT）" "fdisk -l /dev/$DISK 2>&1 | head -n 60"
fi

# -----------------------------------------------------------------------------
sec "3. 关键分区指纹（只读 SHA256，仅限 <= 64MiB 的分区）"
note "DEV            PARTNAME                 BYTES        SHA256"
while IFS="$(printf '\t')" read -r idx dev pn st sz; do
	[ -n "$dev" ] || continue
	b=$(( ${sz:-0} * 512 ))
	if [ "$b" -gt 0 ] && [ "$b" -le "$HASH_LIMIT_BYTES" ]; then
		h="$(sha256sum "/dev/$dev" 2>/dev/null | cut -d' ' -f1)"
	else
		h="(跳过: 分区过大或为数据分区)"
	fi
	printf '%-14s %-24s %-12s %s\n' "$dev" "$pn" "$b" "$h" >> "$REPORT"
done < "$PARTLIST"

# -----------------------------------------------------------------------------
sec "4. 当前启动槽位 / BOOTCONFIG（QSDK 双分区机制）"
for bc in 0:BOOTCONFIG 0:BOOTCONFIG1; do
	dev="$(part_by_name "$bc")" || { note "未找到分区 $bc"; continue; }
	safe="$(echo "$bc" | tr ':' '_')"
	dd if="/dev/$dev" of="$OUT/$safe.bin" bs=512 count=8 2>/dev/null
	run "$bc ($dev) 头部 512 字节" hexhead "/dev/$dev" 512
	note ""
	note "解析 $bc（按 QSDK sbl_if_dualboot_info_type_v2：magic,age,numaltpart 后每项 24 字节 = name[16]+primaryboot+upgraded）"
	if have hexdump; then
		magic="$(dd if="/dev/$dev" bs=1 skip=0 count=4 2>/dev/null | hexdump -v -e '1/4 "%08x"')"
		age="$(dd if="/dev/$dev" bs=1 skip=4 count=4 2>/dev/null | hexdump -v -e '1/4 "%u"')"
		num="$(dd if="/dev/$dev" bs=1 skip=8 count=4 2>/dev/null | hexdump -v -e '1/4 "%u"')"
		note "magic=0x$magic age=$age numaltpart=$num"
		i=0
		case "$num" in ''|*[!0-9]*) num=0 ;; esac
		[ "$num" -gt 16 ] && num=16
		while [ "$i" -lt "$num" ]; do
			off=$((12 + i * 24))
			nm="$(dd if="/dev/$dev" bs=1 skip=$off count=16 2>/dev/null | tr -d '\000')"
			pb="$(dd if="/dev/$dev" bs=1 skip=$((off + 16)) count=4 2>/dev/null | hexdump -v -e '1/4 "%u"')"
			up="$(dd if="/dev/$dev" bs=1 skip=$((off + 20)) count=4 2>/dev/null | hexdump -v -e '1/4 "%u"')"
			note "  entry[$i] @0x$(printf '%x' $off) name=\"$nm\" primaryboot=$pb upgraded=$up  (primaryboot 字节偏移=$((off + 16)))"
			i=$((i + 1))
		done
	fi
done
note ""
note "说明: pmyy 补丁读取 BOOTCONFIG 偏移 148 处字节判断 HLOS/HLOS_1。148 = 12 + 5*24 + 16，即 entry[5].primaryboot。"
note "      本项目补丁在写入前会校验 entry[5].name == \"0:HLOS\"，不一致则回退到 HLOS 主槽位。"
runsh "内核 cmdline 中的 root 设备与对应分区名" 'r=$(sed -n "s/.*root=\([^ ]*\).*/\1/p" /proc/cmdline); echo "root=$r"; b=$(basename "$r" 2>/dev/null); [ -n "$b" ] && grep PARTNAME /sys/class/block/$b/uevent 2>/dev/null; grep -o "rootfsname=[^ ]*" /proc/cmdline'

# -----------------------------------------------------------------------------
sec "5. U-Boot 信息（只读：分区字符串指纹 + 环境变量读取）"
for ab in 0:APPSBL 0:APPSBL_1; do
	dev="$(part_by_name "$ab")" || { note "未找到分区 $ab"; continue; }
	note ""
	note "### $ab -> /dev/$dev  大小 $(part_size_bytes "$dev") 字节"
	runsh "$ab 版本/能力相关字符串" "tr -c '[:print:]' '\n' < /dev/$dev | grep -E 'U-Boot 20[0-9][0-9]|uboot2\.0 version|u-boot_mod|AARCH64|AArch64|Jumping to|httpd|Firmware update|MIBIB|ART update|jdqca|IPQ5018#|machid|bootipq|0:HLOS|BOOTCONFIG|nwrt|Nwrt|NWRT' | sort -u | head -n 60"
	# 与 pmyy uboot.mbn 比对：取分区前 N 字节计算 SHA256
	h="$(dd if="/dev/$dev" bs=1 count=$PMYY_UBOOT_SIZE 2>/dev/null | sha256sum | cut -d' ' -f1)"
	if [ "$h" = "$PMYY_UBOOT_SHA256" ]; then
		note "比对结果: $ab 前 $PMYY_UBOOT_SIZE 字节 == pmyy uboot.mbn (uboot2.0 25.02.06)"
	else
		note "比对结果: $ab 与 pmyy uboot.mbn 不一致（该区段 sha256 前 16 位: $(echo "$h" | cut -c1-16)）"
	fi
done
for q in 0:QSEE 0:QSEE_1 0:SBL1 0:SBL1_1 0:DEVCFG 0:CDT; do
	dev="$(part_by_name "$q")" || continue
	runsh "$q 版本字符串" "tr -c '[:print:]' '\n' < /dev/$dev | grep -E 'QC_IMAGE_VERSION_STRING|IMAGE_VARIANT_STRING|OEM_IMAGE_VERSION_STRING|BOOT\.|TZ\.|CDT' | sort -u | head -n 12"
done
runsh "/etc/fw_env.config" 'cat /etc/fw_env.config 2>/dev/null || echo "无 fw_env.config"'
if have fw_printenv && [ -f /etc/fw_env.config ]; then
	run "U-Boot 环境变量（只读）" fw_printenv
else
	note "fw_printenv 不可用或未配置，跳过（不会尝试猜测环境分区）。"
fi

# -----------------------------------------------------------------------------
sec "6. 设备专有数据（ART/校准/MAC）"
PRIV="$OUT/private-identity.txt"
: > "$PRIV"
for a in 0:ART 0:ETHPHYFW 0:DEVINFO devinfo product_info; do
	dev="$(part_by_name "$a")" || continue
	note "### $a -> /dev/$dev 大小 $(part_size_bytes "$dev") 字节（头部十六进制写入 private-identity.txt）"
	{
		echo "### $a (/dev/$dev) 头部 64 字节（MAC 候选位置 0x0/0x6/0xc）"
		hexhead "/dev/$dev" 64
		echo
	} >> "$PRIV" 2>&1
done
{
	echo "### 当前各网卡 MAC（与 ART 头部比对，确认 MAC 存储位置）"
	for i in /sys/class/net/*; do printf '%-12s %s\n' "$(basename "$i")" "$(cat "$i/address" 2>/dev/null)"; done
} >> "$PRIV" 2>&1
note "警告: ART 含无线校准数据与 MAC，任何时候都不得覆盖；其备份不得上传到公开仓库。"

# -----------------------------------------------------------------------------
sec "7. 挂载与 overlay（判断配置能否持久保存）"
run "mount" cat /proc/mounts
run "df" df -h
have block && run "block info" block info
have losetup && run "losetup" losetup -a

# -----------------------------------------------------------------------------
sec "8. 网络接口 / 交换机 / PHY"
have ip && run "ip -d link" ip -d link show
have ip && run "ip addr" ip addr show
have ip && runsh "路由与策略路由" 'ip route; echo; ip -6 route 2>/dev/null; echo; ip rule; echo; ip -6 rule 2>/dev/null'
runsh "网桥" 'brctl show 2>/dev/null || bridge link 2>/dev/null'
have swconfig && runsh "swconfig" 'swconfig list; swconfig dev switch0 show 2>/dev/null | head -n 80'
if have ssdk_sh; then
	runsh "ssdk_sh 端口链路（QCA8337 端口 1-5）" 'for p in 1 2 3 4 5; do echo "port $p:"; ssdk_sh port linkstatus get $p 2>&1 | tail -n 3; ssdk_sh port speed get $p 2>&1 | tail -n 2; ssdk_sh port duplex get $p 2>&1 | tail -n 2; done'
fi
if have ethtool; then
	for i in /sys/class/net/eth* /sys/class/net/wan /sys/class/net/lan*; do
		[ -e "$i" ] || continue
		run "ethtool $(basename "$i")" ethtool "$(basename "$i")"
		run "ethtool -i $(basename "$i")" ethtool -i "$(basename "$i")"
	done
fi
run "/proc/net/dev" cat /proc/net/dev
runsh "UCI network（敏感字段已在脱敏版遮蔽）" 'uci show network 2>/dev/null'

# -----------------------------------------------------------------------------
sec "9. NSS / ECM / SSDK / 无线 驱动状态"
runsh "相关内核模块" 'lsmod 2>/dev/null | grep -Ei "nss|ecm|ssdk|edma|dp|qca|ath11k|mac80211|cfg80211|wifi|shortcut|fast_classifier" '
runsh "NSS/ECM debugfs 目录（仅列出）" 'ls /sys/kernel/debug/ 2>/dev/null | head -n 50; ls /sys/kernel/debug/ecm 2>/dev/null; ls /sys/kernel/debug/qca-nss-drv 2>/dev/null'
runsh "NSS sysctl" 'sysctl -a 2>/dev/null | grep -E "^dev\.nss|nf_conntrack_max|bridge-nf" | head -n 40'
runsh "/lib/firmware 中的 NSS/WiFi 固件" 'ls -l /lib/firmware /lib/firmware/IPQ5018 /lib/firmware/qcn6122 /lib/firmware/ath11k 2>/dev/null | head -n 60'
runsh "dmesg（NSS/EDMA/PHY/交换机/启动相关）" 'dmesg 2>/dev/null | grep -Ei "nss|edma|ssdk|qca8337|qca83|phy|eth[0-9]|gmac|dp[0-9]|uniphy|mdio|remoteproc|q6|ath11k|mmc|gpt|rootfs|overlay|error|fail|warn" | tail -n 250'
runsh "无线配置（Nwrt）" 'uci show wireless 2>/dev/null | grep -Ev "key=|password=" ; iw dev 2>/dev/null'
runsh "加速相关配置（turboacc/flow offload/ecm）" 'uci show firewall 2>/dev/null | grep -Ei "offload|flow"; uci show turboacc 2>/dev/null; uci show ecm 2>/dev/null'

# -----------------------------------------------------------------------------
sec "10. 当前 sysupgrade 实现（判断 Nwrt 能否直接刷入新格式）"
runsh "/lib/upgrade/platform.sh" 'cat /lib/upgrade/platform.sh 2>/dev/null'
runsh "其他升级脚本" 'ls -l /lib/upgrade/ 2>/dev/null; ls /lib/upgrade/*.sh 2>/dev/null'
runsh "fwtool / metadata 校验支持" 'command -v fwtool; command -v ucert; grep -l "supported_devices" /lib/upgrade/*.sh /usr/libexec/validate_firmware_image 2>/dev/null'

# -----------------------------------------------------------------------------
sec "11. 软件包 / 服务 / 温度"
runsh "软件源" 'cat /etc/opkg/distfeeds.conf 2>/dev/null; cat /etc/opkg/customfeeds.conf 2>/dev/null'
runsh "已安装软件包数量与列表" 'opkg list-installed 2>/dev/null | wc -l; opkg list-installed 2>/dev/null'
runsh "开机启动服务" 'ls -l /etc/rc.d/ 2>/dev/null'
run "进程" ps w
runsh "温度传感器" 'for t in /sys/class/thermal/thermal_zone*; do [ -d "$t" ] && echo "$(basename $t) $(cat $t/type 2>/dev/null) $(cat $t/temp 2>/dev/null)"; done'
runsh "CPU 调频" 'for c in /sys/devices/system/cpu/cpu*/cpufreq; do [ -d "$c" ] && echo "$c gov=$(cat $c/scaling_governor) cur=$(cat $c/scaling_cur_freq) avail=$(cat $c/scaling_available_frequencies 2>/dev/null)"; done; ls /sys/devices/system/cpu/cpufreq 2>/dev/null || echo "无 cpufreq"'
runsh "crontab" 'cat /etc/crontabs/root 2>/dev/null'

# -----------------------------------------------------------------------------
sec "12. 设备树（运行时）"
runsh "aliases / chosen / memory / reserved-memory" 'for f in /proc/device-tree/aliases/*; do [ -f "$f" ] && echo "$(basename $f) = $(tr -d "\000" < $f)"; done; echo; tr -d "\000" < /proc/device-tree/chosen/bootargs 2>/dev/null; echo; ls /proc/device-tree/reserved-memory 2>/dev/null'
runsh "以太网相关节点" 'find /proc/device-tree -maxdepth 3 -type d 2>/dev/null | grep -Ei "dp[0-9]|ethernet|gmac|ess|switch|mdio|nss|edma" | head -n 60'
(cd /proc && tar -czf "$OUT/devicetree.tgz" device-tree 2>/dev/null) && note "已打包 /proc/device-tree -> devicetree.tgz（离线: dtc -I fs -O dts device-tree）"

# -----------------------------------------------------------------------------
sec "13. 内核日志（完整）"
dmesg > "$OUT/dmesg.txt" 2>&1
have logread && logread > "$OUT/logread.txt" 2>&1
note "完整 dmesg -> dmesg.txt；logread -> logread.txt"

# -----------------------------------------------------------------------------
sec "14. 自动结论（仅供参考，最终以人工审阅为准）"
arch="$(uname -m)"
note "运行架构: $arch   （aarch64=64 位内核；armv7l=32 位内核）"
pc="$(wc -l < "$PARTLIST")"
note "GPT 分区数: $pc"
for nm in 0:HLOS 0:HLOS_1 rootfs rootfs_1 rootfs_data 0:ART 0:BOOTCONFIG 0:BOOTCONFIG1 0:APPSBL 0:APPSBL_1; do
	d="$(part_by_name "$nm")" && note "存在: $nm -> $d ($(part_size_bytes "$d") 字节)" || note "缺失: $nm"
done
hl="$(part_by_name 0:HLOS)" && note "0:HLOS 大小 = $(( $(part_size_bytes "$hl") / 1024 )) KiB（Lean factory.bin 内核填充 12288k / recovery.bin 6144k；pmyy factory.bin 6144k）"
if grep -q "overlay" /proc/mounts && grep -q "/tmp/root" /proc/mounts; then
	note "警告: overlay 位于 /tmp/root（内存），当前系统配置可能无法持久保存。"
fi
note ""
note "下一步：请把整个 houyi-probe-*.tar.gz 交给固件维护者审阅；在审阅结论出来之前，不要执行任何刷机/写分区操作。"

# -----------------------------------------------------------------------------
# 生成脱敏版本：遮蔽 MAC、序列号、CID/CSD、UCI 中的密码/密钥字段
redact() {
	sed -E \
		-e 's/([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}/XX:XX:XX:XX:XX:XX/g' \
		-e 's/(serial|cid|csd)=.*/\1=<redacted>/' \
		-e "s/\.(password|key|psk|secret|token|auth_key|passwd|username)=.*/.\1='<redacted>'/"
}
redact < "$REPORT" > "$OUT/report-redacted.txt" 2>/dev/null
redact < "$OUT/dmesg.txt" > "$OUT/dmesg-redacted.txt" 2>/dev/null

# 完整包（私密：含 MAC/序列号/ART 头部）
(cd /tmp && tar -czf "houyi-probe-$TS-PRIVATE.tar.gz" "houyi-probe-$TS" 2>/dev/null)
# 脱敏包（可用于求助）
(cd "$OUT" && tar -czf "/tmp/houyi-probe-$TS-redacted.tar.gz" report-redacted.txt dmesg-redacted.txt partitions.tsv $(ls 0_BOOTCONFIG*.bin 2>/dev/null) 2>/dev/null)
echo ""
echo "完成。"
echo "  报告目录 : $OUT"
echo "  私密完整包 : /tmp/houyi-probe-$TS-PRIVATE.tar.gz （含 MAC/序列号/ART 头部，勿公开）"
echo "  脱敏包     : /tmp/houyi-probe-$TS-redacted.tar.gz （可用于求助）"
sha256sum /tmp/houyi-probe-$TS-*.tar.gz 2>/dev/null
echo "  取回命令 : scp -O root@<路由IP>:/tmp/houyi-probe-$TS-*.tar.gz ."
exit 0
