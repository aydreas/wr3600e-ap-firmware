#!/bin/bash
# Host-side checks of the two build variants: the default image has no root
# key and ships SSH off, the --ssh-key image has the key and SSH on, and
# neither carries a unit's MAC, Wi-Fi key or admin password. With proot and
# qemu-arm-static a first boot of the default tree is replayed with made-up
# factory data: the Wi-Fi follows that data and keeps its key, the Wi-Fi
# apply accepts the result, and the replayed tree then runs luci-reload,
# the Save & Apply view's apply code and close handler, the Wi-Fi band page
# with its SSID down and the clock hotplug.
#
# Usage: tests/defaults.sh
# Needs vendor/firmware/ (tools/fetch-firmware.sh); builds into a temporary dir.

set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
proj=$(cd "$here/.." && pwd)
. "$here/lib.sh"

tmp=$(mktemp -d "${TMPDIR:-/tmp}/ap-defaults.XXXXXX") || exit 2
trap 'rm -rf "$tmp"' EXIT INT TERM HUP

key_line='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa build-check'
printf '%s\n' "$key_line" >"$tmp/test.pub"
# Made-up factory data: the replay must not see this unit's values.
FB_MAC=80AFCA01A2B3
FB_PIN=12345670

echo "== build variants =="

# The build unpacks the pinned vendor rootfs, refuses any stray file and
# checks the device nodes (/dev/console) in the SquashFS.
build() {  # name [build args]
	"$proj/image/build.sh" --out "$tmp/$1.bin" --work "$tmp/$1" "${@:2}" >"$tmp/$1.log" 2>&1
	rc=$?
	ok $rc "the $1 variant builds" "$(tail -n 1 "$tmp/$1.log")"
	return $rc
}
build default || { summary; exit 1; }
build ssh --ssh-key "$tmp/test.pub" || { summary; exit 1; }
d=$tmp/default
s=$tmp/ssh

[ "$(cat "$s/etc/ap_build")" = "$(cat "$d/etc/ap_build")-ssh" ] &&
	! cmp -s "$d/etc/ap_build_stamp" "$s/etc/ap_build_stamp"
ok $? "the --ssh-key build id ends in -ssh; the content stamps differ" "$(cat "$s/etc/ap_build")"

echo
echo "== SSH and secrets =="

ucfg_rom() {  # tree option
	qemu-arm-static -L "$1" "$1/sbin/uci" -c "$1/etc/config" -q get "dropbear.@dropbear[0].$2" 2>/dev/null
}
[ ! -e "$d/etc/dropbear/authorized_keys" ] && [ ! -e "$d/root/.ssh" ] &&
	[ ! -e "$d/etc/ssh-build-key" ] && [ "$(ucfg_rom "$d" enable)" = 0 ] && [ -e "$d/etc/ssh-disabled" ]
ok $? "the default build has no key and ships SSH off" "enable=$(ucfg_rom "$d" enable)"
bad=
for f in etc/dropbear/authorized_keys etc/ssh-build-key; do
	[ "$(cat "$s/$f" 2>/dev/null)" = "$key_line" ] || bad="$bad $f"
done
[ -z "$bad" ] && [ "$(stat -c %a "$s/etc/dropbear/authorized_keys")" = 600 ] && [ ! -e "$s/root/.ssh" ] &&
	[ "$(ucfg_rom "$s" enable)" = 1 ] && [ ! -e "$s/etc/ssh-disabled" ]
ok $? "the --ssh-key build installs its key (0600, only in /etc/dropbear) and ships SSH on" "$bad"
bad=
for r in "$d" "$s"; do
	[ "$(ucfg_rom "$r" PasswordAuth)/$(ucfg_rom "$r" RootPasswordAuth)" = 0/0 ] &&
		grep -qx '	procd_append_param command -s' "$r/etc/init.d/dropbear" &&
		! grep -q bdinfo "$r/etc/init.d/dropbear" &&
		sed -n '/^boot()/,/^}/p' "$r/etc/init.d/dropbear" | grep -qx '	/usr/sbin/sshctl-ap boot' &&
		[ "$(readlink "$r/etc/rc.d/S19dropbear")" = ../init.d/dropbear ] || bad="$bad ${r##*/}"
done
[ -z "$bad" ]
ok $? "dropbear starts at S19, key-only, after the SSH boot step" "$bad"

ours=$(ls "$d"/etc/uci-defaults/99_zz_*)
hits=$(grep -nE 'sauth\.(admin|salt)|defpasswd|([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}|\.key=|Cudy-' $ours /dev/null)
[ -z "$hits" ]
ok $? "the image defaults set no MAC, SSID, key or admin password" "$(printf '%s' "$hits" | head -n 1)"
! grep -q "wireless.wlan00.encryption='none'" "$d/etc/uci-defaults/99_oem"
ok $? "the AP first boot does not open the main SSIDs"

echo
echo "== boot =="

head -c 4 "$d/sbin/mount_root" | grep -q ELF && grep -q '^	ap_overlay_root$' "$d/lib/preinit/80_mount_root"
ok $? "preinit runs the vendor mount_root behind ap-overlay.sh"
left=
for svc in recovery_overlay dnsmasq odhcpd firewall; do
	ls "$d"/etc/rc.d/S??"$svc" >/dev/null 2>&1 && left="$left $svc"
done
[ -z "$left" ]
ok $? "recovery_overlay, the DHCP servers and the firewall never start" "$left"
[ ! -e "$d/etc/reset" ] && ! grep -q 'mv /etc/reset' "$d/etc/uci-defaults/99_oem" &&
	grep -q 'ap-reset.armed' "$d/etc/rc.button/reset"
ok $? "the patched reset handler is installed, not replaced at first boot"
! grep -qE 'addr flush|ifconfig br-lan' "$d/lib/netifd/dhcp.script" &&
	grep -qx 'net.ipv4.conf.all.promote_secondaries=1' "$d/etc/sysctl.d/12-promote-secondaries.conf"
ok $? "netifd alone owns the bridge addresses (no flush, promote_secondaries)"
# The crontab is not kept across builds: the services rebuild it at boot.
! grep -q autoupgrade "$d/etc/init.d/cron" && [ ! -e "$d/etc/crontabs/root" ] &&
	[ "$(readlink "$d/etc/rc.d/S99autoreboot")" = ../init.d/autoreboot ]
ok $? "no crontab or autoupgrade job ships; Timed Reboot writes its job at boot"

echo
echo "== first boot replay =="

if ! command -v proot >/dev/null 2>&1 || ! command -v qemu-arm-static >/dev/null 2>&1; then
	info "first boot replay" "skipped: needs proot and qemu-arm-static"
	summary
	exit $?
fi

r=$tmp/replay
cp -a "$d" "$r"
cat >"$r/usr/bin/bdinfo" <<EOF
#!/bin/sh
case "\$1" in
	board) echo -n WR3600E ;;
	mac) echo -n $FB_MAC ;;
	pin) echo -n $FB_PIN ;;
	country) echo -n US ;;
	model) echo -n "WR3600E V1.0" ;;
	check|checkuuid) echo -n OK ;;
	dbg) echo -n FAIL ;;
	fuuid) echo -n 00000000-0000-0000-0000-000000000000 ;;
	hmac) echo -n 0000000000000000000000000000000000000000000000000000000000000000 ;;
esac
EOF
printf '#!/bin/sh\nexit 0\n' >"$r/bin/nvram"
# The busybox lock helper crashes under qemu on unlock and its holder then
# keeps proot waiting; nothing here runs in parallel.
rm -f "$r/bin/lock"
printf '#!/bin/sh\nexit 0\n' >"$r/bin/lock"
rm -f "$r/sbin/ifconfig"
printf '#!/bin/sh\necho "$1 Link encap:Ethernet HWaddr 80:af:ca:01:a2:b4"\n' >"$r/sbin/ifconfig"
chmod 755 "$r/usr/bin/bdinfo" "$r/bin/nvram" "$r/bin/lock" "$r/sbin/ifconfig"
echo 'mtd_get_mac_binary() { echo 80:af:ca:01:a2:b3; }' >>"$r/lib/functions/system.sh"
cat >"$r/firstboot.sh" <<'EOF'
mkdir -p /tmp/.uci /var/state /var/run /var/lock /tmp/sysinfo
echo R82 > /tmp/sysinfo/board_name
/etc/init.d/boarddb boot >/dev/null 2>&1
/sbin/wifi detect > /tmp/wireless.tmp 2>/dev/null
cat /tmp/wireless.tmp >> /etc/config/wireless
/bin/config_generate >/dev/null 2>&1
. /lib/functions/system.sh
cd /etc/uci-defaults
for f in $(ls); do
	( . "./$f" ) >/dev/null 2>&1 && rm -f "$f"
done
uci commit
cd /
/usr/sbin/ap-netgen generate
EOF
mkdir -p "$tmp/net"
for n in wl0 wl1 eth0 eth1 eth2 eth3; do mkdir -p "$tmp/net/$n"; done
proot -q qemu-arm-static -r "$r" -b "$tmp/net:/sys/class/net" -b /dev \
	-b /proc/sys/kernel/random/uuid -w / /bin/sh /firstboot.sh >"$tmp/replay.log" 2>&1

ucfg() {
	qemu-arm-static -L "$d" "$d/sbin/uci" -c "$r/etc/config" -q get "$1" 2>/dev/null
}

left=$(ls "$r/etc/uci-defaults" 2>/dev/null | tr '\n' ' ')
[ -z "$left" ]
ok $? "every first-boot default ran" "left: $left"

suffix=$(printf '%s' "$FB_MAC" | cut -c9-12)
got=$(for sec in wlan00 wlan10; do
	printf '%s/%s/%s/%s ' "$(ucfg wireless.$sec.ssid)" "$(ucfg wireless.$sec.key)" \
		"$(ucfg wireless.$sec.encryption)" "$(ucfg wireless.$sec.disabled)"
done)
[ "$got" = "Cudy-$suffix/$FB_PIN/psk2psk3/ Cudy-$suffix-5G/$FB_PIN/psk2psk3/ " ]
ok $? "the main SSIDs follow the factory data and keep its key (WPA2/WPA3)" "$got"
check=$(proot -q qemu-arm-static -r "$r" -w / /bin/sh -c \
	'AP_WIFI_INVALID=/tmp/wifi-check /usr/sbin/ap-wifi-apply --check; echo "rc=$?"
	cat /tmp/wifi-check 2>/dev/null' 2>&1)
[ "$check" = rc=0 ]
ok $? "the Wi-Fi apply accepts the first-boot config" "$(printf '%s' "$check" | tr '\n' ' ')"
[ "$(ucfg luci.sauth.defpasswd)" = 1 ] && [ -z "$(ucfg luci.sauth.admin)" ]
ok $? "no admin password: LuCI asks for a new one" "defpasswd=$(ucfg luci.sauth.defpasswd)"
[ -z "$(ucfg network.lan.ipaddr)" ] && [ "$(ucfg network.fallback.ipaddr)" = 192.168.10.254 ] &&
	[ "$(ucfg network.fallback.ifname)" = @lan ] && [ "$(ucfg network.fallback.auto)" = 0 ]
ok $? "DHCP mode with the 192.168.10.254 fallback alias" \
	"lan.ipaddr='$(ucfg network.lan.ipaddr)' fallback=$(ucfg network.fallback.ifname)/$(ucfg network.fallback.ipaddr)"

# Settings kept from an older build: the image's defaults point ucitrack at
# the apply and turn the driver unload off again.
k=$tmp/kept
cp -a "$r" "$k"
kuci() {
	qemu-arm-static -L "$d" "$d/sbin/uci" -c "$k/etc/config" -q "$@" 2>/dev/null
}
kuci set 'ucitrack.@wireless[0].exec=/sbin/wifi' && kuci commit ucitrack
kuci set 'wifi_schedule.@global[0].unload_modules=1' && kuci commit wifi_schedule
cp "$d"/etc/uci-defaults/99_zz_wifi "$d"/etc/uci-defaults/99_zz_wifi-schedule "$k/etc/uci-defaults/"
proot -q qemu-arm-static -r "$k" -w /etc/uci-defaults /bin/sh -c \
	'for f in 99_zz_wifi 99_zz_wifi-schedule; do ( . "./$f" ); done' >/dev/null 2>&1
got=$(kuci get 'ucitrack.@wireless[0].exec')/$(kuci get 'wifi_schedule.@global[0].unload_modules')
[ "$got" = /usr/sbin/ap-wifi-apply/0 ]
ok $? "a new build sets a kept ucitrack's Wi-Fi apply and the driver unload off" "$got"

# luci-reload as Save & Apply runs it, with recorders for the commands: the
# Wi-Fi config reaches ap-wifi-apply only, the LED switch its init, the
# network and DHCP configs nothing, and a service off at boot no reload.
for c in usr/sbin/ap-wifi-apply etc/init.d/led etc/init.d/network etc/init.d/dnsmasq \
	etc/init.d/firewall etc/init.d/nft-qos sbin/wifi; do
	rm -f "$k/$c"
	printf '#!/bin/sh\necho "%s $*" >>/tmp/reload.calls\n' "$c" >"$k/$c"
	[ "$c" = etc/init.d/nft-qos ] && echo '[ "$1" != enabled ]' >>"$k/$c"
	chmod 755 "$k/$c"
done
reload() {
	rm -f "$k/tmp/reload.calls"
	proot -q qemu-arm-static -r "$k" -w / /bin/sh -c "mkdir -p /var/run /var/lock; /sbin/luci-reload $*" >/dev/null 2>&1
	sort -u "$k/tmp/reload.calls" 2>/dev/null | tr '\n' ';'
}
got=$(reload wireless)
[ "$got" = "usr/sbin/ap-wifi-apply ;" ]
ok $? "luci-reload wireless runs ap-wifi-apply only" "${got:-nothing}"
got=$(reload system network dhcp firewall)
case "$got" in
	*"etc/init.d/led reload;"*) ! printf '%s' "$got" | grep -qE 'network|dnsmasq|firewall' ;;
	*) false ;;
esac
ok $? "luci-reload reloads the LED switch and skips network, DHCP and firewall" "${got:-nothing}"
got=$(reload nft-qos)
case "$got" in
	*"etc/init.d/nft-qos enabled;"*) ! printf '%s' "$got" | grep -qE 'nft-qos (reload|restart|start)' ;;
	*) false ;;
esac
ok $? "luci-reload never reloads a service that is off at boot" "${got:-nothing}"

# The Save & Apply view's apply code, cut from the installed template and
# run with the vendor uci model: luci.sys.call records, "refuse" makes the
# Wi-Fi check fail.
awk '/local uci = require "luci.model.uci".cursor\(\)/ { f = 1; next }
	/local ifacelist/ { f = 0 } f' "$k/usr/lib/lua/luci/view/cbi/apply_xhr.htm" >"$tmp/xhr-snippet.lua"
{
	echo 'local mode = arg[1]; parsechain = {}'
	echo 'for i = 2, #arg do parsechain[#parsechain + 1] = arg[i] end'
	echo 'local calls = {}'
	echo 'require("luci.sys").call = function(c) calls[#calls + 1] = c'
	echo '	return (mode == "refuse" and c:find("--check", 1, true)) and 1 or 0 end'
	echo 'local uci = require("luci.model.uci").cursor()'
	cat "$tmp/xhr-snippet.lua"
	echo 'io.write(table.concat(calls, ";"), ";refused=", tostring(wifi_refused))'
} >"$k/tmp/xhr.lua"
xhr() {
	proot -q qemu-arm-static -r "$k" -w / /usr/bin/lua /tmp/xhr.lua "$@" 2>&1
}
check='/usr/sbin/ap-wifi-apply --check >/dev/null 2>&1'
start='/sbin/start-stop-daemon -S -b -x /sbin/luci-reload --'
got=$(xhr accept wireless nft-qos)
[ "$got" = "$check;$start wireless nft-qos;refused=false" ]
ok $? "Save & Apply checks the Wi-Fi and starts luci-reload detached" "$got"
got=$(xhr refuse wireless nft-qos)
[ "$got" = "$check;$start wireless nft-qos;refused=true" ]
ok $? "a refused Wi-Fi config is reported to the dialog" "$got"

# The band page while its SSID is not up (ubus status down, no iwinfo): the
# form as the browser posts it (each shown list's selected entry), saved or
# with the SSID table's Delete, is parsed; the radio keeps its saved width
# and channel.
kuci set wireless.radio1.htbw=ht160 && kuci set wireless.radio1.channel=100 &&
	kuci set wireless.radio0.htbw=ht20 && kuci set wireless.radio0.channel=11 &&
	kuci commit wireless
cat >"$k/tmp/band.lua" <<'EOF'
local iface, radio, delete = arg[1], arg[2], arg[3]
local form = {}
local function stub(t)
	return setmetatable(t, { __index = function() return function() end end })
end
local http = stub({})
http.formvalue = function(name) if name == nil then return form end return form[name] end
http.formvaluex = http.formvalue
http.formvaluetable = function(prefix)
	local r = {}
	for name, v in pairs(form) do
		if name:sub(1, #prefix + 1) == prefix .. "." then r[name:sub(#prefix + 2)] = v end
	end
	return r
end
package.loaded["luci.http"] = http
local disp = stub({ context = {} })
disp.build_url = function(...) return "/" .. table.concat({...}, "/") end
package.loaded["luci.dispatcher"] = disp
require("luci.util").ubus = function(obj, method, a)
	if obj == "wireless" and method == "status" then
		return { [a.iface] = { up = false, bssid = "00:00:00:00:00:00" } }
	end
end
require("luci.sys").wifi.getiwinfo = function() return {} end
local cbi = require "luci.cbi"
luci.http, luci.dispatcher = http, disp
local env = setmetatable({ translate = function(s) return s end,
	translatef = function(f, ...) return string.format(f, ...) end },
	{ __index = function(_, name) return cbi[name] or _G[name] end })
local function band()
	local f = assert(loadfile("/usr/lib/lua/luci/model/cbi/wireless/multi_ssid_config.lua"))
	setfenv(f, env)
	for _, s in ipairs(f().children) do
		if s.section == iface then return s end
	end
end
form = { iface = iface }
local sel = {}
for _, o in ipairs(band().children) do
	local cur = tostring(o:cfgvalue(iface) or o.default)
	for i, key in ipairs(o.keylist or {}) do
		if i == 1 or key == cur then sel[o.option] = key end
	end
end
local function shown(o)
	if #(o.deps or {}) == 0 then return true end
	for _, d in ipairs(o.deps) do
		if sel[d.option] == d.value then return true end
	end
end
form = { iface = iface, ["cbi.submit"] = "1" }
if delete then form["cbi.rts.wireless." .. iface] = "1" end
local adv, posted = band(), {}
for _, o in ipairs(adv.children) do
	if sel[o.option] and shown(o) then
		form["cbid.wireless." .. iface .. "." .. o.option] = sel[o.option]
		posted[o.option] = sel[o.option]
	end
end
adv.map:parse()
io.write(tostring(posted.htbw), "/", tostring(posted.channel), " -> ",
	tostring(adv.map.uci:get("wireless", radio, "htbw")), "/",
	tostring(adv.map.uci:get("wireless", radio, "channel")))
EOF
band() {
	rm -rf "$k/tmp/.uci"
	proot -q qemu-arm-static -r "$k" -w / /bin/sh -c "mkdir -p /tmp/.uci; /usr/bin/lua /tmp/band.lua $*" 2>&1
}
got="$(band wlan10 radio1); $(band wlan10 radio1 delete)"
[ "$got" = "ht160/100 -> ht160/100; ht160/100 -> ht160/100" ]
ok $? "5 GHz page with the SSID down: Save and Delete post and keep the saved width and channel" "$got"
got="$(band wlan00 radio0); $(band wlan00 radio0 delete)"
[ "$got" = "ht20/11 -> ht20/11; ht20/11 -> ht20/11" ]
ok $? "2.4 GHz page with the SSID down: Save and Delete post and keep the saved width and channel" "$got"

# The dialog's close handler as rendered: after an SSID delete or toggle
# (wait) it only hides the dialog; after other saves it also reloads.
cat >"$k/tmp/xhrview.lua" <<'EOF'
local out = {}
require("luci.sys").call = function() return 0 end
local tpl = require "luci.template"
tpl.context.viewns = setmetatable({
	write = function(s) out[#out + 1] = s end,
	translate = function(s) return s end,
	include = function() end,
}, { __index = _G })
tpl.render("cbi/apply_xhr", { parsechain = { "wireless" }, wait = arg[1] })
local done = table.concat(out):match("var done = function%(%)%s*{(.-)\n\t\t\t};") or "none"
io.write((done:gsub("%s+", " ")))
EOF
xhrview() {
	proot -q qemu-arm-static -r "$k" -w / /usr/bin/lua /tmp/xhrview.lua "$@" 2>&1
}
waited=$(xhrview 0)
plain=$(xhrview)
[ "$waited" = " \$(e).closest('.modal').modal('hide'); " ] &&
	case "$plain" in *"window.location.reload()"*) true ;; *) false ;; esac
ok $? "after an SSID delete or toggle the dialog closes without reloading the page" "$waited"

# The clock being set writes the saved schedule's cron jobs into the
# crontab the boot left (here the Timed Reboot job).
cat >"$k/etc/config/wifi_schedule" <<'EOF'
config global
	option logging '0'
	option enabled '0'
	option recheck_interval '10'
	option modules_retries '10'
	option unload_modules '0'

config entry
	option enable '1'
	option daysofweek 'Monday Tuesday Friday'
	option stoptime '23:30'
	option starttime '07:05'
	option forcewifidown '1'

config entry
	option enable '0'
	option daysofweek 'Sunday'
	option stoptime '12:00'
	option starttime '13:00'
	option forcewifidown '0'
EOF
echo '0 4 * * * [ -f /tmp/.timeclock ] && /bin/touch /etc/rom_version && /sbin/reboot' >"$k/etc/crontabs/root"
rm -f "$k/tmp/.timeclock" "$k/var/run/wifi_schedule.cron"
proot -q qemu-arm-static -r "$k" -w / /bin/sh -c \
	'mkdir -p /var/run /var/lock; ACTION=stratum /sbin/hotplug-call ntp; ACTION=stratum /sbin/hotplug-call ntp' \
	>/dev/null 2>&1
got=$(sort "$k/etc/crontabs/root" | tr '\n' ';')
want='0 4 * * * [ -f /tmp/.timeclock ] && /bin/touch /etc/rom_version && /sbin/reboot;05 07 * * Mon,Tue,Fri /usr/bin/wifi_schedule.sh start;30 23 * * Mon,Tue,Fri /usr/bin/wifi_schedule.sh forcestop;'
[ "$got" = "$want" ]
ok $? "the clock hotplug writes the schedule's cron jobs once, next to the others" "$got"

summary
