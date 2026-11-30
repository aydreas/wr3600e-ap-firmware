#!/bin/sh
# Network and switch checks: the four ports of the external switch (WAN and
# softswitch marking, bridge membership as the saved config defines it,
# the uplink, the port LEDs), the VLAN bridges over eth3.<VID>, the
# management path and one live apply of the running settings.
#
# The host part runs the wired-network generator and the live apply in
# temporary config trees. On the unit everything is read-only except the
# apply of the unchanged settings (one netifd reload; no port moves).

set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/lib.sh"

host_part network

check_init "$@"

echo "== switch ports =="

rbatch \
	wan 'ethswctl -c wan' \
	soft 'ethswctl -c softswitch' \
	plan '/usr/sbin/ap-net-apply --dry-run' \
	check '/usr/sbin/ap-netgen check' \
	carrier 'for p in eth0 eth1 eth2 eth3; do echo "$p $(cat /sys/class/net/$p/carrier)"; done' \
	leds 'for l in lan1 lan2 lan3 wan; do
		d=/sys/class/leds/oem:green:$l
		echo "$l $(sed -n "s/.*\[\([^]]*\)\].*/\1/p" $d/trigger) $(cat $d/device_name) $(cat $d/link) $(cat $d/brightness)"
	done' \
	vlans 'for s in $(uci -q show network | sed -n "s/^network\.\(vlan[0-9]*\)=interface$/\1/p"); do
		echo "$s|$(uci -q get network.$s.ifname)|$(ls /sys/class/net/br-$s/brif 2>/dev/null | tr "\n" " ")"
	done' \
	addr "ip -4 -o addr show | awk '\$2 ~ /^br-/ { print \$4 }'" \
	default 'ip -4 route show default' \
	led_switch 'uci -q get system.@system[0].leds'

# The AP userland loses this marking; rc.local sets it at boot.
[ "$(rout wan | sed -n 's/^Interface(s) \(.*\) marked WAN$/\1/p')" = eth3 ]
ok $? "the switch marks only eth3 as WAN" "$(rout wan | head -n 1)"
# A bit per port that is WAN or softswitched LAN: all four.
case "$(rout soft)" in
	*"port map is f00"*) true ;;
	*) false ;;
esac
ok $? "eth0-eth2 are softswitched (port map f00 with the WAN)" "$(rout soft | head -n 1)"

rok check
ok $? "the generator accepts the saved settings" "$(rout check | tr '\n' ' ')"

plan=$(rout plan)
! printf '%s\n' "$plan" | grep -q -- '->' && [ "$(printf '%s\n' "$plan" | grep -c '^port eth[0-3]: br-')" = 4 ]
ok $? "every port is on the bridge the saved config puts it in" "$(printf '%s' "$plan" | tr '\n' '|')"
uplink=$(printf '%s\n' "$plan" | sed -n 's/^uplink: //p')
[ -n "$uplink" ] && [ "$uplink" != unknown ] &&
	[ "$(rout carrier | awk -v p="$uplink" '$1 == p { print $2 }')" = 1 ]
ok $? "the uplink is found behind the gateway and has a link" "uplink=${uplink:-?}"

bad=
for pair in lan1:eth2 lan2:eth1 lan3:eth0 wan:eth3; do
	set -- $(rout leds | awk -v l="${pair%%:*}" '$1 == l')
	c=$(rout carrier | awk -v p="${pair#*:}" '$1 == p { print $2 }')
	lit=0
	[ "${5:-0}" != 0 ] && lit=1
	[ "${2:-}" = netdev ] && [ "${3:-}" = "${pair#*:}" ] && [ "${4:-}" = 1 ] &&
		[ "$lit" = "$c" ] || bad="$bad $pair($*/carrier=$c)"
done
if [ "$(rout led_switch)" = 0 ]; then
	info "port LEDs" "the LED switch is off"
else
	[ -z "$bad" ]
	ok $? "each port LED follows its port's link (netdev trigger)" "$bad"
fi

echo
echo "== VLAN bridges =="

# Every configured VLAN bridge runs with its members, the uplink among them.
n=0
bad=
for line in $(rout vlans | tr ' ' '+'); do
	n=$((n + 1))
	line=$(printf '%s' "$line" | tr '+' ' ')
	s=${line%%|*}
	rest=${line#*|}
	want=${rest%%|*}
	have=" ${rest#*|} "
	case " $want " in *" eth3.${s#vlan} "*|*" eth3 "*) ;; *) bad="$bad $s:no-uplink" ;; esac
	for m in $want; do
		case "$have" in *" $m "*) ;; *) bad="$bad $s:$m" ;; esac
	done
done
if [ "$n" = 0 ]; then
	info "VLAN bridges" "none configured"
else
	[ -z "$bad" ]
	ok $? "each VLAN bridge runs with its configured members and eth3 uplink" "$n bridges;$bad"
fi

echo
echo "== management =="

printf '%s\n' "$(rout addr)" | grep -q "^$host/" && [ -n "$(rout default)" ]
ok $? "the management address is on a bridge, with a default route" "$(rout addr | tr '\n' ' ')"

# A page save with the running settings: the network and Wi-Fi config
# stay, nothing moves, no link drops, the address stays.
masters='for p in eth0 eth1 eth2 eth3; do m=$(readlink /sys/class/net/$p/master); echo "$p:${m##*/}"; done'
before=$(rssh "{ uci -q export network; uci -q export wireless; } | sha256sum; $masters; ip -4 -o addr show | awk '\$2 ~ /^br-/ { print \$4 }' | sort")
lines=$(rssh '[ -f /tmp/ap-net-apply.log ] && wc -l </tmp/ap-net-apply.log || echo 0')
rssh '/usr/sbin/ap-netgen apply' >/dev/null 2>&1
log=
i=0
while [ "$i" -lt 80 ]; do
	sleep 1
	log=$(rssh "tail -n +$((${lines:-0} + 1)) /tmp/ap-net-apply.log 2>/dev/null")
	printf '%s\n' "$log" | grep -q ' applied$' &&
		! rssh 'p=$(cat /var/run/ap-net-apply/lock/pid 2>/dev/null) && kill -0 "$p" 2>/dev/null' &&
		break
	i=$((i + 1))
done
after=$(rssh "{ uci -q export network; uci -q export wireless; } | sha256sum; $masters; ip -4 -o addr show | awk '\$2 ~ /^br-/ { print \$4 }' | sort")
printf '%s\n' "$log" | grep -q ' applied$' && ! printf '%s\n' "$log" | grep -qE 'link drop on|repair:'
ok $? "an unchanged save is applied without a link drop or repair" "$(printf '%s' "$log" | tr '\n' '|')"
[ -n "$before" ] && [ "$before" = "$after" ]
ok $? "it leaves the network and Wi-Fi config, the port bridges and the address" "$(printf '%s' "$after" | tr '\n' ' ')"

summary
