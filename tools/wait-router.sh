#!/bin/sh
# Waits for the router to answer SSH after a flash/reboot.
#
# Usage: tools/wait-router.sh [--ready] [host] [timeout-seconds]
# The host and key come from the argument, AP_HOST/AP_KEY or local.env.
#
# --ready waits until the unit is ready for tests/run.sh instead: SSH
# answers, the hostapd of each radio with an enabled SSID reports ENABLED
# or DFS, no vendor Wi-Fi restart runs, and the LED daemon and the address
# learner run; twice in a row, 2 s apart.

set -u

ready=
case "${1:-}" in
	--ready) ready=1; shift ;;
esac

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/target.sh"
ap_target "$here/.." "${1:-}"
ap_require_host
host=$AP_HOST
key=$AP_KEY
timeout=${2:-420}
start=$(date +%s)

# Prints "ready" or what is still missing.
READY_CMD='slots=$('"$AP_RADIO_SLOTS_CMD"')
miss=
for i in $slots; do
	st=$(hostapd_cli -i $i status 2>/dev/null | sed -n "s/^state=//p" | head -n 1)
	case "$st" in
		ENABLED|DFS) ;;
		*) miss="$miss $i=${st:-none}" ;;
	esac
done
pgrep -f "^(/bin/sh )?/sbin/wifi( |\$)" >/dev/null && miss="$miss wifi-restart"
pgrep -f "[/]usr/sbin/ap-leds run" >/dev/null || miss="$miss ap-leds"
ubus call service list "{\"name\":\"ap-devlearn\"}" 2>/dev/null |
	grep -q "\"running\": true" || miss="$miss ap-devlearn"
if [ -n "$miss" ]; then
	echo "waiting for:$miss"
else
	echo ready
fi'

ok=0
last=
while :; do
	now=$(date +%s)
	if [ $((now - start)) -ge "$timeout" ]; then
		echo "timeout after $((now - start))s waiting for $host${last:+ ($last)}" >&2
		exit 1
	fi
	if [ -z "$ready" ]; then
		if ap_ssh -i "$key" -o ConnectTimeout=5 "root@$host" true 2>/dev/null; then
			echo "up after $((now - start))s"
			exit 0
		fi
		sleep 5
		continue
	fi
	state=$(ap_ssh -i "$key" -o ConnectTimeout=5 "root@$host" "$READY_CMD" \
		2>/dev/null) || state="waiting for: SSH"
	if [ "$state" = ready ]; then
		ok=$((ok + 1))
		if [ "$ok" -ge 2 ]; then
			up=$(ap_ssh -i "$key" -o ConnectTimeout=5 "root@$host" \
				'cut -d. -f1 /proc/uptime' 2>/dev/null)
			echo "ready after $((now - start))s (uptime ${up:-?}s)"
			exit 0
		fi
		sleep 2
		continue
	fi
	ok=0
	[ "$state" = "$last" ] || echo "$state"
	last=$state
	sleep 3
done
