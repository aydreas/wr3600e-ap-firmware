#!/bin/sh
# Flashes a custom FIT (bootfs + nand_squashfs) to the inactive A/B slot,
# commits it, and reboots.  Runs on the router as root.
#
# The loader, U-Boot and the active slot are not touched.  If the new slot
# does not boot, the stock image can still be written through the U-Boot
# recovery page or the old slot can be committed again over UART.
#
# Before writing, the UBI free space is checked against the inactive slot's
# reserved eraseblocks.  --dry-run prints the calculation without changing
# anything.
#
# Usage: flash-custom.sh [--yes] [--keep-config] [--dry-run] [--once] [--slot 1|2] <image.bin>
# --once arms a single boot of the new slot without committing it; the next
# boot returns to the committed slot. Without it the new slot is committed
# and selected for the next boot.
# --keep-config keeps the settings overlay on rootfs_data (an AP image keeps
# only the settings on the first boot of a new build). Without it the
# overlay is reset: jffs2reset when it is mounted, otherwise the
# rootfs_data volume is emptied. Only rootfs_data is touched, never /data.
set -u

YES=0
KEEP=0
DRY=0
ONCE=0
SLOT=

die() { echo "error: $*" >&2; exit 1; }
usage() { awk 'NR > 1 { if ($0 !~ /^#/) exit; sub(/^# ?/, ""); print }' "$0"; exit "${1:-0}"; }

while [ $# -gt 0 ]; do
	case "$1" in
		--yes) YES=1; shift ;;
		--keep-config) KEEP=1; shift ;;
		--dry-run) DRY=1; shift ;;
		--once) ONCE=1; shift ;;
		--slot) SLOT=$2; shift 2 ;;
		-h|--help) usage ;;
		-*) die "unknown argument: $1" ;;
		*) [ -z "${IMG:-}" ] || die "more than one image given"; IMG=$1; shift ;;
	esac
done

[ -n "${IMG:-}" ] || usage 1
[ -f "$IMG" ] || die "image not found: $IMG"
[ "$DRY" = 1 ] || [ "$(id -u)" = 0 ] || die "must run as root"

for tool in dumpimage stat awk hexdump; do
	command -v "$tool" >/dev/null 2>&1 || die "$tool is not available"
done

magic() {
	hexdump -v -n 4 -e '1/1 "%02x"' "$1" 2>/dev/null
}

WORK=$(mktemp -d /tmp/cudy-flash.XXXXXX) || die "cannot create work directory"
trap 'rm -rf "$WORK"' EXIT

# ---- extract the two sections we know how to place -------------------------
dumpimage -l "$IMG" >"$WORK/list" 2>/dev/null || die "$IMG is not a FIT image"
awk '/^ Image/ { name=$3; gsub(/[()]/, "", name); print $2, name }' \
	"$WORK/list" >"$WORK/sections"

index_of() {
	awk -v want="$1" '$2 == want { print $1; exit }' "$WORK/sections"
}
bootfs_idx=$(index_of bootfs)
rootfs_idx=$(index_of nand_squashfs)
[ -n "$bootfs_idx" ] || die "image has no bootfs section"
[ -n "$rootfs_idx" ] || die "image has no nand_squashfs section"

dumpimage -T flat_dt -p "$bootfs_idx" -o "$WORK/bootfs.bin" "$IMG" >/dev/null ||
	die "failed to extract bootfs"
dumpimage -T flat_dt -p "$rootfs_idx" -o "$WORK/nand_squashfs.bin" "$IMG" >/dev/null ||
	die "failed to extract nand_squashfs"

[ "$(magic "$WORK/bootfs.bin")" = "d00dfeed" ] ||
	die "bootfs section is not a FIT"
[ "$(magic "$WORK/nand_squashfs.bin")" = "68737173" ] ||
	die "nand_squashfs section is not SquashFS"

bootfs_size=$(stat -c %s "$WORK/bootfs.bin")
rootfs_size=$(stat -c %s "$WORK/nand_squashfs.bin")
[ "$bootfs_size" -gt 0 ] && [ "$rootfs_size" -gt 0 ] || die "empty image section"

# ---- pick the inactive slot ------------------------------------------------
# The running slot comes from the kernel's root= (ubiblock0_4 = slot 1,
# ubiblock0_6 = slot 2), falling back to the vendor helper.
active=
case "$(cat /proc/cmdline 2>/dev/null)" in
	*root=/dev/ubiblock0_4*) active=1 ;;
	*root=/dev/ubiblock0_6*) active=2 ;;
esac
if [ -z "$active" ]; then
	rootfs_dev=$(sh /etc/get_rootfs_dev.sh 2>/dev/null)
	case "$rootfs_dev" in
		*_4|*rootfs1*) active=1 ;;
		*_6|*rootfs2*) active=2 ;;
	esac
fi

if [ -n "$SLOT" ]; then
	case "$SLOT" in 1|2) inactive=$SLOT ;; *) die "--slot must be 1 or 2" ;; esac
	[ "$SLOT" != "$active" ] ||
		die "slot $SLOT is the running slot; flash the other slot or reboot first"
else
	case "$active" in
		1) inactive=2 ;;
		2) inactive=1 ;;
		*) die "cannot determine the running slot; use --slot" ;;
	esac
fi
echo "running slot: ${active:-unknown} -> flashing slot $inactive"

# ---- UBI helpers -----------------------------------------------------------
# UBI_SYSFS is only for host-side dry-runs; the device uses the default.
UBI=${UBI_SYSFS:-/sys/class/ubi/ubi0}
UBI_DIR=${UBI%/*}
[ "$DRY" = 1 ] || [ -d "$UBI" ] || die "UBI device ubi0 is not attached"

volpath() {
	for d in "$UBI"/ubi0_* "$UBI_DIR"/ubi0_*; do
		[ -d "$d" ] || continue
		[ -f "$d/name" ] || continue
		[ "$(cat "$d/name")" = "$1" ] || continue
		printf '%s\n' "$d"
		return 0
	done
	return 1
}

volid() {
	p=$(volpath "$1") || return 1
	printf '%s\n' "${p##*_}"
}

ubi_space_check() {
	if [ ! -d "$UBI" ]; then
		echo "UBI space: skipped (no $UBI)"
		return 0
	fi

	# UBI sysfs eraseblock_size is ubi->leb_size (the logical eraseblock size),
	# not the raw MTD PEB size.
	leb=$(cat "$UBI/eraseblock_size" 2>/dev/null) || {
		echo "UBI space: skipped (no eraseblock_size)"
		return 0
	}
	[ "$leb" -gt 0 ] || {
		echo "UBI space: skipped (bad eraseblock_size)"
		return 0
	}
	avail=$(cat "$UBI/avail_eraseblocks" 2>/dev/null) || {
		echo "UBI space: skipped (no avail_eraseblocks)"
		return 0
	}

	reserved_of() {
		p=$(volpath "$1" 2>/dev/null) || { echo 0; return; }
		cat "$p/reserved_ebs" 2>/dev/null || echo 0
	}
	bootfs_reserved=$(reserved_of "bootfs$inactive")
	rootfs_reserved=$(reserved_of "rootfs$inactive")

	need_bootfs=$(( (bootfs_size + leb - 1) / leb ))
	need_rootfs=$(( (rootfs_size + leb - 1) / leb ))
	need=$((need_bootfs + need_rootfs))
	# flash_volume recreates bootfs before removing the inactive rootfs.
	have_bootfs=$((avail + bootfs_reserved))
	have_rootfs=$((avail + bootfs_reserved + rootfs_reserved - need_bootfs))

	echo "UBI: LEB $leb B, free $avail PEBs"
	echo "UBI: inactive bootfs$inactive ${bootfs_reserved} PEBs, rootfs$inactive ${rootfs_reserved} PEBs"
	echo "UBI: image needs $need_bootfs + $need_rootfs = $need PEBs; bootfs step has $have_bootfs, rootfs step has $have_rootfs"

	if [ "$need_bootfs" -gt "$have_bootfs" ] || [ "$need_rootfs" -gt "$have_rootfs" ]; then
		echo "UBI space: NOT ENOUGH (bootfs $need_bootfs/$have_bootfs, rootfs $need_rootfs/$have_rootfs)" >&2
		echo "  The AP-hybrid rootfs is about 640 KiB larger than the stock WR rootfs." >&2
		echo "  Build a smaller rootfs, or shrink rootfs_data after checking its data," >&2
		echo "  or flash on a unit with more free PEBs." >&2
		return 1
	fi

	echo "UBI space: OK"
	return 0
}

flash_volume() {
	name=$1 file=$2 type=$3
	if [ "$DRY" = 1 ]; then
		echo "dry-run: flash $name ($type, $(stat -c %s "$file") bytes)"
		return 0
	fi
	if id=$(volid "$name"); then
		ubirmvol /dev/ubi0 -N "$name" || die "cannot remove $name"
	else
		# Fixed IDs from linux_nonubifs.ubinize, used for a slot whose
		# volumes were never created.
		case "$name" in
			bootfs1) id=3 ;;
			rootfs1) id=4 ;;
			bootfs2) id=5 ;;
			rootfs2) id=6 ;;
			*) die "UBI volume $name not found" ;;
		esac
	fi
	size=$(stat -c %s "$file")
	echo "flashing $name (volume id $id, $size bytes, $type)"
	ubimkvol /dev/ubi0 -N "$name" -n "$id" -s "$size" -t "$type" ||
		die "cannot create $name (not enough free UBI space?)"
	[ -e "/dev/ubi0_$id" ] || die "volume $name did not get id $id"
	ubiupdatevol "/dev/ubi0_$id" "$file" || die "cannot write $name"
}

echo
echo "image:   $IMG"
echo "bootfs:  $bootfs_size bytes -> bootfs$inactive"
echo "rootfs:  $rootfs_size bytes -> rootfs$inactive"
echo "config:  $([ "$KEEP" = 1 ] && echo keep || echo "reset (rootfs_data)")"
echo "boot:    $([ "$ONCE" = 1 ] && echo once || echo commit)"
echo

space_ok=1
ubi_space_check || space_ok=0
echo

if [ "$DRY" = 1 ]; then
	if [ "$space_ok" = 1 ]; then
		echo "dry-run: no changes made"
		exit 0
	fi
	echo "dry-run: the image would not fit; no changes made" >&2
	exit 1
fi

[ "$space_ok" = 1 ] || die "not enough UBI space; nothing was written"

if [ "$YES" != 1 ]; then
	printf 'Type YES to flash slot %s: ' "$inactive"
	read -r answer
	[ "$answer" = YES ] || { echo "aborted"; exit 1; }
fi

flash_volume "bootfs$inactive" "$WORK/bootfs.bin" static
flash_volume "rootfs$inactive" "$WORK/nand_squashfs.bin" dynamic

if [ "$ONCE" = 1 ]; then
	active=$(( 3 - inactive ))
	case "$inactive" in
		1) state=6 ;; # BOOT_SET_PART1_IMAGE_ONCE
		2) state=8 ;; # BOOT_SET_PART2_IMAGE_ONCE
	esac
	# The running slot is the safe fallback; commit it so a reboot after the
	# one-shot returns to it, then the next flash swaps the roles.
	echo "committing the safe slot $active"
	bcm_bootstate "+$active" ||
		die "safe-slot commit failed; the old slot is unchanged"
	echo "arming a one-shot boot of slot $inactive"
	bcm_bootstate "$state" ||
		die "one-shot setup failed; the safe slot $active is committed"
else
	echo "committing slot $inactive"
	bcm_bootstate "+$inactive" || die "commit failed; the old slot is still committed"
	case "$inactive" in
		1) bcm_bootstate 5 || die "boot partition selection failed; the old slot is still selected" ;;
		2) bcm_bootstate 7 || die "boot partition selection failed; the old slot is still selected" ;;
	esac
fi

if [ "$KEEP" != 1 ]; then
	if awk '$2 == "/overlay" && $3 == "ubifs" { f = 1 } END { exit !f }' /proc/mounts; then
		echo "resetting the overlay"
		jffs2reset -y || echo "warning: jffs2reset failed; the settings were not reset" >&2
	elif data_id=$(volid rootfs_data) &&
		! grep -Eq "^(/dev/ubi0_$data_id|ubi0_$data_id|ubi0?:rootfs_data) " /proc/mounts; then
		echo "emptying rootfs_data (volume $data_id)"
		ubiupdatevol "/dev/ubi0_$data_id" -t ||
			echo "warning: emptying rootfs_data failed; the settings were not reset" >&2
	else
		echo "warning: rootfs_data not found or in use; the settings were not reset" >&2
	fi
fi

sync
echo "rebooting"
reboot
