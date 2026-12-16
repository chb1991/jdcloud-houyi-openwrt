#!/usr/bin/env bash
# =============================================================================
# prepare-source.sh — fetch pinned sources, apply patches, assemble .config
#
# Environment (all optional except where noted):
#   EDITION       standard | wired                  (default: standard)
#   SOURCE        lean | backup-nss-edma            (default: lean)
#   KERNEL        6.12 | 6.18   (lean only)         (default: 6.12)
#   ALL_KMODS     true | false                      (default: false)
#   LAN_IP        LAN address baked into defaults   (default: 192.168.10.1)
#   ECM_DEFAULT   enabled | disabled                (default: enabled)
#   VERSION       firmware version string           (default: dev-<date>)
#   LEDE_COMMIT_OVERRIDE  use another Lean commit than sources.lock (lean only)
#   WORKDIR       where the OpenWrt tree goes       (default: ./openwrt)
# =============================================================================
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
EDITION="${EDITION:-standard}"
SOURCE="${SOURCE:-lean}"
KERNEL="${KERNEL:-6.12}"
ALL_KMODS="${ALL_KMODS:-false}"
LAN_IP="${LAN_IP:-192.168.10.1}"
ECM_DEFAULT="${ECM_DEFAULT:-enabled}"
VERSION="${VERSION:-dev-$(date -u +%Y%m%d)}"
WORKDIR="${WORKDIR:-$ROOT/openwrt}"

log() { printf '\n\033[1;36m[prepare] %s\033[0m\n' "$*"; }
die() { printf '\033[1;31m[prepare] ERROR: %s\033[0m\n' "$*" >&2; exit 1; }

case "$EDITION" in standard|wired) ;; *) die "EDITION must be standard|wired";; esac
case "$SOURCE" in lean|backup-nss-edma) ;; *) die "SOURCE must be lean|backup-nss-edma";; esac
case "$KERNEL" in 6.12|6.18) ;; *) die "KERNEL must be 6.12|6.18";; esac
case "$ECM_DEFAULT" in enabled|disabled) ;; *) die "ECM_DEFAULT must be enabled|disabled";; esac
[[ "$LAN_IP" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || die "LAN_IP is not an IPv4 address"
[[ "$VERSION" =~ ^[A-Za-z0-9._+-]+$ ]] || die "VERSION contains unsupported characters"

# shellcheck disable=SC1091
source <(grep -E '^[A-Z_]+=' "$ROOT/sources.lock")

fetch_commit() { # repo commit dir
	local repo="$1" commit="$2" dir="$3"
	rm -rf "$dir"
	git init -q "$dir"
	git -C "$dir" remote add origin "$repo"
	git -C "$dir" fetch -q --depth 1 origin "$commit" || \
		git -C "$dir" fetch -q origin   # fallback for servers without SHA fetch
	git -C "$dir" checkout -q "$commit"
	echo "$(git -C "$dir" rev-parse HEAD)"
}

feed_line() { # name "url^commit"
	local url="${2%^*}" commit="${2#*^}"
	echo "src-git $1 $url^$commit"
}

# ----------------------------------------------------------------- sources
if [ "$SOURCE" = "lean" ]; then
	COMMIT="${LEDE_COMMIT_OVERRIDE:-$LEDE_COMMIT}"
	log "Lean LEDE @ $COMMIT"
	SRC_HEAD="$(fetch_commit "$LEDE_REPO" "$COMMIT" "$WORKDIR")"
	{
		feed_line packages   "$FEED_PACKAGES"
		feed_line luci       "$FEED_LUCI"
		feed_line routing    "$FEED_ROUTING"
		feed_line telephony  "$FEED_TELEPHONY"
		feed_line helloworld "$FEED_HELLOWORLD"
	} > "$WORKDIR/feeds.conf"
	PATCH_DIR="$ROOT/patches/lean"
	CONFIG_DIR="$ROOT/configs"
else
	log "FALLBACK source kuncy7/openwrt-nss-edma @ $BACKUP_COMMIT (+ pmyy-wt device patch)"
	SRC_HEAD="$(fetch_commit "$BACKUP_REPO" "$BACKUP_COMMIT" "$WORKDIR")"
	# keep upstream feeds (recorded in feeds.buildinfo) but pin the NSS feed
	grep -v '^src-git nss ' "$WORKDIR/feeds.conf.default" > "$WORKDIR/feeds.conf"
	feed_line nss "$BACKUP_NSS_FEED" >> "$WORKDIR/feeds.conf"
	echo "src-git passwall_luci https://github.com/Openwrt-Passwall/openwrt-passwall.git^907646b882188306b0c7f1ecf1932bcb8689efc4" >> "$WORKDIR/feeds.conf"
	echo "src-git passwall_packages https://github.com/Openwrt-Passwall/openwrt-passwall-packages.git^c3dc849a9ed30c0620dc0f27d14f7d15c3e449c7" >> "$WORKDIR/feeds.conf"
	tmp="$(mktemp -d)"
	fetch_commit "$BACKUP_DEVICE_PATCH_REPO" "$BACKUP_DEVICE_PATCH_COMMIT" "$tmp/pmyy" >/dev/null
	mkdir -p "$WORKDIR/.houyi-patches"
	cp "$tmp/pmyy/$BACKUP_DEVICE_PATCH_FILE" "$WORKDIR/.houyi-patches/0000-pmyy-re-cs-03_nss-edma.patch"
	rm -rf "$tmp"
	PATCH_DIR="$WORKDIR/.houyi-patches"
	CONFIG_DIR="$ROOT/configs/backup-nss-edma"
fi

# ----------------------------------------------------------------- patches
log "Applying patches from $PATCH_DIR"
shopt -s nullglob
for p in "$PATCH_DIR"/*.patch; do
	echo "  -> $(basename "$p")  sha256=$(sha256sum "$p" | cut -d' ' -f1)"
	git -C "$WORKDIR" apply --check "$p" || die "patch does not apply: $p"
	git -C "$WORKDIR" apply "$p"
done
shopt -u nullglob

# ----------------------------------------------------------------- feeds
log "Updating feeds (pinned)"
cd "$WORKDIR"
cat feeds.conf
./scripts/feeds update -a
./scripts/feeds install -a
# Record what was actually checked out for every feed
for d in feeds/*/; do
	[ -d "$d/.git" ] && printf '%s %s\n' "$(basename "$d")" "$(git -C "$d" rev-parse HEAD)"
done > "$WORKDIR/.houyi-feeds-resolved.txt"
cat "$WORKDIR/.houyi-feeds-resolved.txt"

# ----------------------------------------------------------------- files overlay
log "Installing files/ overlay (common + $EDITION)"
rm -rf files
mkdir -p files
cp -a "$ROOT/files/common/." files/
[ -d "$ROOT/files/$EDITION" ] && cp -a "$ROOT/files/$EDITION/." files/
sed -i "s/@LAN_IP@/$LAN_IP/g" files/etc/uci-defaults/zz-houyi-20-network-firewall
sed -i "s/@ECM_DEFAULT@/$ECM_DEFAULT/g" files/etc/uci-defaults/zz-houyi-30-nss
chmod 0755 files/etc/uci-defaults/* files/usr/sbin/* files/usr/libexec/rpcd/* \
	files/usr/share/houyi/*.sh files/etc/init.d/* files/etc/hotplug.d/*/* 2>/dev/null || true
cat > files/etc/houyi_build <<EOF
houyi-$EDITION $VERSION
source=$SOURCE commit=$SRC_HEAD kernel=$KERNEL edition=$EDITION
built=$(date -u +%Y-%m-%dT%H:%M:%SZ)
EOF

# ----------------------------------------------------------------- config
log "Assembling .config ($SOURCE / $EDITION / kernel $KERNEL / all_kmods=$ALL_KMODS)"
cat "$CONFIG_DIR/base.config" "$CONFIG_DIR/$EDITION.config" > .config
if [ "$SOURCE" = "lean" ]; then
	if [ "$KERNEL" = "6.12" ]; then echo "CONFIG_TESTING_KERNEL=y" >> .config
	else echo "# CONFIG_TESTING_KERNEL is not set" >> .config; fi
fi
if [ "$ALL_KMODS" = "true" ]; then echo "CONFIG_ALL_KMODS=y" >> .config
else echo "# CONFIG_ALL_KMODS is not set" >> .config; fi
cat >> .config <<EOF
CONFIG_IMAGEOPT=y
CONFIG_VERSIONOPT=y
CONFIG_VERSION_DIST="HouyiWrt"
CONFIG_VERSION_NUMBER="$VERSION"
CONFIG_VERSION_CODE="$(echo "$SRC_HEAD" | cut -c1-10)"
CONFIG_VERSION_MANUFACTURER="houyi-ci"
CONFIG_VERSION_PRODUCT="JDCloud RE-CS-03"
EOF
cp .config .config.seed
make defconfig
bash "$ROOT/scripts/check-config.sh" "$WORKDIR/.config" "$SOURCE" "$EDITION" "$KERNEL"
./scripts/diffconfig.sh > .config.diff 2>/dev/null || true
log "Source prepared in $WORKDIR"
