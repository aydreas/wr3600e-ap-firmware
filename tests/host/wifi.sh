# Host part of tests/wifi.sh: ap-wifi-apply (the config check before the
# vendor restart, the VLAN bridges and BSS moves before it, through the
# wired-network generator) and the Wi-Fi
# defaults, in temporary config trees with the uci stand-in.
# Sourced by tests/wifi.sh unless DEVICE_ONLY is set.

src=$here/../image/features
apply_src=$src/wifi/ap-wifi-apply
netgen_src=$src/port-vlan/ap-netgen
net_lib_src=$src/lan/ap-net.sh
defaults_src=$src/wifi/uci-defaults
bss_down_src=$src/wifi/bss-down

vroot=$(mktemp -d "${TMPDIR:-/tmp}/ap-wifi.XXXXXX") || exit 2
trap 'rm -rf "$vroot"' EXIT INT TERM HUP

# A new tree in $vt: both main SSIDs on, the guest slot off, a deleted extra
# slot and the mesh slot as the vendor ships them, every BSS on br-lan. The
# vendor restart records its arguments and the SSID it found; ubus and
# logger record.
v_tree() {
	vt=$(mktemp -d "$vroot/case.XXXXXX") || exit 2
	mkdir -p "$vt/bin" "$vt/cfg" "$vt/sys"
	cat >"$vt/bin/uci" <<EOF
#!/bin/sh
dir=$vt/cfg
prev=
for a in "\$@"; do
	[ "\$prev" = -c ] && dir=\$a
	prev=\$a
done
case " \$* " in
	*" export "*) cat "\$dir/\$prev"; exit ;;
esac
UCI_CONFDIR=$vt/cfg LC_ALL=C exec awk -f "$here/uci-mock.awk" -- "\$@"
EOF
	printf '#!/bin/sh\necho "wifi $* $(uci -q -c "%s/cfg" get wireless.wlan00.ssid)" >>"%s/events"\n' \
		"$vt" "$vt" >"$vt/bin/wifi"
	printf '#!/bin/sh\necho "ubus $*" >>"%s/events"\n' "$vt" >"$vt/bin/ubus"
	printf '#!/bin/sh\n{ echo "$*"; cat; } >>"%s/logger.calls"\n' "$vt" >"$vt/bin/logger"
	chmod 755 "$vt/bin/"*
	for b in wl1.1 wl0.1 wl0.2 wl1.5 wl0.3; do
		mkdir -p "$vt/sys/$b"
		ln -s ../br-lan "$vt/sys/$b/master"
	done
	cat >"$vt/cfg/wireless" <<'EOF'
config wifi-device 'radio0'
	option ifname 'wl1'

config wifi-iface 'wlan00'
	option device 'radio0'
	option ifname 'wl1.1'
	option mode 'ap'
	option ssid 'Cudy-A2B3'
	option encryption 'psk2psk3'
	option key '12345670'
	option wps_disabled '0'

config wifi-iface 'wlan10'
	option device 'radio1'
	option ifname 'wl0.1'
	option mode 'ap'
	option ssid 'Cudy-A2B3-5G'
	option encryption 'psk2psk3'
	option key '12345670'

config wifi-iface 'wlan12'
	option device 'radio1'
	option ifname 'wl0.2'
	option mode 'ap'
	option ssid 'Cudy-Guest-5G'
	option encryption 'none'
	option disabled '1'

config wifi-iface 'wlan05'
	option device 'radio0'
	option ifname 'wl1.5'
	option mode 'ap'
	option ssid 'Cudy-A2B3-1'
	option encryption 'none'
	option deleted '1'
	option disabled '1'

config wifi-iface 'wlan13'
	option device 'radio1'
	option ifname 'wl0.3'
	option mode 'ap'
	option ssid 'mesh'
	option encryption 'psk2'
	option key '0123456789abcdef0123456789abcdef'
	option disabled '1'
EOF
	printf "config interface 'lan'\n\toption type 'bridge'\n\toption ifname 'eth2 eth1 eth0 eth3'\n" >"$vt/cfg/network"
	for p in lan1:eth2 lan2:eth1 lan3:eth0 wan:eth3; do
		printf "config port '%s'\n\toption ifname '%s'\n\toption pvid '1'\n\n" "${p%%:*}" "${p#*:}"
	done >"$vt/cfg/lanports"
	printf "config lansettings 'settings'\n\toption mode 'dhcp'\n" >"$vt/cfg/lansettings"
}

v_edit() {  # set s.o v | del s.o ...
	while [ $# -gt 0 ]; do
		case "$1" in
			set) PATH=$vt/bin:$PATH uci -c "$vt/cfg" set "wireless.$2=$3"; shift 3 ;;
			del) PATH=$vt/bin:$PATH uci -c "$vt/cfg" delete "wireless.$2"; shift 2 ;;
		esac
	done
}

v_get() {
	PATH=$vt/bin:$PATH uci -q -c "$vt/cfg" get "$1"
}

# Runs the apply as luci-reload does; prints its exit code.
v_run() {
	PATH=$vt/bin:$PATH AP_WIFI_CONFIG_DIR=$vt/cfg AP_WIFI_INVALID=$vt/invalid \
		AP_WIFI_NETGEN=${V_GEN:-$vt/none} AP_WIFI_CMD=$vt/bin/wifi \
		AP_WIFI_SYS=$vt/sys AP_NET_LIB=$net_lib_src \
		sh "$apply_src" "$@" </dev/null >/dev/null 2>&1
	echo $?
}

v_events() {
	tr '\n' ';' <"$vt/events" 2>/dev/null
}

echo "== Wi-Fi apply: config check =="

# One hostapd serves every SSID: a config it would refuse never reaches the
# restart. The reason goes to the marker the dialog reads and to syslog.
v_refused() {
	name=$1
	shift
	v_tree
	v_edit "$@"
	rc_check=$(v_run --check)
	rc=$(v_run)
	[ "$rc_check/$rc" = 1/1 ] && [ ! -e "$vt/events" ] && [ -s "$vt/invalid" ] &&
		grep -qF "$(head -n 1 "$vt/invalid")" "$vt/logger.calls"
	ok $? "$name: refused before the restart" "rc $rc_check/$rc, events: $(v_events)"
}
par v_refused "a missing key" del wlan00.key
par v_refused "a 7-character key" set wlan00.key 1234567
par v_refused "a 64-character key that is not hex" \
	set wlan10.key 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdeg
par v_refused "a 34-byte SSID of 17 characters" set wlan10.ssid 'äääääääääääääääää'
par v_refused "an empty SSID" set wlan10.ssid ''
par v_refused "WPA2-Enterprise" set wlan10.encryption wpa2
par v_refused "a disabled slot without a key" set wlan12.encryption psk2
par v_refused "a deleted slot with a 7-character key" \
	set wlan05.key 1234567 set wlan05.encryption psk2

# A config that passes is one vendor restart with no arguments.
v_restart() {
	name=$1
	shift
	v_tree
	v_edit "$@"
	rc=$(v_run)
	[ "$rc" = 0 ] && [ "$(v_events)" = "wifi  $(v_get wireless.wlan00.ssid);" ] && [ ! -e "$vt/invalid" ]
	ok $? "$name: one vendor restart" "rc $rc, events: $(v_events)"
}
par v_restart "an SSID rename" set wlan00.ssid Home
par v_restart "a key with printable punctuation" set wlan00.key 'pass word~!'
par v_restart "a new SSID with a 64-hex key" \
	del wlan05.deleted set wlan05.disabled 0 set wlan05.encryption psk2 \
	set wlan05.key 0123456789abcdef0123456789ABCDEF0123456789abcdef0123456789abcdef
par v_restart "a mesh slot without a key" set wlan13.key ''

v_marker() {
	v_tree
	v_edit set wlan00.key 1234567
	v_run >/dev/null
	v_edit set wlan00.key 12345678
	rc_check=$(v_run --check)
	[ "$rc_check" = 0 ] && [ ! -e "$vt/invalid" ] && [ ! -e "$vt/events" ]
	ok $? "--check on the corrected config clears the marker and restarts nothing" "$(v_events)"
}
par v_marker

par_wait

echo
echo "== Wi-Fi apply: per-SSID VLAN =="

# A VLAN SSID gets its bridge before the restart (the generator writes the
# network config, netifd reloads it) and leaves br-lan; the restart adds it
# to the new bridge.
v_tree
V_GEN=$netgen_src
v_edit del wlan05.deleted set wlan05.disabled 0 set wlan05.vlan 20
rc=$(v_run)
want='ubus call network reload;ubus call network.interface.lan remove_device { "name": "wl1.5" };wifi  Cudy-A2B3;'
[ "$rc" = 0 ] && [ "$(v_events)" = "$want" ] && [ "$(v_get wireless.wlan05.network)" = vlan20 ] &&
	[ "$(v_get network.vlan20.type)" = bridge ]
ok $? "a VLAN SSID gets its bridge and leaves br-lan before the restart" "$(v_events)"

# Clearing it removes the unused bridge, and the BSS leaves it.
rm -f "$vt/events" "$vt/sys/wl1.5/master"
ln -s ../br-vlan20 "$vt/sys/wl1.5/master"
v_edit del wlan05.vlan
rc=$(v_run)
want='ubus call network reload;ubus call network.interface.vlan20 remove_device { "name": "wl1.5" };wifi  Cudy-A2B3;'
[ "$rc" = 0 ] && [ "$(v_events)" = "$want" ] && [ "$(v_get wireless.wlan05.network)" = lan ] &&
	! v_get network.vlan20 >/dev/null
ok $? "a cleared VLAN removes the bridge and the BSS leaves it" "$(v_events)"

# A wired config the generator refuses keeps the whole Wi-Fi apply back, so
# a new VLAN SSID never comes up on br-lan.
v_tree
printf "\tlist tagged '1'\n" >>"$vt/cfg/lanports"
v_edit del wlan05.deleted set wlan05.disabled 0 set wlan05.vlan 20
rc_check=$(v_run --check)
rc=$(v_run)
V_GEN=
[ "$rc_check/$rc" = 1/1 ] && [ ! -e "$vt/events" ] && grep -q ap-netgen "$vt/invalid" &&
	[ "$(v_get wireless.wlan05.network)" = "" ] && ! v_get network.vlan20 >/dev/null
ok $? "a refused wired config refuses the Wi-Fi apply before the restart" \
	"rc $rc_check/$rc, events: $(v_events), $(cat "$vt/invalid" 2>/dev/null)"

echo
echo "== Wi-Fi join hook =="

# Every slot reports up; the hook takes the disabled SSIDs down (the main
# one included), never an enabled SSID or the mesh slot, and nothing while
# the vendor restart runs.
v_hook() {  # <pgrep exit code>
	printf '#!/bin/sh\n[ "$3" = bss ] && [ -z "$4" ] && { echo up; exit 0; }\necho "$*" >>"%s/wl.calls"\n' \
		"$vt" >"$vt/bin/wl"
	printf '#!/bin/sh\nexit %s\n' "$1" >"$vt/bin/pgrep"
	chmod 755 "$vt/bin/wl" "$vt/bin/pgrep"
	echo 1 >"$vt/init"
	rm -f "$vt/wl.calls"
	PATH=$vt/bin:$PATH AP_BSS_INIT=$vt/init sh "$bss_down_src" </dev/null >/dev/null 2>&1
	sort "$vt/wl.calls" 2>/dev/null | tr '\n' ';'
}
v_tree
v_edit set wlan00.disabled 1
calls=$(v_hook 1)
[ "$calls" = "-i wl0.2 bss down;-i wl1.1 bss down;-i wl1.5 bss down;" ]
ok $? "a join takes every disabled SSID down, no enabled or mesh one" "$calls"
calls=$(v_hook 0)
[ -z "$calls" ]
ok $? "a join during the vendor restart changes nothing" "$calls"

echo
echo "== Wi-Fi defaults =="

# WPS off for the main SSID (the vendor maps it to nvram wps_disabled=1 and
# hostapd wps_state=0; the build checks that chain), the kept ucitrack's
# Wi-Fi entry on the apply, and nothing changed by a second run.
v_tree
printf 'config network\n\toption init network\n\nconfig wireless\n\toption exec /sbin/wifi\n' >"$vt/cfg/ucitrack"
PATH=$vt/bin:$PATH UCI_CONFDIR=$vt/cfg sh "$defaults_src" >/dev/null 2>&1
cp "$vt/cfg/wireless" "$vt/wireless.1"
cp "$vt/cfg/ucitrack" "$vt/ucitrack.1"
PATH=$vt/bin:$PATH UCI_CONFDIR=$vt/cfg sh "$defaults_src" >/dev/null 2>&1
[ "$(v_get wireless.wlan00.wps_disabled)" = 1 ]
ok $? "the defaults turn WPS off" "wps_disabled=$(v_get wireless.wlan00.wps_disabled)"
[ "$(v_get 'ucitrack.@wireless[0].exec')" = /usr/sbin/ap-wifi-apply ] &&
	[ "$(v_get 'ucitrack.@network[0].init')" = network ]
ok $? "a kept ucitrack's Wi-Fi entry runs ap-wifi-apply" "$(tr '\n' ' ' <"$vt/cfg/ucitrack")"
cmp -s "$vt/wireless.1" "$vt/cfg/wireless" && cmp -s "$vt/ucitrack.1" "$vt/cfg/ucitrack"
ok $? "a second run of the defaults changes nothing"

rm -rf "$vroot"
trap - EXIT INT TERM HUP
