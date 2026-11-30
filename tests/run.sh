#!/bin/sh
# Runs the device checks against the running image: waits until the unit is
# ready (tools/wait-router.sh --ready), then the device part of every risk
# area. The host simulations are in tests/host.sh; --all runs them first.
#
# safety, access and wifi are read-only and run at the same time
# (AP_SERIAL=1: one after the other). network then applies the unchanged
# LAN settings once (a netifd reload), not before 180 s of uptime, the
# vendor bring-up grace (AP_SETTLE=<seconds> changes it, 0 skips the wait).
# AP_WIFI_APPLY=1 adds the Wi-Fi apply cases to wifi, which then runs last
# (one Wi-Fi restart).
#
# Usage: tests/run.sh [--all] [host]
# The host and key come from the argument, AP_HOST/AP_KEY or local.env.
# AP_SSH_MUX=1 shares one SSH connection between the calls (see
# tools/target.sh).

set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

all=
hostarg=
for arg in "$@"; do
	case "$arg" in
		--all) all=1 ;;
		-h|--help) sed -n '2,17s/^# \{0,1\}//p' "$0"; exit 0 ;;
		-*) echo "usage: $0 [--all] [host]" >&2; exit 2 ;;
		*) hostarg=$arg ;;
	esac
done

. "$here/../tools/target.sh"
ap_target "$here/.." "$hostarg"
ap_require_host
host=$AP_HOST
[ -r "$AP_KEY" ] || { echo "error: SSH key not readable: $AP_KEY" >&2; exit 2; }

CONCURRENT="safety access wifi"
SEQUENTIAL="network"
if [ "${AP_WIFI_APPLY:-}" = 1 ]; then
	CONCURRENT="safety access"
	SEQUENTIAL="network wifi"
fi

out=$(mktemp -d "${TMPDIR:-/tmp}/ap-run.XXXXXX") || exit 2
finish() {
	rm -rf "$out"
	[ "${AP_SSH_MUX:-}" = 1 ] && ap_ssh -O exit "root@$host" >/dev/null 2>&1
	:
}
trap finish EXIT
trap 'exit 130' INT TERM HUP

start=$(date +%s)
failed=
passed=0
fails=0

# report <name>: prints a finished check and adds up its counts.
report() {
	echo
	echo "== $1 =="
	cat "$out/$1.out"
	[ "$(cat "$out/$1.rc")" = 0 ] || failed="$failed $1"
	set -- $(awk '/^[0-9]+ passed, [0-9]+ failed$/ { p += $1; f += $3 }
		END { print p + 0, f + 0 }' "$out/$1.out")
	passed=$((passed + $1))
	fails=$((fails + $2))
}

run() {  # name
	if [ "$1" = host ]; then
		"$here/host.sh"
	else
		DEVICE_ONLY=1 "$here/$1.sh" "$host"
	fi >"$out/$1.out" 2>&1
	echo "$?" >"$out/$1.rc"
}

if [ -n "$all" ]; then
	run host
	report host
fi

echo
echo "checks on $host"
"$here/../tools/wait-router.sh" --ready "$host" || {
	echo "functional checks: FAILED (the unit is not ready)"
	exit 1
}

for name in $CONCURRENT; do
	if [ "${AP_SERIAL:-}" = 1 ]; then
		run "$name"
	else
		run "$name" &
	fi
done
wait
for name in $CONCURRENT; do
	report "$name"
done

settle=${AP_SETTLE:-180}
up=$(ap_ssh -i "$AP_KEY" -o ConnectTimeout=8 "root@$host" 'cut -d. -f1 /proc/uptime' 2>/dev/null)
case "$up" in
	''|*[!0-9]*) ;;
	*)
		if [ "$up" -lt "$settle" ]; then
			echo
			echo "waiting $((settle - up))s for ${settle}s of uptime before the checks that change state"
			sleep $((settle - up))
		fi
		;;
esac

for name in $SEQUENTIAL; do
	run "$name"
	report "$name"
done

echo
if [ -n "$failed" ]; then
	echo "functional checks: FAILED ($failed ) $passed passed, $fails failed in $(($(date +%s) - start))s"
	exit 1
fi
echo "functional checks: PASS $passed passed in $(($(date +%s) - start))s"
