#!/bin/sh
# Access and persistence checks: SSH key-only and up on an --ssh-key build,
# and the settings overlay (on rootfs_data, recording this build, the
# image's first-boot defaults consumed). Read-only over SSH.
#
# The host part runs the preinit overlay code, the reset button prologue,
# ap-reset and the SSH boot step against stand-in files.

set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/lib.sh"

host_part access

check_init "$@"

echo "== SSH =="

rbatch \
	build 'cat /etc/ap_build' \
	cmdline 'for f in /var/run/dropbear.*.pid; do tr "\000" " " </proc/$(cat $f)/cmdline; echo; done' \
	rom_key 'test -s /rom/etc/ssh-build-key && grep -qxFf /rom/etc/ssh-build-key /etc/dropbear/authorized_keys &&
		[ ! -e /rom/root/.ssh ]' \
	rom_nokey '[ ! -e /rom/etc/ssh-build-key ] && [ ! -e /rom/etc/dropbear/authorized_keys ] &&
		[ ! -e /rom/root/.ssh ]'

case "$(rout build)" in
	*-ssh) rok rom_key
		ok $? "an --ssh-key build with its key in /etc/dropbear, none in /root/.ssh" "$(rout build)" ;;
	*) rok rom_nokey
		ok $? "a public build ships no SSH key" "$(rout build)" ;;
esac
case " $(rout cmdline) " in
	*" -s "*) true ;;
	*) false ;;
esac
ok $? "dropbear runs with password logins off (-s)" "$(rout cmdline)"
methods=$(ssh -o ControlMaster=no -o ControlPath=none -o BatchMode=yes \
	-o PubkeyAuthentication=no -o StrictHostKeyChecking=no \
	-o UserKnownHostsFile=/dev/null -o ConnectTimeout=8 root@"$host" true 2>&1 |
	sed -n 's/.*Permission denied (\(.*\)).*/\1/p')
[ "$methods" = publickey ]
ok $? "the server offers only key logins" "${methods:-no answer}"

echo
echo "== settings overlay =="

ov=$(rssh 'cat /tmp/ap-overlay.state 2>/dev/null
	id=
	for d in /sys/class/ubi/ubi0_*; do
		[ "$(cat $d/name 2>/dev/null)" = rootfs_data ] && id=${d##*_}
	done
	echo "vol=$id"
	echo "ovdev=$(awk "\$2 == \"/overlay\" && \$3 == \"ubifs\" { print \$1 }" /proc/mounts)"
	echo "elsewhere=$(awk -v id="$id" "(\$1 == \"/dev/ubi0_\" id || \$1 == \"ubi0:rootfs_data\") && \$2 != \"/overlay\" { print \$2 }" /proc/mounts | tr "\n" " ")"
	echo "mark=$(cat /overlay/.ap_build 2>/dev/null)"
	echo "want=$(cat /etc/ap_build) $(cat /etc/ap_build_stamp 2>/dev/null)"
	echo "fs_state=$(readlink /overlay/.fs_state 2>/dev/null)"
	echo "left=$(ls /etc/uci-defaults/99_zz_* 2>/dev/null | tr "\n" " ")"') || ov=
ovv() { printf '%s\n' "$ov" | sed -n "s/^$1=//p" | head -n 1; }

info "root overlay" "mode=$(ovv mode) boot=$(ovv boot) reason=$(ovv reason)"
if [ "$(ovv mode)" = ram ] && [ "$(ovv reason)" = "reset button pressed at boot" ]; then
	[ -z "$(ovv ovdev)" ]
	ok $? "the boot escape leaves rootfs_data unmounted" "$(ovv ovdev)"
else
	[ "$(ovv mode)" = flash ] && [ -n "$(ovv vol)" ] && [ "$(ovv ovdev)" = "/dev/ubi0_$(ovv vol)" ] &&
		[ "$(ovv fs_state)" = 2 ]
	ok $? "the settings overlay is the ready rootfs_data volume" \
		"mode=$(ovv mode) reason=$(ovv reason) ovdev=$(ovv ovdev) vol=$(ovv vol) fs_state=$(ovv fs_state)"
	[ -n "$(ovv mark)" ] && [ "$(ovv mark)" = "$(ovv want)" ]
	ok $? "the overlay records this build" "mark=$(ovv mark) want=$(ovv want)"
fi
[ -z "$(ovv elsewhere | tr -d ' ')" ]
ok $? "rootfs_data is mounted nowhere but /overlay" "$(ovv elsewhere)"
[ -z "$(ovv left | tr -d ' ')" ]
ok $? "the image's first-boot defaults ran" "left: $(ovv left)"

summary
