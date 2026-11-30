#!/bin/sh
# Wi-Fi checks: the hostapd of each radio with an enabled SSID up, WPS off
# in the running hostapd, every enabled BSS on the bridge of its network,
# and the Wi-Fi apply's check on the running config and on a refused copy
# (a stand-in takes the place of /sbin/wifi). Read-only unless AP_WIFI_APPLY=1, which saves a refused
# guest SSID key through the Save & Apply view (no restart) and then the
# guest's own settings again (one Wi-Fi restart, about 100 s without any
# SSID).

set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/lib.sh"

host_part wifi

check_init "$@"

rmote=/tmp/ap-wifi-check.$$
guest_saved=
guest_changed=0

# The guest SSID's settings as they were, applied as a save does.
restore_guest() {
	rssh "uci -q delete wireless.wlan12.ssid; uci -q delete wireless.wlan12.encryption
		uci -q delete wireless.wlan12.key
		printf '%s\n' '$guest_saved' | while IFS='=' read -r o v; do
			[ -n \"\$o\" ] && uci set \"wireless.wlan12.\$o=\$v\"
		done
		uci commit wireless && /sbin/luci-reload wireless" >/dev/null 2>&1
}
cleanup() {
	[ "$guest_changed" = 1 ] && restore_guest
	rssh "rm -rf '$rmote'" >/dev/null 2>&1
	luci_close
}
trap cleanup EXIT INT TERM HUP

# wait_idle <seconds>: waits until no luci-reload and no Wi-Fi restart runs.
wait_idle() {
	rssh "i=0
		while [ \$i -lt $1 ]; do
			pgrep -f '^(/bin/sh )?/sbin/(wi[f]i|luci-reload)( |\$)' >/dev/null || { echo idle; exit 0; }
			sleep 5; i=\$((i + 5))
		done
		echo busy" 2>/dev/null
}

echo "== running Wi-Fi =="

# One enabled SSID per radio stands for its hostapd. A 5 GHz radio on a
# DFS channel reports DFS during its channel check after boot (up to 10
# minutes on the weather-radar channels); only that state is waited out.
slots=$(rssh "$AP_RADIO_SLOTS_CMD" 2>/dev/null)
[ -n "$slots" ]
ok $? "a radio has an enabled SSID" "${slots:-none}"
for i in $slots; do
	st=$(rssh "n=0; while :; do
		s=\$(hostapd_cli -i $i status 2>/dev/null | sed -n 's/^state=//p')
		[ \"\$s\" = DFS ] && [ \$n -lt 660 ] || break
		sleep 2; n=\$((n + 2)); done; echo \$s")
	[ "$st" = ENABLED ]
	ok $? "$i hostapd state=ENABLED" "${st:-missing}"
done

rbatch \
	nv_wps 'nvram get wps_disabled' \
	conf_wps "grep -h '^wps_state=' /tmp/wl*_hapd.conf | sort -u" \
	bss 'for s in $(uci -q show wireless | sed -n "s/^wireless\.\([^.=]*\)=wifi-iface$/\1/p"); do
		[ "$(uci -q get wireless.$s.mode)" = ap ] || continue
		i=$(uci -q get wireless.$s.ifname)
		case "$i" in wl[01].[1-7]) ;; *) continue ;; esac
		en=1
		[ "$(uci -q get wireless.$s.disabled)" = 1 ] && en=0
		bs=
		[ -n "$(uci -q get wireless.$s.mld)" ] && en=0 bs=-
		case "$i" in wl0.3|wl1.3) en=0 bs=- ;; esac
		[ -n "$bs" ] || bs=$(wl -i $i bss 2>/dev/null)
		net=$(uci -q get wireless.$s.network)
		m=$(readlink /sys/class/net/$i/master)
		m=${m##*/}
		echo "$i $en $(hostapd_cli -i $i get_config 2>/dev/null | sed -n "s/^wps_state=//p") br-${net:-lan} ${m:-none} ${bs:-none}"
	done'

# The image defaults keep WPS off; the vendor maps that to every BSS.
bad=
n=0
for line in $(rout bss | awk '{ print $1 "=" $3 }'); do
	n=$((n + 1))
	case "${line#*=}" in disabled|0) ;; *) bad="$bad $line" ;; esac
done
[ "$(rout nv_wps)" = 1 ] && [ "$(rout conf_wps | tr '\n' ' ')" = "wps_state=0 " ] &&
	[ "$n" -gt 0 ] && [ -z "$bad" ]
ok $? "WPS is off in nvram, the hostapd config and every AP slot" \
	"nvram=$(rout nv_wps) $(rout conf_wps | tr '\n' ' ')$bad"

bad=$(rout bss | awk '$2 == 1 && $4 != $5 { printf " %s:%s!=%s", $1, $5, $4 }')
[ -z "$bad" ]
ok $? "every enabled BSS is on the bridge of its network" "$bad"

# The mesh and MLO slots (-) are the vendor's.
bad=$(rout bss | awk '$2 == 0 && $6 == "up" { printf " %s", $1 }')
[ -z "$bad" ]
ok $? "every disabled SSID is off the air" "up:$bad"

echo
echo "== Wi-Fi apply: check =="

state=$(wait_idle 240)
[ "$state" = idle ]
ok $? "no Wi-Fi restart is left running" "$state"

# The running config passes, or no Wi-Fi save would apply. A refused copy
# never reaches the restart; a valid one execs it with no arguments. The
# copies hold only the Wi-Fi config, so the wired generator is left out.
rssh "mkdir -p '$rmote/ok' '$rmote/bad' &&
	cp /etc/config/wireless '$rmote/ok/' && cp /etc/config/wireless '$rmote/bad/' &&
	uci -c '$rmote/ok' set wireless.wlan12.ssid='ap-check-\$\$' && uci -c '$rmote/ok' commit wireless &&
	uci -c '$rmote/bad' set wireless.wlan00.key=short && uci -c '$rmote/bad' commit wireless &&
	printf '#!/bin/sh\necho \"run \$*\" >>$rmote/wifi.calls\n' >'$rmote/wifi' && chmod 755 '$rmote/wifi'" ||
	{ echo "error: cannot build the test configs" >&2; exit 2; }
out=$(rssh "run() { AP_WIFI_INVALID='$rmote/invalid' AP_WIFI_CMD='$rmote/wifi' AP_WIFI_NETGEN=/none \"\$@\"; }
	run /usr/sbin/ap-wifi-apply --check >/dev/null 2>&1; echo \"live=\$?\"
	AP_WIFI_CONFIG_DIR='$rmote/bad' run /usr/sbin/ap-wifi-apply >/dev/null 2>&1; echo \"bad=\$?\"
	grep -q '^wlan00: the key' '$rmote/invalid' && echo marker=yes
	test -e '$rmote/wifi.calls' || echo restart=none
	AP_WIFI_CONFIG_DIR='$rmote/ok' run /usr/sbin/ap-wifi-apply >/dev/null 2>&1; echo \"ok=\$?\"
	test -e '$rmote/invalid' || echo marker=cleared
	cat '$rmote/wifi.calls'" 2>/dev/null) || out=
[ "$(printf '%s\n' "$out" | sed 's/ *$//' | tr '\n' ' ')" = "live=0 bad=1 marker=yes restart=none ok=0 marker=cleared run " ]
ok $? "the running config passes; a refused copy never reaches /sbin/wifi" "$(printf '%s' "$out" | tr '\n' ' ')"

echo
echo "== Wi-Fi apply: live =="

if [ "${AP_WIFI_APPLY:-}" != 1 ]; then
	info "live apply" "skipped: AP_WIFI_APPLY=1 runs it (one Wi-Fi restart)"
else
	view=admin/network/wireless/config/action_add_edit_ssid
	runs() { rssh "grep -c -- '-->wifi *\$' /tmp/wifi.log"; }
	guest_saved=$(rssh "for o in ssid encryption key; do
		v=\$(uci -q get wireless.wlan12.\$o) && echo \"\$o=\$v\"; done")
	guest_orig=$(printf '%s\n' "$guest_saved" | sed -n 's/^ssid=//p')
	[ -n "$guest_orig" ] || { echo "error: cannot read wireless.wlan12.ssid" >&2; exit 2; }
	case "$guest_saved" in
		*"'"*) echo "error: the guest settings contain a quote" >&2; exit 2 ;;
	esac
	luci_open
	runs0=$(runs)

	# A refused save: the view says so, nothing restarts, the marker stays.
	guest_changed=1
	rssh "uci set wireless.wlan12.encryption=psk2 && uci set wireless.wlan12.key=short &&
		uci commit wireless" >/dev/null 2>&1
	body=$(luci_get "$view" body)
	out=$(rssh 'sleep 10; test -s /var/run/ap-wifi-apply.invalid && echo marker')
	printf '%s' "$body" | grep -q 'These Wi-Fi settings could not be used' &&
		[ "$out" = marker ] && [ "$(runs)" = "$runs0" ]
	ok $? "a refused save is reported and restarts nothing" "marker=${out:-none} runs $runs0 -> $(runs)"

	# The corrected save restarts the Wi-Fi once and clears the marker.
	restore_guest
	state=$(wait_idle 300)
	got=$(rssh 'i=0; while [ $i -lt 60 ]; do
		s=$(hostapd_cli -i wl0.2 get_config 2>/dev/null | sed -n "s/^ssid=//p")
		[ -n "$s" ] && { echo "$s"; exit 0; }
		sleep 3; i=$((i + 3)); done')
	[ "$state" = idle ] && [ "$got" = "$guest_orig" ] && [ "$(runs)" = $((runs0 + 1)) ] &&
		rssh 'test ! -e /var/run/ap-wifi-apply.invalid'
	ok $? "the corrected save restarts the Wi-Fi once and clears the marker" \
		"$state, hostapd ssid '$got', runs $runs0 -> $(runs)"
	guest_changed=0
	wps=$(rssh "grep -h '^wps_state=' /tmp/wl*_hapd.conf | sort -u | tr '\n' ' '")
	[ "$wps" = "wps_state=0 " ]
	ok $? "the restarted hostapd config has WPS off" "$wps"
fi

summary
