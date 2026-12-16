#!/usr/bin/env bash
# collect-artifacts.sh <openwrt dir> <out dir> <edition> <version> <source>
# Gathers ONLY files the build really produced. Nothing is renamed into an
# image type the device does not support; absent types are reported as absent.
set -euo pipefail
WRT="$1"; OUT="$2"; EDITION="$3"; VERSION="$4"; SOURCE="${5:-lean}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$WRT/bin/targets/qualcommax/ipq50xx"
mkdir -p "$OUT"

shopt -s nullglob
imgs=( "$T"/*jdcloud_re-cs-03* )
[ ${#imgs[@]} -gt 0 ] || { echo "no images in $T"; exit 1; }
for f in "${imgs[@]}"; do cp -a "$f" "$OUT/"; done
for f in "$T"/*.buildinfo "$T"/profiles.json; do cp -a "$f" "$OUT/"; done
cp -a "$WRT/.config" "$OUT/config.full"
[ -f "$WRT/.config.diff" ] && cp -a "$WRT/.config.diff" "$OUT/config.diff"
[ -f "$WRT/.houyi-feeds-resolved.txt" ] && cp -a "$WRT/.houyi-feeds-resolved.txt" "$OUT/feeds.resolved.txt"
cp -a "$ROOT/sources.lock" "$OUT/sources.lock"

# image type availability (truthful)
{
	echo "Image types for jdcloud_re-cs-03 ($SOURCE):"
	for t in factory.bin recovery.bin sysupgrade.bin initramfs-uImage.itb; do
		if ls "$OUT"/*"$t" >/dev/null 2>&1; then echo "  $t : produced"; else echo "  $t : NOT produced by this source/device recipe"; fi
	done
} > "$OUT/IMAGE-TYPES.txt"
cat "$OUT/IMAGE-TYPES.txt"

# structural checks
python3 "$ROOT/scripts/check-images.py" "$OUT" --report "$OUT/image-check.txt"

# package feed (all packages built for this firmware, incl. =m optional ones)
KVER="$(awk '
	$1 == "kernel" && $2 == "-" { print $3; exit }
	$1 == "kernel" && $2 != ""  { print $2; exit }
	/^kernel-[0-9]/             { sub(/^kernel-/, ""); print $1; exit }
' "$OUT"/*.manifest | tr '~/' '__' | head -n1)"
KVER="${KVER:-kernel}"
tar -C "$WRT/bin" -czf "$OUT/packages-$VERSION-$EDITION.tar.gz" packages targets/qualcommax/ipq50xx/packages
# kmods matching exactly this kernel build (vermagic) — target packages dir
tar -C "$T" -czf "$OUT/kmods-$KVER-$EDITION.tar.gz" packages
[ -f "$WRT/key-build.pub" ] && cp -a "$WRT/key-build.pub" "$OUT/usign-key-build.pub"
[ -f "$WRT/public-key.pem" ] && cp -a "$WRT/public-key.pem" "$OUT/apk-public-key.pem"

# docs shipped with every release
for d in 07-flashing.md 08-backup-rollback.md 09-acceptance-tests.md; do
	[ -f "$ROOT/docs/$d" ] && cp -a "$ROOT/docs/$d" "$OUT/"
done

( cd "$OUT" && sha256sum $(ls -1 | grep -v '^sha256sums$') > sha256sums )
echo "kernel package version: $KVER"
ls -la "$OUT"
