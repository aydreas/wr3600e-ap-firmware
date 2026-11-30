# Host part of tests/access.sh: the preinit overlay code (boot escape and
# the per-build keep logic), the reset button prologue and ap-reset, and the
# SSH boot step (sshctl-ap), each against stand-in files.
# Sourced by tests/access.sh unless DEVICE_ONLY is set.

feat=$here/../image/features
rootfs=$here/../vendor/firmware/AP3600-R92-2.5.11/rootfs
atmp=$(mktemp -d "${TMPDIR:-/tmp}/ap-access.XXXXXX") || exit 2
trap 'rm -rf "${atmp:?}"' EXIT INT TERM HUP

echo "== root overlay at boot =="

ov_src=$feat/base/ap-overlay.sh
NEW="b2-ssh 2222"
OLD="b1-ssh 1111"
CAN_MKNOD=0
mknod "$atmp/probe" c 0 0 2>/dev/null && CAN_MKNOD=1 && rm -f "$atmp/probe"

# A stand-in tree in $T: rootfs_data as UBI volume 15 above the slot
# volumes, the new image's rom files, the boot LED and a released button.
ov_tree() {
	T=$(mktemp -d "$atmp/ov.XXXXXX") || exit 2
	mkdir -p "$T/ubi/ubi0_4" "$T/ubi/ubi0_10" "$T/ubi/ubi0_15" "$T/vol" "$T/rom/etc" \
		"$T/leds/oem:red:internet" "$T/proc" "$T/tmp"
	echo rootfs1 >"$T/ubi/ubi0_4/name"
	echo static >"$T/ubi/ubi0_4/type"
	echo data >"$T/ubi/ubi0_10/name"
	echo dynamic >"$T/ubi/ubi0_10/type"
	echo rootfs_data >"$T/ubi/ubi0_15/name"
	echo dynamic >"$T/ubi/ubi0_15/type"
	echo "${NEW% *}" >"$T/rom/etc/ap_build"
	echo "${NEW#* }" >"$T/rom/etc/ap_build_stamp"
	printf 'root:x:0:0:root:/root:/bin/ash\nnewsvc:x:77:77::/var:/bin/false\n' >"$T/rom/etc/passwd"
	printf 'root::0:0:99999:7:::\nnewsvc:*:0:0:99999:7:::\n' >"$T/rom/etc/shadow"
	echo 1 >"$T/leds/oem:red:internet/max_brightness"
	: >"$T/proc/mounts"
	PRESS_AT=0
	MR=flash
}

# An overlay the old build wrote: settings plus files of the old image.
ov_used() {
	u=$T/vol/upper
	mkdir -p "$u/etc/config" "$u/etc/dropbear" "$u/root/.ssh" "$u/sbin" \
		"$u/etc/uci-defaults" "$u/etc/crontabs" "$T/vol/work/work"
	echo "config wifi-iface wlan00" >"$u/etc/config/wireless"
	printf 'root:x:0:0:root:/root:/bin/ash\nadmin:x:1000:1000::/var:/bin/false\n' >"$u/etc/passwd"
	printf 'root:$1$x:0:0:99999:7:::\nadmin:$1$y:0:0:99999:7:::\n' >"$u/etc/shadow"
	echo hostkey >"$u/etc/dropbear/dropbear_ed25519_host_key"
	echo "ssh-ed25519 AAAAuser" >"$u/etc/dropbear/authorized_keys"
	echo "ssh-ed25519 AAAAold" >"$u/root/.ssh/authorized_keys"
	echo "old wifi" >"$u/sbin/wifi"
	echo "old inittab" >"$u/etc/inittab"
	echo "0 3 * * * autoupgrade" >"$u/etc/crontabs/root"
	if [ "$CAN_MKNOD" = 1 ]; then
		mknod "$u/etc/ssh-disabled" c 0 0
		mknod "$u/etc/uci-defaults/99_zz_base" c 0 0
	fi
	ln -s 2 "$T/vol/.fs_state"
	echo "$OLD" >"$T/vol/.ap_build"
}

# Runs ap_overlay_root in a subshell with mount, umount, usleep, mount_root
# and ramoverlay as recording stand-ins; the result goes to $T/rc.
ov_run() {
	(
		AP_OV_UBI=$T/ubi AP_OV_LEDS=$T/leds AP_OV_DEBUGFS=$T/dbg AP_OV_ROM=$T/rom
		AP_OV_TMP=$T/tmp AP_OV_PROC=$T/proc AP_OV_KMSG=$T/kmsg AP_OV_OVERLAY=$T/vol
		. "$ov_src"
		TICK=0
		mount() {
			echo "mount $*" >>"$T/calls"
			case "$*" in
				*debugfs*)
					[ -f "$T/no-debugfs" ] && return 1
					mkdir -p "$T/dbg"
					echo " gpio-39  (                    |reset               ) in  hi IRQ ACTIVE LOW" >"$T/dbg/gpio"
					;;
				*ubifs*)
					[ -f "$T/vol-bad" ] && return 1
					rmdir "$4" && ln -s "$T/vol" "$4"
					;;
			esac
		}
		umount() {
			echo "umount $*" >>"$T/calls"
			if [ -L "$1" ]; then rm "$1"; elif [ "$1" = "$T/dbg" ]; then rm -rf "$T/dbg"; fi
		}
		usleep() {
			TICK=$((TICK + 1))
			[ "$PRESS_AT" -gt 0 ] && [ "$TICK" -eq "$PRESS_AT" ] && [ -f "$T/dbg/gpio" ] &&
				sed -i 's/ in  hi / in  lo /' "$T/dbg/gpio"
			echo "$TICK" >"$T/ticks"
		}
		mount_root() {
			echo mount_root >>"$T/calls"
			ls -A "$T/vol" >"$T/vol-at-mount_root"
			[ -L "$T/tmp/ap-data" ] && echo still-mounted >>"$T/calls"
			case "$MR" in
				flash)
					[ -f "$T/mr-drops-mark" ] && rm -f "$T/vol/.ap_build"
					printf '/dev/ubi0_15 %s ubifs rw 0 0\noverlayfs:/overlay / overlay rw 0 0\n' "$T/vol" >"$T/proc/mounts"
					;;
				tmpfs) echo 'overlayfs:/tmp/root / overlay rw 0 0' >"$T/proc/mounts" ;;
			esac
			return 0
		}
		ramoverlay() {
			echo ramoverlay >>"$T/calls"
			[ ! -f "$T/ram-fails" ]
		}
		ap_overlay_root
		echo "$?" >"$T/rc"
	) >/dev/null 2>&1
}

st() { sed -n "s/^$1=//p" "$T/tmp/ap-overlay.state" 2>/dev/null; }
called() { grep -q "^$1" "$T/calls" 2>/dev/null; }
listing() {
	(cd "$1" && find . -print0 2>/dev/null | LC_ALL=C sort -z |
		xargs -0 ls -ld --time-style=+%s.%N 2>/dev/null)
}
mode() { echo "mode=$(st mode) boot=$(st boot) reason=$(st reason)"; }

ov_tree
ov_used
echo "$NEW" >"$T/vol/.ap_build"
before=$(listing "$T/vol")
ov_run
[ "$(st mode)/$(st boot)/$(cat "$T/rc")" = flash/same/0 ] && ! called ramoverlay &&
	[ "$before" = "$(listing "$T/vol")" ]
ok $? "same build: the flash overlay comes up and nothing on it changes" "$(mode)"
called "mount -t debugfs" && called "umount $T/dbg" && [ ! -e "$T/dbg" ] &&
	! grep -q still-mounted "$T/calls" && [ "$(cat "$T/ticks")" = 30 ]
ok $? "the 3 s escape window reads the button through debugfs and unmounts both" "ticks=$(cat "$T/ticks")"

ov_tree
ov_used
before=$(listing "$T/vol")
PRESS_AT=7
ov_run
[ "$(st mode)" = ram ] && [ "$(st reason)" = "reset button pressed at boot" ] && called ramoverlay &&
	! called "mount -t ubifs" && ! called mount_root && [ "$before" = "$(listing "$T/vol")" ] &&
	[ ! -e "$T/dbg" ]
ok $? "a press in the window boots on the RAM overlay, rootfs_data untouched" "$(mode)"

ov_tree
echo "$NEW" >"$T/vol/.ap_build"
: >"$T/no-debugfs"
ov_run
[ "$(st mode)" = flash ] && [ ! -e "$T/ticks" ]
ok $? "an unreadable button skips the window, not the flash overlay" "$(mode)"

# Volumes that are not exactly one dynamic rootfs_data above the slot ids,
# and a volume that does not mount: the RAM overlay, no mount_root.
for case in none two slot bad; do
	ov_tree
	case "$case" in
		none) rm -rf "$T/ubi/ubi0_15" ;;
		two) mkdir "$T/ubi/ubi0_20"; echo rootfs_data >"$T/ubi/ubi0_20/name"; echo dynamic >"$T/ubi/ubi0_20/type" ;;
		slot) echo rootfs2 >"$T/ubi/ubi0_15/name"; echo rootfs_data >"$T/ubi/ubi0_4/name"; echo dynamic >"$T/ubi/ubi0_4/type" ;;
		bad) : >"$T/vol-bad" ;;
	esac
	ov_run
	[ "$(st mode)/$(cat "$T/rc")" = ram/0 ] && ! called mount_root &&
		{ [ "$case" = bad ] || ! called "mount -t ubifs"; }
	ok $? "rootfs_data $case: the RAM overlay, nothing else mounted" "$(mode)"
done

ov_tree
ov_used
ov_run
[ "$(st boot)" = kept ] && [ "$(cat "$T/vol/.ap_build")" = "$NEW" ] && [ -f "$u/etc/config/wireless" ] &&
	[ -f "$u/etc/dropbear/dropbear_ed25519_host_key" ] && [ -f "$u/etc/dropbear/authorized_keys" ] &&
	grep -q '^admin:\$1\$y' "$u/etc/shadow" && grep -q '^newsvc:' "$u/etc/passwd" &&
	grep -qx upper "$T/vol-at-mount_root"
ok $? "a new build keeps the settings, host keys, keys and users" "$(mode)"
[ ! -e "$u/sbin/wifi" ] && [ ! -e "$u/etc/inittab" ] && [ ! -e "$u/etc/crontabs" ] && [ ! -e "$u/root" ] &&
	[ ! -e "$T/vol/work" ] && [ ! -e "$T/vol/upper.new" ] &&
	{ [ "$CAN_MKNOD" = 0 ] || { [ -c "$u/etc/ssh-disabled" ] && [ ! -e "$u/etc/uci-defaults/99_zz_base" ]; }; }
ok $? "it drops the old image's files, root's key copy and the crontab; the first-boot defaults run again" \
	"$(cd "$u" && find . | tr '\n' ' ')"

ov_tree
ov_used
before=$(listing "$u")
( cp() { return 1; }; ov_run )
[ "$(st mode)" = ram ] && [ "$before" = "$(listing "$u")" ] && [ ! -e "$T/vol/upper.new" ] &&
	[ "$(cat "$T/vol/.ap_build")" = "$OLD" ] && ! called mount_root
ok $? "a failed keep copy changes nothing and boots on RAM" "$(mode)"

ov_tree
ov_used
mkdir -p "$T/vol/upper.new/etc/config"
echo kept >"$T/vol/upper.new/etc/config/wireless"
: >"$T/vol/.ap_keep_done"
ov_run
[ "$(cat "$u/etc/config/wireless")" = kept ] && [ ! -e "$u/sbin" ] && [ ! -e "$T/vol/.ap_keep_done" ]
ok $? "a power loss after the keep copy: the swap completes"

ov_tree
ov_used
mkdir -p "$T/vol/upper.new/etc"
echo partial >"$T/vol/upper.new/etc/partial"
ov_run
[ "$(st boot)" = kept ] && [ ! -e "$u/etc/partial" ] && [ -f "$u/etc/config/wireless" ]
ok $? "a power loss during the keep copy: it starts again" "$(mode)"

ov_tree
ov_used
rm -f "$T/vol/.ap_build"
echo stock >"$T/vol/sysupgrade.tgz"
ov_run
[ "$(st boot)" = cleared ] && [ ! -e "$u" ] && [ ! -e "$T/vol/sysupgrade.tgz" ] &&
	[ "$(cat "$T/vol/.ap_build")" = "$NEW" ]
ok $? "an overlay no build of this image wrote is cleared" "$(mode)"

ov_tree
ov_run
[ "$(st boot)/$(st mode)" = fresh/flash ] && [ "$(cat "$T/vol/.ap_build")" = "$NEW" ]
ok $? "an empty volume starts fresh" "$(mode)"

# As the vendor reset (jffs2reset on the mounted overlay) leaves it: every
# file gone, the state pending or gone. Nothing old comes back.
for fs_state in gone pending; do
	ov_tree
	ov_used
	find "$T/vol" ! -type d -exec rm -f {} +
	[ "$fs_state" = pending ] && ln -s 1 "$T/vol/.fs_state"
	ov_run
	left=$(cd "$T/vol" && find . ! -type d ! -name .ap_build ! -name .fs_state)
	case "$(st boot)" in pending|fresh|cleared) [ -z "$left" ] ;; *) false ;; esac
	ok $? "after the vendor reset (state $fs_state) the overlay starts empty" "$(mode) left: $left"
done

# After a configuration restore the record names no build.
ov_tree
ov_used
echo restored >"$T/vol/.ap_build"
ov_run
[ "$(st boot)" = kept ] && [ -f "$u/etc/config/wireless" ] && [ ! -e "$u/etc/inittab" ]
ok $? "after a restore the next boot keeps only the settings" "$(mode)"

ov_tree
ov_used
ln -sfn 1 "$T/vol/.fs_state"
before=$(listing "$u")
ov_run
[ "$(st boot)" = pending ] && [ "$before" = "$(listing "$u")" ]
ok $? "an overlay fstools will clear is left to fstools" "$(mode)"

ov_tree
: >"$T/mr-drops-mark"
ov_run
[ "$(cat "$T/vol/.ap_build" 2>/dev/null)" = "$NEW" ]
ok $? "the build record is written again when mount_root dropped it"

ov_tree
MR=tmpfs
ov_run
[ "$(st mode)" = ram ] && [ "$(st reason)" = "mount_root used a RAM overlay" ] && ! called ramoverlay
ok $? "mount_root's own RAM overlay is reported, not stacked" "$(mode)"
ov_tree
MR=none
ov_run
[ "$(st mode)/$(cat "$T/rc")" = ram/0 ] && called ramoverlay
ok $? "no overlay from mount_root: the RAM overlay" "$(mode)"
ov_tree
MR=none
: >"$T/ram-fails"
ov_run
[ "$(cat "$T/rc")" != 0 ]
ok $? "only a failing RAM overlay is an error (the hook reboots)"

echo
echo "== reset button =="

# The vendor /etc/reset with the build's patch (reset_handler in
# image/features/system/install.py), with its paths moved into $B; preset,
# jffs2reset, reboot, ubus and ap-reset are recorders. dash has no == in
# test.
B=$atmp/button
mkdir -p "$B/run" "$B/bin" "$B/lib/functions"
python3 -I -B - "$feat/system/install.py" "$rootfs/etc/reset" >"$B/vendor-handler" 2>/dev/null <<'EOF'
import importlib.util, sys
sys.argv[1:2] = [sys.argv[1]]
spec = importlib.util.spec_from_file_location("system_install", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
sys.stdout.write(mod.reset_handler(open(sys.argv[2]).read()))
EOF
ok $? "the vendor reset handler takes the build's patch" "needs vendor/firmware/"
sed -e "s|/var/run/|$B/run/|g" -e "s|/proc/mounts|$B/mounts|g" \
	-e "s|/proc/uptime|$B/uptime|g" -e "s|/lib/functions|$B/lib/functions|g" \
	-e "s|/etc/rc.button/wps|$B/wps|g" -e "s|/dev/console|/dev/null|g" -e "s/ == / = /g" \
	-e "s|/usr/sbin/ap-reset|$B/bin/ap-reset|" "$B/vendor-handler" >"$B/handler"
for c in ap-reset preset jffs2reset reboot ubus; do
	printf '#!/bin/sh\necho "%s $*" >>"%s/calls"\n[ ! -f "%s/fail.%s" ]\n' "$c" "$B" "$B" "$c" >"$B/bin/$c"
done
printf '#!/bin/sh\n:\n' >"$B/bin/uci"
printf '#!/bin/sh\necho OK\n' >"$B/bin/bdinfo"
: >"$B/lib/functions/leds.sh"
: >"$B/lib/functions.sh"
: >"$B/wps"
: >"$B/run/config.md5"
chmod 755 "$B"/bin/*
echo "500.25 900.00" >"$B/uptime"
printf '/dev/ubi0_15 /overlay ubifs rw 0 0\n' >"$B/mounts"
press() {  # action seen
	ACTION=$1 SEEN=$2 BUTTON=reset PATH=$B/bin:$PATH sh "$B/handler" >/dev/null 2>&1
}
calls() {  # what the release started in the background
	sleep 0.3
	cat "$B/calls" 2>/dev/null | tr '\n' ';'
}
hold() {  # seconds: the press, the procd timeout, the release
	rm -f "$B/calls"
	press pressed 30
	press timeout 2
	armed=$(cat "$B/run/ap-reset.armed" 2>/dev/null)
	press released "$1"
}

hold 9
[ -z "$(calls)" ] && [ -z "$armed" ]
ok $? "before the boot finished a hold does nothing" "$(calls)"
: >"$B/run/init.done"
hold 3
[ "$armed" = 500 ] && [ "$(calls)" = "preset restore;reboot ;" ]
ok $? "a hold arms the LED signal with the press uptime; its release resets" "armed=$armed $(calls)"
rm -f "$B/calls"
press pressed 0
press released 1
[ -z "$(calls)" ] && [ ! -e "$B/run/ap-reset.armed" ]
ok $? "a short press does nothing and arms nothing" "$(calls)"
: >"$B/fail.preset"
hold 5
c=$(calls)
[ ! -e "$B/run/ap-reset.armed" ] && [ "$c" = "preset restore;" ]
ok $? "a failed reset does not restart and ends the LED signal" "$c"
rm -f "$B/fail.preset"
printf 'root /tmp/root tmpfs rw 0 0\noverlayfs:/tmp/root/root / overlay rw 0 0\n' >"$B/mounts"
hold 3
r3=$(calls)
hold 70
[ "$r3" = "ap-reset ;" ] && [ "$(calls)" = "ap-reset ;" ]
ok $? "without the flash overlay a hold of 2 s or 60 s runs ap-reset only" "$r3 / $(calls)"

# The LED daemon shows the armed hold on every LED: one round against a
# stand-in sysfs, with its other inputs failing.
L=$atmp/leds
mkdir -p "$L/bin" "$L/root/proc/net" "$L/root/var/run" "$L/root/tmp"
for l in green:lan1 green:lan2 green:lan3 green:wan green:status green:wifi green:wifi5g \
	green:internet red:internet; do
	d=$L/root/sys/class/leds/oem:$l
	mkdir -p "$d"
	echo none >"$d/trigger"
	echo 0 >"$d/brightness"
	echo 255 >"$d/max_brightness"
done
for c in uci hostapd_cli ping ubus jsonfilter; do printf '#!/bin/sh\nexit 1\n' >"$L/bin/$c"; done
printf '#!/bin/sh\nsleep 0.1\n' >"$L/bin/usleep"
chmod 755 "$L/bin/"*
echo "1000.00 1.00" >"$L/root/proc/uptime"
leds_round() {
	AP_LEDS_ROOT=$L/root AP_NET_LIB=$feat/lan/ap-net.sh PATH=$L/bin:$PATH \
		timeout 20 sh "$feat/system/ap-leds" once >/dev/null 2>&1
	for d in "$L"/root/sys/class/leds/*; do echo "$(cat "$d/trigger")/$(cat "$d/delay_on" 2>/dev/null)"; done |
		sort | uniq -c | awk '{ printf "%s*%s ", $1, $2 }'
}
idle=$(leds_round)
echo 990 >"$L/root/var/run/ap-reset.armed"
armed=$(leds_round)
[ "$armed" = "9*timer/150 " ] && [ "$idle" != "$armed" ]
ok $? "the LED daemon blinks all nine LEDs fast while a hold is armed" "idle: $idle armed: $armed"

# ap-reset against a stand-in UBI sysfs, mount table and /data.
reset_tree() {
	A=$(mktemp -d "$atmp/reset.XXXXXX") || exit 2
	mkdir -p "$A/ubi/ubi0_15" "$A/ubi/ubi0_10" "$A/bin" "$A/data/licenses"
	echo rootfs_data >"$A/ubi/ubi0_15/name"
	echo dynamic >"$A/ubi/ubi0_15/type"
	echo data >"$A/ubi/ubi0_10/name"
	echo dynamic >"$A/ubi/ubi0_10/type"
	for f in .user_nvram.setting .kernel_nvram.setting psi psi_wifi calibration.bin licenses/pak; do
		echo x >"$A/data/$f"
	done
	for c in ubiupdatevol reboot sync logger; do
		printf '#!/bin/sh\necho "%s $*" >>"%s/calls"\n' "$c" "$A" >"$A/bin/$c"
		chmod 755 "$A/bin/$c"
	done
	printf "${1:-tmpfs /tmp tmpfs rw 0 0}\n" >"$A/mounts"
	AP_RESET_UBI=$A/ubi AP_RESET_MOUNTS=$A/mounts AP_RESET_DEV=/dev AP_RESET_DATA=$A/data \
		PATH=$A/bin:$PATH sh "$feat/system/ap-reset" >/dev/null 2>&1
	echo $? >"$A/rc"
}
acalls() { grep -v '^logger' "$A/calls" 2>/dev/null | tr '\n' ';'; }
data_left() { (cd "$A/data" && find . -type f | LC_ALL=C sort | tr '\n' ' '); }

reset_tree
[ "$(acalls)" = "ubiupdatevol /dev/ubi0_15 -t;sync ;reboot ;" ] &&
	[ "$(data_left)" = "./calibration.bin ./licenses/pak " ]
ok $? "ap-reset empties rootfs_data and removes only the NVRAM copies" "$(acalls) left: $(data_left)"
reset_tree '/dev/ubi0_15 /overlay ubifs rw 0 0'
[ "$(cat "$A/rc")" != 0 ] && [ -z "$(acalls)" ] && [ "$(data_left | wc -w)" = 6 ]
ok $? "ap-reset refuses while the flash overlay is mounted" "$(acalls)"
reset_tree 'ubi0:rootfs_data /mnt/x ubifs rw 0 0'
[ "$(cat "$A/rc")" != 0 ] && [ -z "$(acalls)" ]
ok $? "ap-reset refuses while rootfs_data is mounted elsewhere" "$(acalls)"

echo
echo "== SSH boot step =="

# sshctl-ap in a scratch root with the image's uci (through qemu-arm-static).
if ! command -v qemu-arm-static >/dev/null 2>&1 || [ ! -x "$rootfs/sbin/uci" ]; then
	fail "SSH boot step" "needs qemu-arm-static and vendor/firmware/ (the image's uci)"
else
	mkdir -p "$atmp/bin"
	printf '#!/bin/sh\nexec qemu-arm-static -L "%s" "%s/sbin/uci" "$@"\n' "$rootfs" "$rootfs" >"$atmp/bin/uci"
	chmod 755 "$atmp/bin/uci"
	KEY1='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa user'
	KEY2='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb build'
	ssh_tree() {
		R=$(mktemp -d "$atmp/ssh.XXXXXX") || exit 2
		mkdir -p "$R/etc/config" "$R/etc/init.d" "$R/etc/dropbear" \
			"$R/proc/net" "$R/rom/etc/config" "$R/var/run"
		: >"$R/proc/net/tcp"
		: >"$R/proc/net/tcp6"
		printf '#!/bin/sh\necho "$*" >>"%s/init.calls"\n' "$R" >"$R/etc/init.d/dropbear"
		chmod 755 "$R/etc/init.d/dropbear"
	}
	ssh_boot() {
		SSHCTL_PREFIX=$R PATH=$atmp/bin:$PATH sh "$feat/ssh/sshctl-ap" boot 2>/dev/null
	}
	opts() {  # enable/PasswordAuth/RootPasswordAuth
		for o in enable PasswordAuth RootPasswordAuth; do
			v=$(PATH=$atmp/bin:$PATH uci -q -c "$R/etc/config" -t "$R/tmp/.uci" get "dropbear.@dropbear[0].$o")
			printf '%s/' "$v"
		done | sed 's|/$||'
	}
	# Settings kept from a build that switched SSH with /etc/ssh-disabled.
	migrate() {  # file|none yes|no|comment
		ssh_tree
		printf "config dropbear\n\toption PasswordAuth 'on'\n\toption RootPasswordAuth 'on'\n" >"$R/etc/config/dropbear"
		[ "$1" = file ] && : >"$R/etc/ssh-disabled"
		case "$2" in
			yes) echo "$KEY1" >"$R/etc/dropbear/authorized_keys" ;;
			comment) printf '# none yet\n\n' >"$R/etc/dropbear/authorized_keys" ;;
		esac
		ssh_boot
		got=$(opts)
	}
	migrate file yes
	[ "$got" = 0/0/0 ]
	ok $? "older settings with the off switch: SSH off, password logins off" "$got"
	migrate none yes
	[ "$got" = 1/0/0 ]
	ok $? "older settings without the off switch and with a key: SSH on, key only" "$got"
	migrate none no
	g1=$got
	migrate none comment
	[ "$g1/$got" = 0/0/0/0/0/0 ]
	ok $? "older settings without a key (or only comments): SSH off" "$g1 $got"
	migrate file yes
	PATH=$atmp/bin:$PATH uci -q -c "$R/etc/config" -t "$R/tmp/.uci" set 'dropbear.@dropbear[0].enable=1'
	PATH=$atmp/bin:$PATH uci -q -c "$R/etc/config" -t "$R/tmp/.uci" commit dropbear
	ssh_boot
	[ "$(opts)" = 1/0/0 ]
	ok $? "the off switch is mapped once; a later boot keeps what the page set" "$(opts)"

	# A development build puts its config and key back, whatever was kept.
	ssh_tree
	printf "config dropbear\n\toption enable '1'\n\toption PasswordAuth '0'\n\toption RootPasswordAuth '0'\n\toption Port '22'\n" \
		>"$R/rom/etc/config/dropbear"
	echo "$KEY2" >"$R/rom/etc/ssh-build-key"
	printf "config dropbear\n\toption enable '0'\n\toption Port '2222'\n\toption PasswordAuth 'on'\n" >"$R/etc/config/dropbear"
	echo "$KEY1" >"$R/etc/dropbear/authorized_keys"
	: >"$R/etc/ssh-disabled"
	mkdir -p "$R/root/.ssh"
	echo "$KEY1" >"$R/root/.ssh/authorized_keys"
	ssh_boot
	ssh_boot
	cmp -s "$R/etc/config/dropbear" "$R/rom/etc/config/dropbear"
	ok $? "development boot: the image's dropbear config replaces the kept one"
	[ "$(cat "$R/etc/dropbear/authorized_keys")" = "$KEY1
$KEY2" ] && [ "$(stat -c %a "$R/etc/dropbear/authorized_keys")" = 600 ]
	ok $? "development boot: the build key is added once to the key file (0600)"
	[ -d "$R/root" ] && [ ! -e "$R/root/.ssh" ]
	ok $? "the boot step removes root's key copy of an older build"
fi

rm -rf "${atmp:?}"
trap - EXIT INT TERM HUP
