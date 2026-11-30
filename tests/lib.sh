#!/bin/sh
# Shared helpers of the checks in tests/. Each tests/<area>.sh runs its host
# simulation (tests/host/<area>.sh) and then its device part; HOST_ONLY=1
# stops after the simulation, DEVICE_ONLY=1 skips it. tests/host.sh runs
# every simulation, tests/run.sh every device part.
#
# The unit's address is the first argument, AP_HOST or AP_HOST in local.env;
# the key is AP_KEY (environment or local.env), default dev-ssh-key.

proj=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$proj/tools/target.sh"
ap_target "$proj" "${1:-}"
KEY=$AP_KEY
host=$AP_HOST
SID=
PASS=0
FAIL=0

rssh() {
	ap_ssh -i "$KEY" -o ConnectTimeout=8 root@"$host" "$@"
}

# host_part <area>: runs tests/host/<area>.sh in this shell unless
# DEVICE_ONLY is set.
host_part() {
	[ -n "${DEVICE_ONLY:-}" ] || . "$proj/tests/host/$1.sh"
}

check_init() {
	if [ -n "${HOST_ONLY:-}" ]; then
		summary
		exit $?
	fi
	ap_require_host
	[ -r "$KEY" ] || { echo "error: SSH key not readable: $KEY" >&2; exit 2; }
	rssh true 2>/dev/null || { echo "error: cannot reach $host over SSH" >&2; exit 2; }
}

pass() {
	printf 'PASS %-64s %s\n' "$1" "${2:-}"
	PASS=$((PASS + 1))
}

fail() {
	printf 'FAIL %-64s %s\n' "$1" "${2:-}"
	FAIL=$((FAIL + 1))
}

info() {
	printf 'INFO %-64s %s\n' "$1" "${2:-}"
}

# ok <status> <label> [detail]: a pass when status is 0, else a fail with
# the detail. Called as: <condition>; ok $? "label" "detail".
ok() {
	if [ "$1" = 0 ]; then
		pass "$2"
	else
		fail "$2" "${3:-}"
	fi
}

summary() {
	echo
	echo "$PASS passed, $FAIL failed"
	[ "$FAIL" -eq 0 ]
}

# A temporary admin session for LuCI requests, made in one SSH call.
luci_open() {
	SID=$(rssh 'sid=$(ubus call session create | jsonfilter -e "@.ubus_rpc_session")
		[ -n "$sid" ] || exit 1
		exp=$(($(date +%s) + 3600))
		ubus call session set "{\"ubus_rpc_session\":\"$sid\",\"values\":{\"username\":\"admin\",\"token\":\"$sid\",\"expired\":$exp}}" >/dev/null
		ubus call session grant "{\"ubus_rpc_session\":\"$sid\",\"scope\":\"*\",\"objects\":[[\"*\",\"*\"]]}" >/dev/null
		echo "$sid"') || SID=
	[ -n "$SID" ] || { echo "error: could not create a ubus session on $host" >&2; exit 2; }
}

luci_close() {
	[ -n "$SID" ] || return 0
	rssh "ubus call session destroy '{\"ubus_rpc_session\":\"$SID\"}'" >/dev/null 2>&1 || :
	SID=
}

# luci_get <path> [code|body]: the HTTP status or the body of a LuCI page.
luci_get() {
	if [ "${2:-code}" = code ]; then
		curl -s -o /dev/null -w '%{http_code}' -H "Cookie: sysauth=$SID" \
			"http://$host/cgi-bin/luci/$1" 2>/dev/null || echo 000
	else
		curl -s -H "Cookie: sysauth=$SID" "http://$host/cgi-bin/luci/$1" 2>/dev/null
	fi
}

# rbatch <name> <command> [<name> <command>]...: runs the commands in one
# SSH call, each in a subshell with stderr dropped. rok <name> is then true
# when that command succeeded, rout <name> prints its output.
RBATCH=
rbatch() {
	rb=
	while [ $# -ge 2 ]; do
		rb="$rb
echo '@@$1'
( $2
) 2>/dev/null
rb=\$?
echo
echo \"@@\$rb\""
		shift 2
	done
	RBATCH="$RBATCH
$(rssh "$rb")" || :
}

rb_get() {  # name status|output
	printf '%s\n' "$RBATCH" | awk -v n="@@$1" -v want="$2" '
		$0 == n { f = 1; out = ""; st = ""; next }
		f && /^@@[0-9]+$/ { f = 0; st = substr($0, 3); next }
		f { out = out $0 "\n" }
		END { if (want == "status") print st; else printf "%s", out }'
}

rok() {
	[ "$(rb_get "$1" status)" = 0 ]
}

rout() {
	rb_get "$1" output | sed '${/^$/d}'
}

# par <command> [args...]: runs a self-contained block of checks in the
# background; par_wait prints the blocks' output in start order and counts
# their PASS/FAIL lines. A block that ends early counts as a failure.
PAR_DIR=
PAR_N=0
par() {
	[ -n "$PAR_DIR" ] || PAR_DIR=$(mktemp -d "${TMPDIR:-/tmp}/ap-par.XXXXXX") || exit 2
	PAR_N=$((PAR_N + 1))
	("$@"; echo "par: done") >"$PAR_DIR/$PAR_N" 2>&1 &
}

par_wait() {
	wait
	pw_i=1
	while [ "$pw_i" -le "$PAR_N" ]; do
		pw_done=
		while IFS= read -r pw_line || [ -n "$pw_line" ]; do
			case "$pw_line" in
				"par: done") pw_done=1; continue ;;
				"PASS "*) PASS=$((PASS + 1)) ;;
				"FAIL "*) FAIL=$((FAIL + 1)) ;;
			esac
			printf '%s\n' "$pw_line"
		done <"$PAR_DIR/$pw_i"
		[ -n "$pw_done" ] || fail "background check block $pw_i ran to the end"
		pw_i=$((pw_i + 1))
	done
	rm -rf "$PAR_DIR"
	PAR_DIR=
	PAR_N=0
}
