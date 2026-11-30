#!/bin/sh
# Runs every host simulation (tests/host/<area>.sh, through tests/<area>.sh
# with HOST_ONLY=1) in parallel and reports a combined result. Needs no
# unit. --defaults also builds and checks both image variants
# (tests/defaults.sh, about 1.5 min).
#
# Usage: tests/host.sh [--defaults]

set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

defaults=
for arg in "$@"; do
	case "$arg" in
		--defaults) defaults=1 ;;
		-h|--help)
			sed -n '2,7s/^# \{0,1\}//p' "$0"
			exit 0
			;;
		*)
			echo "usage: $0 [--defaults]" >&2
			exit 2
			;;
	esac
done

out=$(mktemp -d "${TMPDIR:-/tmp}/ap-host.XXXXXX") || exit 2
trap 'rm -rf "$out"' EXIT
trap 'exit 130' INT TERM HUP

names=
for f in "$here"/host/*.sh; do
	n=${f##*/}
	names="$names ${n%.sh}"
done
[ -n "$defaults" ] && names="$names defaults"

start=$(date +%s)
for n in $names; do
	(
		if [ "$n" = defaults ]; then
			bash "$here/defaults.sh"
		else
			HOST_ONLY=1 sh "$here/$n.sh"
		fi >"$out/$n" 2>&1
		echo "$?" >"$out/$n.rc"
	) &
done
wait

passed=0
failed=0
bad=
for n in $names; do
	echo
	echo "== $n (host) =="
	cat "$out/$n"
	counts=$(sed -n 's/^\([0-9][0-9]*\) passed, \([0-9][0-9]*\) failed$/\1 \2/p' "$out/$n" |
		tail -n 1)
	if [ -z "$counts" ] || [ "$(cat "$out/$n.rc")" != 0 ]; then
		bad="$bad $n"
	fi
	set -- $counts
	passed=$((passed + ${1:-0}))
	failed=$((failed + ${2:-0}))
done

echo
if [ -n "$bad" ]; then
	echo "host checks: FAILED ($bad ) $passed passed, $failed failed in $(($(date +%s) - start))s"
	exit 1
fi
echo "host checks: PASS $passed passed in $(($(date +%s) - start))s"
