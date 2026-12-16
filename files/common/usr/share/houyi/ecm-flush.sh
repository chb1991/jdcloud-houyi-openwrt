#!/bin/sh
# fw4 "script" include (firewall.houyi_ecm_flush) and houyi-nss-guard helper.
#
# Accelerated flows are handled by the NSS core and no longer traverse
# netfilter. Whenever the ruleset changes (firewall reload, PassWall start /
# stop / rule change) we ask ECM to "defunct" all connections: they fall back
# to the Linux path, are re-classified by the CURRENT rules, and only then may
# be accelerated again (after ECM's accel_delay_pkts).
#
# Usage: ecm-flush.sh [delay_seconds]

f=/sys/kernel/debug/ecm/ecm_db/defunct_all
[ -e "$f" ] || exit 0

flush() {
	echo 1 > "$f" 2>/dev/null && logger -t houyi-nss "ECM flows defuncted ($1)"
}

if [ -n "$1" ] && [ "$1" -gt 0 ] 2>/dev/null; then
	( sleep "$1"; flush "delayed ${1}s" ) >/dev/null 2>&1 &
else
	flush "firewall/ruleset change"
fi
exit 0
