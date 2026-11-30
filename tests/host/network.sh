# Host part of tests/network.sh: the wired-network generator (ports, VLAN
# bridges, address, SSID networks) and the live wired apply (plan, queue,
# link drop) against temporary config trees with the uci stand-in
# (tests/uci-mock.awk), and the address learner's capture ports and parser.
# Sourced by tests/network.sh unless DEVICE_ONLY is set.

src=$here/../image/features
netgen_src=$src/port-vlan/ap-netgen
net_apply_src=$src/port-vlan/ap-net-apply
net_lib_src=$src/lan/ap-net.sh
learn_src=$src/devices/ap-devlearn

nroot=$(mktemp -d "${TMPDIR:-/tmp}/ap-network.XXXXXX") || exit 2
trap 'rm -rf "$nroot"' EXIT INT TERM HUP

# A new config tree in $tmp: LAN2 a trunk with VLAN 20, the WAN a trunk
# with VLANs 20 and 30, two SSIDs on the LAN (one off).
net_tree() {
	tmp=$(mktemp -d "$nroot/case.XXXXXX") || exit 2
	cfg=$tmp/root/etc/config
	mkdir -p "$tmp/bin" "$cfg"
	printf '#!/bin/sh\nLC_ALL=C exec awk -f "%s" -- "$@"\n' "$here/uci-mock.awk" >"$tmp/bin/uci"
	printf '#!/bin/sh\nexit 0\n' >"$tmp/bin/logger"
	printf '#!/bin/sh\necho "$*" >>"%s/net-apply.calls"\n' "$tmp" >"$tmp/bin/fake-net-apply"
	chmod 755 "$tmp/bin/"*
	cat >"$cfg/lansettings" <<'EOF'
config lansettings 'settings'
	option mode 'dhcp'
	option ipaddr '192.168.10.1'
	option netmask '255.255.255.0'
	option gateway ''
	option dns ''
	option mgmt_vlan ''
EOF
	cat >"$cfg/network" <<'EOF'
config interface 'lan'
	option type 'bridge'
	option ifname 'eth2 eth1 eth0 eth3'
	option proto 'static'
	option ipaddr '192.168.10.1'
	option netmask '255.255.255.0'

config interface 'lan_dhcp'
	option ifname '@lan'
	option proto 'dhcp'
	option hostname 'WR3600E'
	option metric '60'
	option defaultroute '1'

config interface 'vlan20'
	option type 'bridge'
	option ifname 'eth3.20'
	option proto 'none'
EOF
	cat >"$cfg/lanports" <<'EOF'
config port 'lan1'
	option ifname 'eth2'
	option mode 'access'
	option pvid '1'

config port 'lan2'
	option ifname 'eth1'
	option mode 'trunk'
	option pvid '1'
	list tagged '20'

config port 'lan3'
	option ifname 'eth0'
	option mode 'access'
	option pvid '1'

config port 'wan'
	option ifname 'eth3'
	option mode 'trunk'
	option pvid '1'
	list tagged '20'
	list tagged '30'
EOF
	cat >"$cfg/wireless" <<'EOF'
config wifi-iface 'wlan00'
	option ifname 'wl1.1'
	option mode 'ap'
	option network 'lan'

config wifi-iface 'wlan01'
	option ifname 'wl1.2'
	option mode 'ap'
	option network 'lan'
	option disabled '1'
EOF
}

muci() {
	UCI_CONFDIR=$cfg "$tmp/bin/uci" -q "$@"
}


# The generator as the unit runs it; the live apply records its calls.
netgen() {
	PATH=$tmp/bin:$PATH AP_NET_LIB=$net_lib_src AP_NETGEN_NET_APPLY=$tmp/bin/fake-net-apply \
		sh "$netgen_src" -c "$cfg" "$@" >"$tmp/out" 2>&1
}

val() { muci get "$1"; }
has() {  # option member
	case " $(val "$1") " in *" $2 "*) return 0 ;; esac
	return 1
}
gone() { ! muci get "$1" >/dev/null 2>&1; }

# unchanged <command...>: running it again commits nothing.
unchanged() {
	touch -d @1000000000 "$cfg"/*
	"$@" && [ -z "$(find "$cfg" -type f -newermt @1000000000)" ]
}

# refused <command...>: it fails and leaves every config file as it was.
refused() {
	rm -rf "$tmp/before"
	cp -r "$cfg" "$tmp/before"
	! "$@" && diff -r "$tmp/before" "$cfg" >/dev/null
}

net_address() {
	echo "== address =="
	net_tree
	netgen generate
	[ "$(val network.lan.proto)" = none ] && gone network.lan.ipaddr &&
		[ "$(val network.lan.ifname)" = "eth2 eth1 eth0 eth3" ] &&
		[ "$(val network.lan_dhcp.proto)/$(val network.lan_dhcp.ifname)" = dhcp/@lan ] &&
		gone network.lan_dhcp.disabled && [ ! -s "$tmp/out" ]
	ok $? "DHCP mode: the lease on br-lan through the @lan alias" "$(muci show network | tr '\n' ' ')"
	[ "$(val network.fallback.ifname)/$(val network.fallback.ipaddr)/$(val network.fallback.auto)" = \
		@lan/192.168.10.254/0 ] && [ "$(val network.fallback.ap_watch)" = lan_dhcp ]
	ok $? "DHCP mode: the 192.168.10.254 fallback alias, never raised by netifd"
	unchanged netgen generate
	ok $? "a second DHCP run commits nothing"

	muci set lansettings.settings.mode=static
	muci set lansettings.settings.ipaddr=192.168.50.1
	muci set lansettings.settings.gateway=192.168.50.254
	muci set "lansettings.settings.dns=1.1.1.1 8.8.8.8"
	netgen generate
	[ "$(val network.lan.proto)/$(val network.lan.ipaddr)/$(val network.lan.gateway)" = \
		static/192.168.50.1/192.168.50.254 ] && has network.lan.dns 8.8.8.8 &&
		[ "$(val network.lan_dhcp.disabled)" = 1 ] && gone network.fallback
	ok $? "static mode: the address on br-lan, DHCP and fallback off"
	unchanged netgen generate
	ok $? "a second static run commits nothing"

	muci set lansettings.settings.mode=dhcp
	muci set lansettings.settings.mgmt_vlan=20
	netgen generate
	[ "$(val network.mgmt.ifname)/$(val network.mgmt.proto)/$(val network.mgmt.defaultroute)" = \
		@vlan20/dhcp/1 ] && [ "$(val network.mgmt.hostname)" = WR3600E ] &&
		[ "$(val network.fallback.ifname)/$(val network.fallback.ap_watch)" = @vlan20/mgmt ] &&
		[ "$(val network.lan.proto)/$(val network.lan.ipv6)/$(val network.lan.rpfilter)" = none/0/strict ] &&
		gone network.lan.ipaddr && [ "$(val network.lan_dhcp.disabled)" = 1 ]
	ok $? "management VLAN: the only address is on VLAN 20" "$(muci show network | tr '\n' ' ')"
	[ "$(val network.vlan20.proto)" = none ] && has network.vlan20.ifname eth1.20 &&
		[ "$(val network.vlan20.ifname | tr ' ' '\n' | grep -cx 'eth3\.20')" = 1 ]
	ok $? "management VLAN: its bridge has the eth3.20 uplink once and the trunk" "$(val network.vlan20.ifname)"
	unchanged netgen generate
	ok $? "a second management VLAN run commits nothing"

	muci set lansettings.settings.mode=static
	muci set lansettings.settings.ipaddr=10.0.20.5
	muci set lansettings.settings.gateway=10.0.20.1
	muci set "lansettings.settings.dns=10.0.20.1"
	netgen generate
	[ "$(val network.mgmt.proto)/$(val network.mgmt.ipaddr)/$(val network.mgmt.gateway)" = \
		static/10.0.20.5/10.0.20.1 ] && gone network.mgmt.defaultroute &&
		[ "$(val network.lan.proto)" = none ] && gone network.lan.ipaddr && gone network.fallback
	ok $? "static management VLAN: the address on VLAN 20 only, no fallback"

	muci set lansettings.settings.mgmt_vlan=40
	muci add_list lanports.lan2.tagged=40
	netgen generate
	[ "$(val network.mgmt.ifname)" = @vlan40 ] && has network.vlan40.ifname eth3.40 &&
		has network.vlan40.ifname eth1.40 && [ "$(val network.vlan40.type)" = bridge ]
	ok $? "a new management VLAN gets its bridge with the uplink and the trunk"
	muci set lansettings.settings.mgmt_vlan=50
	netgen generate
	[ "$(val network.mgmt.ifname)" = @vlan50 ] && has network.vlan50.ifname eth3.50 &&
		muci get network.vlan40 >/dev/null
	ok $? "the next management VLAN gets its bridge; the trunk keeps the previous one"
	muci set lansettings.settings.mgmt_vlan=60
	netgen generate
	[ "$(val network.mgmt.ifname)" = @vlan60 ] && gone network.vlan50
	ok $? "a management VLAN nothing else uses loses its bridge in the same run"

	muci set "lansettings.settings.mgmt_vlan="
	netgen generate
	gone network.mgmt && gone network.vlan60 && [ "$(val network.lan.ipaddr)" = 10.0.20.5 ] &&
		[ "$(val network.lan.ipv6)" = 1 ] && gone network.lan.rpfilter
	ok $? "clearing the management VLAN brings the LAN address back"

	muci set lansettings.settings.mgmt_vlan=5
	refused netgen generate
	ok $? "a management VLAN below 10 is refused and changes nothing" "$(cat "$tmp/out")"
	muci set "lansettings.settings.mgmt_vlan="
	muci set "lansettings.settings.ipaddr="
	refused netgen generate
	ok $? "static mode without an address is refused and changes nothing"
	muci set lansettings.settings.ipaddr=10.0.20.5
	muci set "lansettings.settings.dns=10.0.20.1 10.0.20.300"
	refused netgen generate
	ok $? "a bad DNS server is refused and changes nothing"

	# generate (boot, Wi-Fi apply) only writes; apply (the pages) also
	# starts one live apply.
	net_tree
	netgen generate
	[ ! -e "$tmp/net-apply.calls" ]
	ok $? "generate does not touch the running network"
	muci set lansettings.settings.mgmt_vlan=200
	netgen apply && [ "$(cat "$tmp/net-apply.calls")" = --start ] &&
		[ "$(val network.mgmt.ifname)" = @vlan200 ]
	ok $? "apply writes the config and starts one live apply" "$(cat "$tmp/net-apply.calls" 2>/dev/null)"
	rm -f "$tmp/net-apply.calls"
	muci set lansettings.settings.mgmt_vlan=5
	! netgen apply && [ ! -e "$tmp/net-apply.calls" ]
	ok $? "a refused config never reaches the live apply"
}

net_ports() {
	echo "== ports =="
	net_tree
	muci set lanports.lan2.mode=access
	muci delete lanports.lan2.tagged
	muci delete lanports.wan.tagged
	muci add_list lanports.wan.tagged=30
	netgen generate
	has network.lan.ifname eth2 && has network.lan.ifname eth1 &&
		has network.lan.ifname eth0 && has network.lan.ifname eth3 &&
		has network.vlan30.ifname eth3.30 && gone network.vlan20
	ok $? "every port in br-lan, the WAN tags VLAN 30, unused VLAN 20 goes" "$(muci show network | tr '\n' ' ')"
	unchanged netgen generate
	ok $? "a second run commits nothing"

	muci set lanports.lan1.pvid=20
	netgen generate
	! has network.lan.ifname eth2 && has network.vlan20.ifname eth2 &&
		has network.vlan20.ifname eth3.20 && [ "$(val network.vlan20.proto)" = none ]
	ok $? "LAN1 on PVID 20 leaves br-lan for VLAN 20 with its uplink" "$(val network.vlan20.ifname)"
	muci set lanports.lan1.pvid=1

	muci set lanports.wan.pvid=20
	muci delete lanports.wan.tagged
	muci add_list lanports.wan.tagged=30
	netgen generate
	has network.vlan20.ifname eth3 && ! has network.vlan20.ifname eth3.20 &&
		has network.lan.ifname eth3.1 && ! has network.lan.ifname eth3 &&
		has network.vlan30.ifname eth3.30
	ok $? "WAN PVID 20: eth3 untagged in VLAN 20, the LAN tagged as eth3.1" "lan: $(val network.lan.ifname)"
	muci set lansettings.settings.mgmt_vlan=20
	netgen generate
	has network.vlan20.ifname eth3 && ! has network.vlan20.ifname eth3.20 &&
		[ "$(val network.mgmt.ifname)" = @vlan20 ]
	ok $? "a management VLAN on the WAN PVID adds no eth3.20 next to eth3"

	muci set "lansettings.settings.mgmt_vlan="
	muci set lanports.wan.pvid=1
	netgen generate
	has network.lan.ifname eth3 && ! has network.lan.ifname eth3.1 && gone network.vlan20
	ok $? "WAN back on PVID 1: untagged in br-lan, VLAN 20 removed"

	# A member another writer added (a Wi-Fi BSS) stays in the bridge.
	muci set "network.vlan30.ifname=eth3.30 wl1.5"
	muci set "network.lan.ifname=eth2 eth1 eth0 eth3 wl1.1"
	netgen generate
	has network.vlan30.ifname wl1.5 && has network.lan.ifname wl1.1
	ok $? "members that are not wired ports stay in their bridge"

	muci add_list lanports.wan.tagged=1
	refused netgen generate
	ok $? "a tagged VLAN below 10 is refused and changes nothing"
	muci delete lanports.wan.tagged
	muci set lanports.lan2.pvid=20
	muci add_list lanports.lan2.tagged=20
	refused netgen generate
	ok $? "a PVID that is also tagged is refused and changes nothing"
	muci delete lanports.lan2.tagged
	muci set lanports.lan3.ifname=eth1
	refused netgen generate
	ok $? "two ports on one interface are refused and change nothing"
	muci set lanports.lan3.ifname=eth0
	# Without the WAN port nothing else carries the main network.
	muci delete lanports.wan
	for p in lan1 lan2 lan3; do
		muci set "lanports.$p.pvid=20"
	done
	refused netgen generate
	ok $? "a config with no port in br-lan is refused and changes nothing"
}

# A VLAN bridge lives while a port, an SSID or the management VLAN uses it,
# and each SSID's network follows its numeric VLAN.
net_vlans() {
	echo "== VLAN bridges and SSIDs =="
	net_tree
	muci set lanports.lan2.mode=access
	muci delete lanports.lan2.tagged
	muci delete lanports.wan.tagged
	muci set wireless.wlan01.vlan=020
	muci set wireless.wlan00.vlan=60
	muci set lansettings.settings.mgmt_vlan=50
	netgen generate
	has network.vlan20.ifname eth3.20 && has network.vlan50.ifname eth3.50 &&
		has network.vlan60.ifname eth3.60 && [ "$(val network.vlan60.proto)" = none ] &&
		[ "$(val wireless.wlan00.network)/$(val wireless.wlan01.network)" = vlan60/vlan20 ] &&
		[ "$(val network.mgmt.ifname)" = @vlan50 ]
	ok $? "an SSID, a disabled SSID (VLAN 020) and the management VLAN get bridges in one run" \
		"$(muci show network | grep -o 'vlan[0-9]*=' | tr '\n' ' ') $(val wireless.wlan00.network)"
	unchanged netgen generate
	ok $? "a second run with SSID and management VLANs commits nothing"

	muci set wireless.wlan00.vlan=50
	netgen generate
	[ "$(val wireless.wlan00.network)" = vlan50 ] && gone network.vlan60
	ok $? "an SSID joins the management VLAN; its previous bridge goes"
	muci set "lansettings.settings.mgmt_vlan="
	netgen generate
	gone network.mgmt && has network.vlan50.ifname eth3.50
	ok $? "the SSID keeps the bridge of a cleared management VLAN"
	muci set lansettings.settings.mgmt_vlan=50
	muci delete wireless.wlan00.vlan
	netgen generate
	[ "$(val wireless.wlan00.network)" = lan ] && has network.vlan50.ifname eth3.50
	ok $? "a cleared SSID VLAN goes back to the LAN; the management VLAN keeps the bridge"
	muci set "lansettings.settings.mgmt_vlan="
	muci set wireless.wlan01.vlan=0
	netgen generate
	gone network.vlan50 && gone network.vlan20 && [ "$(val wireless.wlan01.network)" = lan ]
	ok $? "once nothing uses them the bridges go; VLAN 0 is the LAN"

	# An SSID without a VLAN on another network (the vendor's station
	# slot) stays; an @vlan alias of another interface keeps its bridge.
	muci set wireless.wlan01.network=wan
	muci delete wireless.wlan01.vlan
	muci set network.guest=interface
	muci set network.guest.ifname=@vlan70
	netgen generate
	[ "$(val wireless.wlan01.network)" = wan ] && has network.vlan70.ifname eth3.70
	ok $? "a station slot keeps its network; another interface's alias keeps a bridge"

	# One invalid value anywhere blocks the whole run.
	muci set wireless.wlan00.vlan=5
	muci set lanports.lan1.pvid=30
	refused netgen generate
	ok $? "an SSID VLAN below 10 blocks a port change and changes nothing" "$(cat "$tmp/out")"
	muci delete wireless.wlan00.vlan
	mv "$cfg/lansettings" "$tmp/lansettings.away"
	refused netgen generate
	ok $? "a missing config is refused and changes nothing"
	mv "$tmp/lansettings.away" "$cfg/lansettings"
	netgen check && gone network.vlan30
	ok $? "check passes a valid config and writes nothing"
}
# fake_net <dir>: ip, brctl and ping stand-ins: the gateway 10.0.0.1 is
# port 4 of br-lan (unless $tmp/no-neigh exists), 10.2.0.1 port 2 of
# br-vlan200.
fake_net() {
	mkdir -p "$1"
	cat >"$1/ip" <<EOF
#!/bin/sh
case "\$*" in
	"neigh show 10.0.0.1") [ -e "$tmp/no-neigh" ] ||
		echo "10.0.0.1 dev br-lan lladdr aa:bb:cc:dd:ee:01 REACHABLE" ;;
	"neigh show 10.2.0.1") echo "10.2.0.1 dev br-vlan200 lladdr aa:bb:cc:dd:ee:02 REACHABLE" ;;
esac
EOF
	cat >"$1/brctl" <<'EOF'
#!/bin/sh
printf 'port no\tmac addr\t\tis local?\tageing timer\n'
if [ "$2" = br-vlan200 ]; then
	printf '  2\tAA:BB:CC:DD:EE:02\tno\t\t   0.10\n'
else
	printf '  4\tAA:BB:CC:DD:EE:01\tno\t\t   0.10\n'
fi
EOF
	printf '#!/bin/sh\nexit 0\n' >"$1/ping"
	chmod 755 "$1/ip" "$1/brctl" "$1/ping"
}

fake_route() {  # file [device gateway]
	printf 'Iface\tDestination\tGateway\tFlags\tRefCnt\tUse\tMetric\tMask\tMTU\tWindow\tIRTT\n' >"$1"
	[ -n "${2:-}" ] || return 0
	printf '%s\t00000000\t%s\t0003\t0\t0\t0\t00000000\t0\t0\t0\n' "$2" \
		"$(echo "$3" | awk -F. '{ printf "%02X%02X%02X%02X", $4, $3, $2, $1 }')" >>"$1"
}

# fake_sys: eth2/eth1/eth0/eth3 as ports 1-4 of br-lan, and br-vlan200 with
# eth1.200 and eth3.200.
fake_sys() {
	sysd=$tmp/root/sys/class/net
	mkdir -p "$sysd/br-lan/brif" "$sysd/br-vlan200/brif/eth1.200" "$sysd/br-vlan200/brif/eth3.200"
	n=1
	for p in eth2 eth1 eth0 eth3; do
		mkdir -p "$sysd/$p" "$sysd/br-lan/brif/$p"
		ln -s ../br-lan "$sysd/$p/master"
		echo "$n" >"$sysd/br-lan/brif/$p/port_no"
		n=$((n + 1))
	done
	echo 1 >"$sysd/br-vlan200/brif/eth1.200/port_no"
	echo 2 >"$sysd/br-vlan200/brif/eth3.200/port_no"
}

net_plan() {
	echo "== live apply plan =="
	net_tree
	fake_net "$tmp/fake"
	fake_sys
	muci set lanports.lan2.mode=access
	muci delete lanports.lan2.tagged
	muci set lanports.lan3.pvid=20
	netgen generate
	dry() {  # [device gateway] -> the plan
		fake_route "$tmp/route" "$@"
		PATH=$tmp/fake:$tmp/bin:$PATH AP_NET_LIB=$net_lib_src AP_NET_ROUTE=$tmp/route \
			AP_NET_APPLY_PREFIX=$tmp/root AP_NET_APPLY_RUN=$tmp/run \
			UCI_CONFDIR=$cfg sh "$net_apply_src" --dry-run 2>&1 | tr '\n' '|'
	}
	plan=$(dry br-lan 10.0.0.1)
	case "$plan" in
		"uplink: eth3|"*"port eth0: br-lan -> br-vlan20 (link drop)|port eth1: br-lan|"*) true ;;
		*) false ;;
	esac
	ok $? "the uplink is the port behind the gateway; a moved port gets a link drop" "$plan"
	muci set lanports.wan.pvid=20
	muci delete lanports.wan.tagged
	netgen generate
	case "$(dry br-lan 10.0.0.1)" in
		*"port eth3: br-lan -> br-vlan20 (no link drop)"*) true ;;
		*) false ;;
	esac
	ok $? "the uplink never gets a link drop, even when it moves"
	: >"$tmp/no-neigh"
	case "$(dry br-lan 10.0.0.1)" in
		"uplink: unknown|"*"port eth0: br-lan -> br-vlan20 (no link drop)"*) true ;;
		*) false ;;
	esac
	ok $? "an unknown uplink means no link drop on any port"
	rm -f "$tmp/no-neigh"
	case "$(dry)" in
		"uplink: unknown|"*"(no link drop)"*) true ;;
		*) false ;;
	esac
	ok $? "without a default route no port gets a link drop"
	case "$(dry br-vlan200 10.2.0.1)" in
		"uplink: eth3|"*) true ;;
		*) false ;;
	esac
	ok $? "a management VLAN uplink (eth3.200) maps to its physical port"
}

# The worker on a stubbed unit in $G: "ubus call network reload" records
# the committed config and runs $G/hook once and $G/moves every time;
# ethctl records, sleep returns at once.
net_worker() {
	echo "== live apply worker =="
	net_tree
	netgen generate
	fake_sys
	G=$tmp/unit
	mkdir -p "$G/run"
	fake_net "$G/bin"
	fake_route "$G/route" br-lan 10.0.0.1
	cat >"$G/bin/ubus" <<EOF
#!/bin/sh
[ "\$1 \$2 \$3" = "call network reload" ] || exit 0
{ cat "$cfg/network"; echo ---; } >>"$G/reloads"
cp "$cfg/network" "$G/running"
[ -f "$G/moves" ] && sh "$G/moves"
[ -f "$G/hook" ] && { mv "$G/hook" "$G/hook.run"; sh "$G/hook.run"; }
exit 0
EOF
	printf '#!/bin/sh\necho "$*" >>"%s/ethctl"\n' "$G" >"$G/bin/ethctl"
	printf '#!/bin/sh\necho "$*" >>"%s/ssd.calls"\n' "$G" >"$G/bin/start-stop-daemon"
	printf '#!/bin/sh\nexit 0\n' >"$G/bin/sleep"
	printf '#!/bin/sh\nexit 1\n' >"$G/bin/ifstatus"
	chmod 755 "$G/bin/"*
	ga() {
		PATH=$G/bin:$tmp/bin:$PATH AP_NET_LIB=$net_lib_src AP_NET_ROUTE=$G/route \
			AP_NET_APPLY_PREFIX=$tmp/root AP_NET_APPLY_RUN=$G/run AP_NET_APPLY_LOG=$G/log \
			AP_NET_APPLY_SELF=$net_apply_src UCI_CONFDIR=$cfg \
			sh "$net_apply_src" "$@" >/dev/null 2>&1
	}
	# During the first reload a save puts LAN3 and the WAN into VLAN 20 and
	# starts its apply; netifd moves both ports with the next reload.
	cat >"$G/hook" <<EOF
export UCI_CONFDIR=$cfg
uci -q set lanports.lan3.pvid=20
uci -q set lanports.wan.pvid=20
uci -q delete lanports.wan.tagged
AP_NET_LIB=$net_lib_src sh "$netgen_src" -c "$cfg" generate >/dev/null 2>&1
sh "$net_apply_src" --start
printf 'ln -sfn ../br-vlan20 "%s/eth0/master"\nln -sfn ../br-vlan20 "%s/eth3/master"\n' "$sysd" "$sysd" >"$G/moves"
EOF
	first=$(cat "$cfg/network")
	ga --worker
	[ "$(grep -cx -- --- "$G/reloads")" = 2 ] &&
		[ "$(sed -n '/^---$/q;p' "$G/reloads")" = "$first" ] &&
		[ "$(cat "$G/running")" = "$(cat "$cfg/network")" ] && [ "$first" != "$(cat "$cfg/network")" ]
	ok $? "a save during an apply reaches netifd after it" "$(grep -cx -- --- "$G/reloads") reloads"
	[ ! -e "$G/ssd.calls" ] && [ ! -e "$G/run/lock" ] && [ ! -e "$G/run/rerun" ]
	ok $? "the queued save runs in the same worker, which releases the lock"
	[ "$(tr '\n' '|' <"$G/ethctl" 2>/dev/null)" = "eth0 phy-power down|eth0 phy-power up|" ]
	ok $? "a moved port gets a link drop, the moved uplink none" "$(tr '\n' '|' <"$G/ethctl" 2>/dev/null)"
	mkdir -p "$G/run/lock"
	echo $$ >"$G/run/lock/pid"
	ga --start
	grep -q -- --worker "$G/ssd.calls" 2>/dev/null && [ ! -e "$G/run/rerun" ]
	ok $? "a lock whose pid is another program does not hold the apply"
}

# The address learner's captures: one per bridge port that is up, and the
# records of each port parsed apart.
net_learner() {
	echo "== address learner =="
	L=$(mktemp -d "$nroot/learn.XXXXXX") || exit 2
	sysd=$L/sys
	for d in br-lan/brif/eth0 br-lan/brif/wl0.5 br-vlan20/brif/eth3.20 brx/brif/eth1; do
		mkdir -p "$sysd/${d%/*}"
		: >"$sysd/$d"
	done
	n=1
	for i in eth0:0x1003 wl0.5:0x1002 eth3.20:0x1003 eth1:0x1003 archer:0x1043 br-lan:0x1003; do
		mkdir -p "$sysd/${i%%:*}"
		echo "${i#*:}" >"$sysd/${i%%:*}/flags"
		echo "$n" >"$sysd/${i%%:*}/ifindex"
		n=$((n + 1))
	done
	echo "100.00 50.00" >"$L/uptime"
	lrn() {
		lua5.1 "$learn_src" --table "$L/table" --uptime "$L/uptime" --sys "$sysd" "$@"
	}
	[ "$(lrn --ports | tr '\n' ' ')" = "eth0 eth3.20 " ]
	ok $? "a capture for each up port of a br-* bridge, none for other devices" "$(lrn --ports | tr '\n' ' ')"

	# A DHCP ACK on eth3 is cut by ARP and a DHCP request on wl0.5; each
	# record keeps its own port's lines.
	lrn --stdin <<'EOF'
@eth3
11:22:33:44:55:66 > aa:bb:cc:00:00:05, ethertype IPv4 (0x0800), length 306: (tos 0x0, ttl 64, id 0, offset 0, flags [none], proto UDP (17), length 290)
    192.168.1.1.67 > 192.168.1.60.68: BOOTP/DHCP, Reply, length 262, xid 0x3903f326, Flags [none]
	  Your-IP 192.168.1.60
@wl0.5
aa:bb:cc:00:00:01 > ff:ff:ff:ff:ff:ff, ethertype ARP (0x0806), length 60: Ethernet (len 6), IPv4 (len 4), Request who-has 192.168.1.1 tell 192.168.1.50, length 46
aa:bb:cc:00:00:07 > ff:ff:ff:ff:ff:ff, ethertype IPv4 (0x0800), length 342: (tos 0x0, ttl 64, id 0, offset 0, flags [none], proto UDP (17), length 328)
    0.0.0.0.68 > 255.255.255.255.67: BOOTP/DHCP, Request from aa:bb:cc:00:00:07, length 300, xid 0x1, Flags [none]
	  Client-Ethernet-Address aa:bb:cc:00:00:07
@eth3
	  Client-Ethernet-Address aa:bb:cc:00:00:05
	  Vendor-rfc1048 Extensions
	    DHCP-Message Option 53, length 1: ACK
@wl0.5
	    DHCP-Message Option 53, length 1: Request
	    Hostname Option 12, length 5: "phone"
@eth3
aa:bb:cc:00:00:04 > ff:ff:ff:ff:ff:ff, ethertype 802.1Q (0x8100), length 64: vlan 200, p 0, ethertype ARP, Ethernet (len 6), IPv4 (len 4), Request who-has 10.2.0.1 tell 10.2.0.20, length 46
aa:bb:cc:00:00:02 > aa:bb:cc:00:00:01, ethertype ARP (0x0806), length 60: Ethernet (len 6), IPv4 (len 4), Reply 192.168.1.51 is-at aa:bb:cc:00:00:02, length 46
EOF
	got=$(awk '{ print $1, $2, $5 }' "$L/table" | sort | tr '\n' '|')
	want="AA:BB:CC:00:00:01 192.168.1.50 |AA:BB:CC:00:00:02 192.168.1.51 |AA:BB:CC:00:00:04 10.2.0.20 |AA:BB:CC:00:00:05 192.168.1.60 |AA:BB:CC:00:00:07 - phone|"
	[ "$got" = "$want" ]
	ok $? "interleaved ports: the ACK, the name and every ARP sender learned" "$got"
}

for block in net_address net_ports net_vlans net_plan net_worker net_learner; do
	par "$block"
done
par_wait
rm -rf "$nroot"
trap - EXIT INT TERM HUP
