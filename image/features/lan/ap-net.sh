# Shell helpers shared by the wired-network and VLAN scripts. Sourced from
# ${AP_NET_LIB:-/lib/functions/ap-net.sh}; defines functions only.

# ap_log <tag> <message>: one syslog line.
ap_log() {
	_t=$1
	shift
	command -v logger >/dev/null 2>&1 && logger -t "$_t" "$*" 2>/dev/null
	return 0
}

# ap_vid <value> [min]: prints the VLAN ID without leading zeros (020 and 20
# name the same network.vlan20) when it is a number from min (default 1)
# to 4094; fails otherwise.
ap_vid() {
	_v=$1
	case "$_v" in ''|*[!0-9]*) return 1 ;; esac
	while [ "${_v#0}" != "$_v" ]; do
		_v=${_v#0}
	done
	[ -n "$_v" ] && [ "${#_v}" -le 4 ] || return 1
	[ "$_v" -ge "${2:-1}" ] && [ "$_v" -le 4094 ] || return 1
	printf '%s' "$_v"
}

# ap_list_add <variable> <token>...: appends each token the space-separated
# list in <variable> does not hold yet.
ap_list_add() {
	_n=$1
	shift
	eval "_l=\${$_n:-}"
	for _x in "$@"; do
		[ -n "$_x" ] || continue
		case " $_l " in
			*" $_x "*) ;;
			*) _l=${_l:+$_l }$_x ;;
		esac
	done
	eval "$_n=\$_l"
}

# ap_has <list> <token>: the space-separated list holds the token.
ap_has() {
	case " $1 " in
		*" $2 "*) return 0 ;;
	esac
	return 1
}

# ap_pid_alive <pid> <name>: the process runs and its command line names
# <name>, so a pid reused by another program does not count.
ap_pid_alive() {
	case "$1" in ''|*[!0-9]*) return 1 ;; esac
	grep -qF "$2" "/proc/$1/cmdline" 2>/dev/null
}

# ap_route_gw [file]: sets AP_GW and AP_GW_DEV to the gateway and device of
# the IPv4 default route with the lowest metric (the first of equal ones, as
# the kernel lists them), from the file or ${AP_NET_ROUTE:-/proc/net/route};
# fails without one. Starts no process.
ap_route_gw() {
	AP_GW=
	AP_GW_DEV=
	_rf=${1:-${AP_NET_ROUTE:-/proc/net/route}}
	[ -r "$_rf" ] || return 1
	while read -r _ri _rd _rg _rx _rx _rx _rm _rk _rx; do
		[ "$_rd" = 00000000 ] && [ "$_rk" = 00000000 ] && [ "$_rg" != 00000000 ] ||
			continue
		case "$_rg" in
			*[!0-9A-Fa-f]*) continue ;;
			????????) ;;
			*) continue ;;
		esac
		case "$_rm" in
			''|*[!0-9]*) continue ;;
		esac
		[ -z "$AP_GW" ] || [ "$_rm" -lt "$_rbest" ] || continue
		_rbest=$_rm
		_rb=${_rg#??}
		_rc=${_rg#????}
		AP_GW=$((0x${_rg#??????})).$((0x${_rc%??})).$((0x${_rb%????})).$((0x${_rg%??????}))
		AP_GW_DEV=$_ri
	done 2>/dev/null <"$_rf"
	[ -n "$AP_GW" ]
}

# ap_default_route: prints "<gateway> <device>" as ap_route_gw finds them;
# nothing without a default route.
ap_default_route() {
	ap_route_gw || return 0
	echo "$AP_GW $AP_GW_DEV"
}

# ap_pid_file <file>: sets AP_PID to the number on the file's first line;
# fails without one. Starts no process.
ap_pid_file() {
	AP_PID=
	[ -r "$1" ] && read -r AP_PID 2>/dev/null <"$1"
	case "$AP_PID" in
		''|*[!0-9]*) AP_PID=; return 1 ;;
	esac
}
