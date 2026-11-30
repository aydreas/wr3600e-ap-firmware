# Sourced by the tests and tools that talk to a unit. ap_target sets AP_HOST
# and AP_KEY: the host from the argument, else the environment, else
# local.env in the repo root; the key from the environment, else local.env,
# else dev-ssh-key. A relative key path is taken from the repo root.
#
# local.env (gitignored, see local.env.example) holds plain KEY=value lines;
# it is read, not executed.

# local_env_get <repo-root> <name>
local_env_get() {
	[ -f "$1/local.env" ] || return 0
	sed -n "s/^[[:space:]]*$2=//p" "$1/local.env" | tail -n 1 |
		sed "s/^[\"']//; s/[\"'][[:space:]]*\$//; s/[[:space:]]*\$//"
}

# ap_target <repo-root> [host]
ap_target() {
	at_root=$1
	AP_HOST=${2:-${AP_HOST:-$(local_env_get "$at_root" AP_HOST)}}
	AP_KEY=${AP_KEY:-$(local_env_get "$at_root" AP_KEY)}
	AP_KEY=${AP_KEY:-dev-ssh-key}
	case "$AP_KEY" in
		/*) ;;
		*) AP_KEY=$at_root/$AP_KEY ;;
	esac
	AP_SSH_MUX=${AP_SSH_MUX:-$(local_env_get "$at_root" AP_SSH_MUX)}
	export AP_HOST AP_KEY AP_SSH_MUX
}

# ap_ssh [ssh options] root@<host> [command]: ssh with the options the tests
# and tools share (no host-key pinning: a RAM-overlay boot or a reset brings
# a new host key).
# With AP_SSH_MUX=1 the calls to one host share a single connection that
# stays open 60 s after its last use.
ap_ssh() {
	if [ "${AP_SSH_MUX:-}" = 1 ]; then
		ssh -o ControlMaster=auto -o ControlPath=/tmp/ap-ssh-%C \
			-o ControlPersist=60 -o BatchMode=yes \
			-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
			-o LogLevel=ERROR "$@"
	else
		ssh -o BatchMode=yes -o StrictHostKeyChecking=no \
			-o UserKnownHostsFile=/dev/null -o LogLevel=ERROR "$@"
	fi
}

# A remote command that prints one enabled AP slot per radio (the first
# by section order), the BSS whose hostapd state stands for its radio. The
# mesh (.3) and MLO slots are left out; a radio without an enabled SSID
# prints nothing.
AP_RADIO_SLOTS_CMD='slots=
for s in $(uci -q show wireless | sed -n "s/^wireless\.\([^.=]*\)=wifi-iface$/\1/p"); do
	[ "$(uci -q get wireless.$s.mode)" = ap ] || continue
	[ "$(uci -q get wireless.$s.disabled)" = 1 ] && continue
	[ -n "$(uci -q get wireless.$s.mld)" ] && continue
	i=$(uci -q get wireless.$s.ifname)
	case "$i" in wl[01].3) continue ;; wl[01].[1-7]) ;; *) continue ;; esac
	case " $slots" in *" ${i%.*}."*) continue ;; esac
	slots="$slots $i"
done
echo $slots'

# Exits with a message when no host is known.
ap_require_host() {
	[ -n "${AP_HOST:-}" ] && return 0
	echo "error: no AP address: pass it as the first argument, export AP_HOST" \
		"or set AP_HOST in local.env (see local.env.example)" >&2
	exit 2
}
