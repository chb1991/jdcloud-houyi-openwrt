#!/usr/bin/env bash
# check-config.sh <expanded .config> <source> <edition> <kernel>
# Fails the build when `make defconfig` silently dropped something we rely on
# or pulled in something this firmware must not contain.
set -uo pipefail
CFG="$1"; SOURCE="$2"; EDITION="$3"; KERNEL="${4:-}"
fail=0
y()  { grep -q "^CONFIG_$1=y$" "$CFG" || { echo "MISSING (=y): $1"; fail=1; }; }
ym() { grep -qE "^CONFIG_$1=(y|m)$" "$CFG" || { echo "MISSING (=y|m): $1"; fail=1; }; }
no() { grep -q "^CONFIG_$1=y$" "$CFG" && { echo "FORBIDDEN in image: $1"; fail=1; }; return 0; }

echo "== check-config: $SOURCE / $EDITION"
if [ "$SOURCE" = "lean" ]; then
	y TARGET_qualcommax_ipq50xx_DEVICE_jdcloud_re-cs-03
	y PACKAGE_nss-firmware-ipq5018
	for p in kmod-qca-ssdk kmod-qca-nss-dp kmod-qca-nss-drv kmod-qca-nss-ecm \
		kmod-qca-nss-drv-pppoe qca-ssdk-shell; do
		y "PACKAGE_$p"
	done
	if [ "$KERNEL" = "6.12" ]; then y LINUX_6_12; else y LINUX_6_18; fi
	for p in default-settings luci-app-turboacc luci-app-ssr-plus luci-app-passwall2 luci-app-openclash \
		luci-app-upnp miniupnpd luci-app-autoreboot luci-app-vsftpd luci-app-vlmcsd luci-app-nlbwmon \
		luci-app-ddns coremark luci-theme-design kmod-shortcut-fe kmod-fast-classifier; do
		no "PACKAGE_$p"
	done
else
	y TARGET_qualcommax_ipq50xx_DEVICE_jdcloud_re-cs-03
	for p in nss-firmware nss-tools-dwmac kmod-qca-nss-drv kmod-qca-nss-ecm kmod-qca-nss-drv-pppoe; do
		y "PACKAGE_$p"
	done
fi

for p in luci luci-app-passwall xray-core tailscale kmod-tun dnsmasq-full ip-full curl ca-certificates \
	ethtool ppp ppp-mod-pppoe odhcp6c odhcpd-ipv6only firewall4 kmod-nft-tproxy kmod-nft-socket \
	chinadns-ng dns2socks ipt2socks e2fsprogs mkf2fs f2fsck; do
	y "PACKAGE_$p"
done
for p in tcpdump iperf3 kmod-wireguard wireguard-tools; do ym "PACKAGE_$p"; done
no PACKAGE_dnsmasq

if [ "$EDITION" = "wired" ]; then
	for p in kmod-mac80211 kmod-cfg80211 kmod-ath11k kmod-ath11k-ahb ath11k-firmware-ipq5018 \
		ath11k-firmware-qcn6122 wpad-openssl wpad-basic-mbedtls hostapd-common iw wireless-regdb; do
		no "PACKAGE_$p"
	done
else
	y PACKAGE_kmod-ath11k-ahb
fi

if [ "$fail" -ne 0 ]; then
	echo "check-config: FAILED"
	exit 1
fi
echo "check-config: OK"
