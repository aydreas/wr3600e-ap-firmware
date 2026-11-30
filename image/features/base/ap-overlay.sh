# The root overlay for the preinit mount_root hook.
#
# The vendor mount_root (fstools) puts the overlay on the rootfs_data UBI
# volume, which both A/B slots share. Before it runs:
#
#  - a 3 s window blinks the red internet LED fast; a reset-button press in
#    it boots this time on a RAM overlay and leaves rootfs_data untouched;
#  - rootfs_data is mounted on its own for a moment, and the overlay is
#    prepared for this image (ap_ov_prepare): a new build keeps only the
#    settings (AP_OV_KEEP), an overlay that no build of this image wrote is
#    cleared, the same build keeps everything.
#
# Anything that keeps the flash overlay from coming up ends in a RAM
# overlay; the reason goes to the kernel log and to /tmp/ap-overlay.state.
# Only a failing RAM overlay returns an error.
#
# The AP_OV_* variables move every path for the host checks; the commands
# (mount, umount, usleep, mount_root, ramoverlay) can be shell functions.

AP_OV_UBI=${AP_OV_UBI:-/sys/class/ubi}
AP_OV_LEDS=${AP_OV_LEDS:-/sys/class/leds}
AP_OV_DEBUGFS=${AP_OV_DEBUGFS:-/sys/kernel/debug}
AP_OV_ROM=${AP_OV_ROM:-}
AP_OV_TMP=${AP_OV_TMP:-/tmp}
AP_OV_PROC=${AP_OV_PROC:-/proc}
AP_OV_KMSG=${AP_OV_KMSG:-/dev/kmsg}
AP_OV_OVERLAY=${AP_OV_OVERLAY:-/overlay}
AP_OV_TICKS=${AP_OV_TICKS:-30}
AP_OV_LED=oem:red:internet
AP_OV_GPIO=gpio-39

# The settings a new build keeps, relative to the overlay's upper dir: the
# UCI configs, the user and password files, the SSH host keys and
# authorized keys, the SSH switch of older builds (read once at boot), LuCI
# uploads and the web server certificate. The crontab is not a setting: the
# image and the services rebuild it from the UCI config at boot.
AP_OV_KEEP="etc/config etc/passwd etc/group etc/shadow etc/dropbear
etc/ssh-disabled etc/luci-uploads etc/uhttpd.crt etc/uhttpd.key
etc/luci_priv.key"

ap_ov_log() {
	echo "ap-overlay: $*" >>"$AP_OV_KMSG" 2>/dev/null
	return 0
}

# The build this root carries: the id and the content stamp.
ap_ov_stamp() {
	local id stamp
	id=$(cat "$AP_OV_ROM/etc/ap_build" 2>/dev/null)
	stamp=$(cat "$AP_OV_ROM/etc/ap_build_stamp" 2>/dev/null)
	echo "${id:-unknown} ${stamp:-none}"
}

# The id of the UBI volume with exactly this name; a dynamic volume and not
# one of the boot or slot volumes (1-8).
ap_ov_volume_id() {
	local d id= n=0
	for d in "$AP_OV_UBI"/ubi0_*; do
		[ -f "$d/name" ] || continue
		[ "$(cat "$d/name" 2>/dev/null)" = "$1" ] || continue
		id=${d##*_}
		n=$((n + 1))
	done
	[ "$n" = 1 ] || return 1
	case "$id" in ''|*[!0-9]*) return 1 ;; esac
	[ "$id" -gt 8 ] || return 1
	[ "$(cat "$AP_OV_UBI/ubi0_$id/type" 2>/dev/null)" = dynamic ] || return 1
	echo "$id"
}

ap_ov_button_down() {
	grep -E "^ *$AP_OV_GPIO " "$AP_OV_DEBUGFS/gpio" 2>/dev/null |
		grep -Eq '[[:space:]]in[[:space:]]+lo'
}

# The boot escape window. True when the reset button was pressed in it.
ap_ov_escape() {
	local led=$AP_OV_LEDS/$AP_OV_LED dbg=0 n=0 on=0 max=255 hit=1
	if [ ! -r "$AP_OV_DEBUGFS/gpio" ]; then
		mount -t debugfs debugfs "$AP_OV_DEBUGFS" 2>/dev/null && dbg=1
	fi
	if [ ! -r "$AP_OV_DEBUGFS/gpio" ]; then
		[ "$dbg" = 1 ] && umount "$AP_OV_DEBUGFS" 2>/dev/null
		ap_ov_log "reset button not readable; no boot escape"
		return 1
	fi
	[ -r "$led/max_brightness" ] && read -r max <"$led/max_brightness"
	echo none >"$led/trigger" 2>/dev/null
	while [ "$n" -lt "$AP_OV_TICKS" ]; do
		if ap_ov_button_down; then
			hit=0
			break
		fi
		on=$((1 - on))
		echo $((on * ${max:-255})) >"$led/brightness" 2>/dev/null
		usleep 100000
		n=$((n + 1))
	done
	if [ "$hit" = 0 ]; then
		# Steady on for a second: the press was seen.
		echo "${max:-255}" >"$led/brightness" 2>/dev/null
		usleep 1000000
	fi
	echo 0 >"$led/brightness" 2>/dev/null
	[ "$dbg" = 1 ] && umount "$AP_OV_DEBUGFS" 2>/dev/null
	return "$hit"
}

ap_ov_mark() {  # <volume root> <stamp>
	[ "$(cat "$1/.ap_build" 2>/dev/null)" = "$2" ] && return 0
	printf '%s\n' "$2" >"$1/.ap_build.tmp" && mv "$1/.ap_build.tmp" "$1/.ap_build"
}

# Copies the settings from one upper dir into another, whiteouts included;
# a parent dir takes the mode it has in the source.
ap_ov_keep_copy() {  # <from> <to>
	local p parent mode
	for p in $AP_OV_KEEP; do
		[ -e "$1/$p" ] || [ -L "$1/$p" ] || continue
		parent=${p%/*}
		if [ "$parent" != "$p" ] && [ ! -d "$2/$parent" ]; then
			mkdir -p "$2/$parent" || return 1
			mode=$(stat -c %a "$1/$parent" 2>/dev/null) &&
				chmod "$mode" "$2/$parent"
		fi
		cp -a "$1/$p" "$2/$p" || return 1
	done
}

# Users and groups the new image adds join the kept files.
ap_ov_merge_users() {  # <upper>
	local f
	for f in passwd group shadow; do
		[ -f "$1/etc/$f" ] && [ -f "$AP_OV_ROM/etc/$f" ] || continue
		awk -F: 'NR == FNR { have[$1] = 1; next } !($1 in have)' \
			"$1/etc/$f" "$AP_OV_ROM/etc/$f" >>"$1/etc/$f" || return 1
	done
}

ap_ov_swap() {  # <volume root> <stamp>
	rm -rf "$1/upper.old"
	if [ -d "$1/upper.new" ]; then
		if [ -d "$1/upper" ]; then
			mv "$1/upper" "$1/upper.old" || return 1
		fi
		mv "$1/upper.new" "$1/upper" || return 1
	fi
	ap_ov_mark "$1" "$2" || return 1
	rm -f "$1/.ap_keep_done"
	rm -rf "$1/upper.old" "$1/work"
}

# Prepares the mounted rootfs_data for this build; AP_OV_BOOT says what
# happened: same, fresh, kept, cleared or pending (fstools clears it).
ap_ov_prepare() {  # <volume root> <stamp>
	local v=$1 old
	AP_OV_BOOT=
	# A keep copy that finished before a power loss.
	if [ -f "$v/.ap_keep_done" ]; then
		ap_ov_swap "$v" "$2" || return 1
		AP_OV_BOOT=kept
		return 0
	fi
	rm -rf "$v/upper.new" "$v/upper.old"
	old=$(cat "$v/.ap_build" 2>/dev/null)
	if [ "$old" = "$2" ]; then
		AP_OV_BOOT=same
		return 0
	fi
	# fopivot would move a config archive of another image into the upper
	# dir, and the preinit would unpack it.
	rm -f "$v/sysupgrade.tgz"
	if [ -z "$(ls -A "$v/upper" 2>/dev/null)" ]; then
		rm -rf "$v/work"
		ap_ov_mark "$v" "$2" || return 1
		AP_OV_BOOT=fresh
		return 0
	fi
	# fstools clears an overlay whose state is not ready (2) at mount.
	if [ "$(readlink "$v/.fs_state" 2>/dev/null)" != 2 ]; then
		AP_OV_BOOT=pending
		return 0
	fi
	if [ -z "$old" ]; then
		rm -rf "$v/upper" "$v/work" || return 1
		ap_ov_mark "$v" "$2" || return 1
		AP_OV_BOOT=cleared
		return 0
	fi
	mkdir "$v/upper.new" || return 1
	if ! ap_ov_keep_copy "$v/upper" "$v/upper.new" ||
		! ap_ov_merge_users "$v/upper.new"; then
		rm -rf "$v/upper.new"
		return 1
	fi
	sync
	: >"$v/.ap_keep_done" || return 1
	ap_ov_swap "$v" "$2" || return 1
	AP_OV_BOOT=kept
}

ap_ov_mounted() {  # <mount point> <type>
	awk -v m="$1" -v t="$2" '$2 == m && $3 == t { f = 1 } END { exit !f }' \
		"$AP_OV_PROC/mounts" 2>/dev/null
}

ap_ov_state() {  # <mode> <reason>
	{
		echo "mode=$1"
		echo "reason=$2"
		echo "boot=${AP_OV_BOOT:-}"
		echo "build=$AP_OV_STAMP"
	} >"$AP_OV_TMP/ap-overlay.state" 2>/dev/null
	ap_ov_log "$1 overlay${2:+ ($2)}${AP_OV_BOOT:+, $AP_OV_BOOT}"
}

ap_ov_ram() {  # <reason>
	ramoverlay || return 1
	ap_ov_state ram "$1"
}

ap_overlay_root() {
	local id mp=$AP_OV_TMP/ap-data ok=1
	AP_OV_BOOT=
	AP_OV_STAMP=$(ap_ov_stamp)

	if ap_ov_escape; then
		ap_ov_ram "reset button pressed at boot"
		return
	fi
	if ! id=$(ap_ov_volume_id rootfs_data); then
		ap_ov_ram "no usable rootfs_data volume"
		return
	fi

	mkdir -p "$mp"
	if ! mount -t ubifs ubi0:rootfs_data "$mp" 2>/dev/null; then
		rmdir "$mp" 2>/dev/null
		ap_ov_ram "rootfs_data does not mount"
		return
	fi
	ap_ov_prepare "$mp" "$AP_OV_STAMP" || ok=0
	sync
	if ! umount "$mp" 2>/dev/null; then
		ap_ov_ram "rootfs_data stays mounted"
		return
	fi
	rmdir "$mp" 2>/dev/null
	if [ "$ok" = 0 ]; then
		ap_ov_ram "the settings could not be prepared"
		return
	fi

	mount_root
	if ap_ov_mounted / overlay && ap_ov_mounted "$AP_OV_OVERLAY" ubifs; then
		ap_ov_mark "$AP_OV_OVERLAY" "$AP_OV_STAMP" ||
			ap_ov_log "cannot record the build on the overlay"
		ap_ov_state flash ""
		return 0
	fi
	if ap_ov_mounted / overlay; then
		ap_ov_state ram "mount_root used a RAM overlay"
		return 0
	fi
	ap_ov_ram "mount_root did not mount an overlay"
}
