# Host part of tests/safety.sh: no destructive command in the image's own
# scripts outside the allowed places, the sysupgrade stub, the blocked
# routes of forbidden.lua and the Wi-Fi Schedule's boot cron jobs.
# Sourced by tests/safety.sh unless DEVICE_ONLY is set.

feat=$here/../image/features
stmp=$(mktemp -d "${TMPDIR:-/tmp}/ap-safety.XXXXXX") || exit 2
trap 'rm -rf "${stmp:?}"' EXIT INT TERM HUP

echo "== destructive commands =="

# Every source the features install (comment lines skipped): /sbin/wifi
# only from the Wi-Fi apply (or as a pgrep pattern); netifd reloads and BSS
# moves only from the Wi-Fi and wired applies; volume writes only from
# ap-reset; wl commands only from the join hook that takes disabled SSIDs
# down; never a network restart, driver unload, mesh VAP outside a skip, or
# the bridge hook on.
scan() {  # dir -> one line per hit
	find "$1" -type f ! -name install.py ! -path '*__pycache__*' | LC_ALL=C sort |
		xargs awk -v root="$1/" '
		/^[ \t]*(#|--)/ { next }
		{ f = substr(FILENAME, length(root) + 1); hit = "" }
		/\/sbin\/wifi/ && !/pgrep/ && f != "wifi/ap-wifi-apply" { hit = "/sbin/wifi" }
		/network[ \t]+restart|init\.d\/network|rmmod|wireless[ \t]+cleanup|jffs2reset|ubimkvol|ubirmvol|ubiformat|bcm_bootstate|mtd[ \t]+(write|erase)/ { hit = "forbidden command" }
		/network[ \t]+reload|(remove|add)_device/ && f != "wifi/ap-wifi-apply" && f != "port-vlan/ap-net-apply" { hit = "netifd change" }
		/ubiupdatevol/ && f != "system/ap-reset" { hit = "volume write" }
		/(^|[^a-z_])wl[ \t]+(-i|bss|up|down)/ && f != "wifi/bss-down" { hit = "wl command" }
		/wl[01]\.[34]/ && !/continue/ { hit = "mesh/MLO VAP" }
		/bridge-nf-call-custom/ && !/echo 0 >/ { hit = "bridge hook" }
		hit != "" { print f ":" FNR ": " hit }'
}
hits=$(scan "$feat")
[ -z "$hits" ]
ok $? "the image's scripts run no destructive command outside the allowed places" \
	"$(printf '%s' "$hits" | tr '\n' ' ')"
# The scan finds a planted line.
mkdir -p "$stmp/scan/lan"
printf '#!/bin/sh\n# /sbin/wifi in a comment\n/etc/init.d/network restart\n/sbin/wifi\nwl -i wl0.3 bss down\necho 1 >/proc/sys/net/bridge/bridge-nf-call-custom\n' \
	>"$stmp/scan/lan/x"
got=$(scan "$stmp/scan" | tr '\n' '|')
[ "$got" = "lan/x:3: forbidden command|lan/x:4: /sbin/wifi|lan/x:5: mesh/MLO VAP|lan/x:6: bridge hook|" ]
ok $? "the scan reports planted destructive lines" "$got"

echo
echo "== sysupgrade =="

su_src=$feat/luci/stubs/sysupgrade
mkdir -p "$stmp/bin" "$stmp/overlay"
printf '#!/bin/sh\necho "$*" >>"%s/vendor.calls"\n[ ! -f "%s/vendor.fails" ]\n' "$stmp" "$stmp" >"$stmp/vendor"
printf '#!/bin/sh\n:\n' >"$stmp/bin/logger"
chmod 755 "$stmp/vendor" "$stmp/bin/logger"
printf '/dev/ubi0_15 %s ubifs rw 0 0\n' "$stmp/overlay" >"$stmp/mounts"
su() {  # args... -> $su_rc, $su_calls
	rm -f "$stmp/vendor.calls"
	echo "b2 2222" >"$stmp/overlay/.ap_build"
	AP_SYSUPGRADE_VENDOR=$stmp/vendor AP_SYSUPGRADE_MOUNTS=$stmp/mounts \
		AP_SYSUPGRADE_OVERLAY=$stmp/overlay PATH=$stmp/bin:$PATH sh "$su_src" "$@" >/dev/null 2>&1
	su_rc=$?
	su_calls=$(cat "$stmp/vendor.calls" 2>/dev/null)
}
bad=
for args in "/tmp/fw.bin" "/tmp/fw.bin -b x" "-b x /tmp/fw.bin" "-F -b x" "-r" "-b" \
	"-n /tmp/fw.bin" "-T /tmp/fw.bin" "-l" "-f /tmp/c.tgz /tmp/fw.bin" "--help"; do
	su $args
	[ "$su_rc" != 0 ] && [ -z "$su_calls" ] || bad="$bad [$args]"
done
[ -z "$bad" ]
ok $? "sysupgrade refuses to flash, in every argument shape" "$bad"
su -b -
[ "$su_rc" = 0 ] && [ "$su_calls" = "-b -" ] && [ "$(cat "$stmp/overlay/.ap_build")" = "b2 2222" ]
ok $? "a backup passes to the vendor script" "rc=$su_rc calls=$su_calls"
su -r /tmp/backup.tar.gz
[ "$su_rc" = 0 ] && [ "$su_calls" = "-r /tmp/backup.tar.gz" ] &&
	[ "$(cat "$stmp/overlay/.ap_build")" = restored ]
ok $? "a restore passes and makes the next boot keep only the settings" "rc=$su_rc calls=$su_calls"
: >"$stmp/vendor.fails"
su -r /tmp/backup.tar.gz
[ "$su_rc" != 0 ] && [ "$(cat "$stmp/overlay/.ap_build")" = "b2 2222" ]
ok $? "a failed restore keeps the build record" "rc=$su_rc"

echo
echo "== blocked routes =="

# forbidden.lua with /proc/mounts replaced: path=true when blocked.
cat >"$stmp/fb.lua" <<'EOF'
local mounts = arg[1]
local real = io.open
io.open = function(f, m)
	if f == "/proc/mounts" then return real(mounts, m) end
	return real(f, m)
end
package.path = arg[2] .. "/?.lua;" .. package.path
local fb = require("forbidden")
for i = 3, #arg do
	print(arg[i] .. "=" .. tostring(fb.path("admin", arg[i])))
end
EOF
sed 's/^module("luci.forbidden"/module("forbidden"/' "$feat/luci/forbidden.lua" >"$stmp/forbidden.lua"
printf 'ubi0:rootfs_data /overlay ubifs rw 0 0\noverlayfs:/overlay / overlay rw 0 0\n' >"$stmp/flash"
printf 'root /tmp/root tmpfs rw 0 0\noverlayfs:/tmp/root/root / overlay rw 0 0\n' >"$stmp/ram"
fb() {  # mounts paths... -> the paths not blocked
	lua5.1 "$stmp/fb.lua" "$@" 2>&1 | grep -v '=true$' | tr '\n' ' '
}
# Firmware writes, the presets and resets, service control, the shell, the
# config restore RPC, the setup wizard (it writes on a GET), the WAN, mesh,
# repeater and VLAN pages and the vendor SSH page.
got=$(fb "$stmp/flash" "$stmp" admin/system/upgrade admin/system/autoupgrade \
	admin/system/onlineupdate rpc/upload_firmware admin/system/preset admin/system/firstboot \
	admin/system/terminal admin/servicectl admin/servicectl/restart rpc/app rpc/conf_restore \
	admin/wizard admin/guide admin/system/workmode admin/network/wan admin/network/mesh \
	admin/network/wireless/wds/join admin/network/vlan admin/network/port_config \
	admin/services/dhcp admin/network/firewall admin/system/ssh admin/system/led_and_button)
[ -z "$got" ]
ok $? "the dangerous routes are blocked" "open: $got"
got=$(fb "$stmp/flash" "$stmp" admin/system/backup admin/system/reset admin/system/reboot admin/network/lanports)
[ "$got" = "admin/system/backup=false admin/system/reset=false admin/system/reboot=false admin/network/lanports=false " ]
ok $? "with the flash overlay Backup / Restore and Reset stay open" "$got"
got=$(fb "$stmp/ram" "$stmp" admin/system/backup admin/system/backup/download admin/system/reset)
[ -z "$got" ]
ok $? "on the RAM overlay Backup / Restore and Reset are blocked" "open: $got"

echo
echo "== cron at boot =="

# The defaults keep the driver unload off; the ntp hotplug writes the
# schedule's cron jobs once per boot, after the clock is set.
mkdir -p "$stmp/cfg" "$stmp/run"
printf '#!/bin/sh\nUCI_CONFDIR=%s/cfg LC_ALL=C exec awk -f "%s" -- "$@"\n' "$stmp" "$here/uci-mock.awk" >"$stmp/bin/uci"
printf '#!/bin/sh\necho "$*" >>"%s/run/calls"\n' "$stmp" >"$stmp/bin/wifi_schedule.sh"
chmod 755 "$stmp/bin/uci" "$stmp/bin/wifi_schedule.sh"
printf "config global\n\toption unload_modules '1'\n" >"$stmp/cfg/wifi_schedule"
PATH=$stmp/bin:$PATH sh "$feat/wifi-schedule/uci-defaults" >/dev/null 2>&1
[ "$(PATH=$stmp/bin:$PATH uci -q get 'wifi_schedule.@global[0].unload_modules')" = 0 ]
ok $? "the defaults keep the Wi-Fi driver unload off"
sed -e "s|/tmp/.timeclock|$stmp/run/timeclock|g" -e "s|/var/run/wifi_schedule.cron|$stmp/run/cron.done|g" \
	-e "s|/usr/bin/wifi_schedule.sh|$stmp/bin/wifi_schedule.sh|g" "$feat/wifi-schedule/ntp-hotplug" >"$stmp/hotplug"
hp() {  # ACTION -> the calls so far
	( ACTION=$1 . "$stmp/hotplug" ) >/dev/null 2>&1
	cat "$stmp/run/calls" 2>/dev/null | tr '\n' ' '
}
a=$(hp stratum)
: >"$stmp/run/timeclock"
b=$(hp unsync)
c=$(hp stratum)
d=$(hp setclock)
[ "$a|$b|$c|$d" = "||cron |cron " ]
ok $? "the clock being set writes the schedule's cron jobs, once per boot" "$a|$b|$c|$d"

rm -rf "${stmp:?}"
trap - EXIT INT TERM HUP
