#!/bin/sh
# Safety checks on the running unit: no DHCP server, the bridge netfilter
# hooks off, the firewall off, time sync running and the dangerous LuCI
# routes answering 403. Read-only (one temporary LuCI session).
#
# The host part scans the image's scripts for destructive commands and runs
# the sysupgrade stub, the route decisions and the boot cron jobs.

set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/lib.sh"

host_part safety

check_init "$@"
trap luci_close EXIT

echo "== running state =="

rbatch \
	dhcpd 'ps w | grep -E "[d]nsmasq|[o]dhcpd|[u]dhcpd"' \
	dhcp_sock "grep -E '^ *[0-9]+: [0-9A-F]+:(0043|0223) ' /proc/net/udp /proc/net/udp6" \
	nf 'for f in custom iptables ip6tables arptables; do echo "$f=$(cat /proc/sys/net/bridge/bridge-nf-call-$f)"; done' \
	fw 'test -e /var/run/fw3.state && echo fw3.state; iptables -S | grep -v "^-P"' \
	ntp_on 'uci -q get system.ntp.enabled' \
	ntpd 'for p in $(pidof ntpd); do tr "\000" " " </proc/$p/cmdline; echo; done'

[ -z "$(rout dhcpd)" ] && [ -z "$(rout dhcp_sock)" ]
ok $? "no DHCP server runs or listens" "$(rout dhcpd) $(rout dhcp_sock)"
[ "$(rout nf | tr '\n' ' ')" = "custom=0 iptables=0 ip6tables=0 arptables=0 " ]
ok $? "the bridge netfilter hooks are off (bridge-nf-call-custom=0)" "$(rout nf | tr '\n' ' ')"
[ -z "$(rout fw)" ]
ok $? "the firewall stays off" "$(rout fw | head -n 3 | tr '\n' ' ')"
if [ "$(rout ntp_on)" = 0 ]; then
	info "time sync" "off on the System Time page"
else
	[ -n "$(rout ntpd)" ]
	ok $? "ntpd runs (time sync is on)"
fi

echo
echo "== blocked routes =="

luci_open
bad=
for path in admin/system/upgrade admin/system/preset admin/system/firstboot \
	admin/system/terminal admin/system/autoupgrade admin/system/ssh admin/servicectl \
	rpc/upload_firmware rpc/conf_restore admin/network/wan; do
	code=$(luci_get "$path")
	[ "$code" = 403 ] || bad="$bad $path=$code"
done
[ -z "$bad" ]
ok $? "the dangerous routes answer 403" "$bad"

summary
