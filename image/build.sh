#!/usr/bin/env bash
# Builds the AP image: the AP3600 2.5.11 userland with its own kernel and
# modules on the WR3600E R82 device tree, with its settings on the
# rootfs_data overlay.
#
# Usage: image/build.sh [--kernel ap|wr] [--out <image>] [--work <dir>] [--ssh-key <file>]
#
# The work tree is the vendor AP rootfs, unpacked from the pinned AP
# sysupgrade image; every feature under image/features/ patches it in the
# order of FEATURES below. The result is a FIT image with the bootfs
# (kernel + DTB) and the rebuilt SquashFS rootfs, without a Cudy trailer:
# tools/flash-custom.sh writes the UBI volumes directly. Flash it with
# 'tools/flash-custom.sh --once --keep-config --slot <inactive> <image>';
# the first boot of a new build keeps only the settings on the overlay.
#
# --kernel ap (the default) puts the AP 2.5.11 kernel into the WR bootfs
# next to the WR R82 DTB, so the AP modules run on the kernel they were
# built for; --kernel wr keeps the stock WR bootfs unchanged.
#
# Without --ssh-key the image has no root key and SSH is off after boot;
# the SSH page turns it on and adds keys. --ssh-key <file> installs that
# public key for root and starts SSH at every boot, and marks the build
# with -ssh.
#
# Defaults: --out artifacts/ap-r82-<id>.bin, --work build/ap-r82-rootfs.
# <id> is the short git revision, with -dirty when image/ has uncommitted
# changes and -ssh for an --ssh-key build; /etc/ap_build records it, and
# /etc/ap_build_stamp a hash of the tree's contents, so two -dirty builds
# of one revision still count as different builds.
set -euo pipefail

die() { echo "error: $*" >&2; exit 1; }

here=$(cd "$(dirname "$0")" && pwd)
proj=$(cd "$here/.." && pwd)

# Patch order. Later features anchor on earlier output (rc.local, 99_oem,
# the LuCI tile list).
FEATURES="base luci wifi wifi-schedule lan port-vlan devices dashboard ssh system"

ap_image=$proj/vendor/firmware/AP3600-R92-2.5.11/AP3600-R92-2.5.11-20260706-091755-sysupgrade.bin
ap_kernel=$proj/vendor/firmware/AP3600-R92-2.5.11/bootfs/kernel
wr_rootfs=$proj/vendor/firmware/WR3600E-R82-2.3.15/rootfs
base=$proj/vendor/firmware/WR3600E-R82-2.3.15/WR3600E-R82-2.3.15-20250905-191956-sysupgrade.bin
kernel=ap
ssh_key=
out=
work=

while [ $# -gt 0 ]; do
	case "$1" in
		--kernel) kernel=$2; shift 2 ;;
		--out) out=$2; shift 2 ;;
		--work) work=$2; shift 2 ;;
		--ssh-key) ssh_key=$2; shift 2 ;;
		-h|--help) sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
		*) die "unknown argument: $1" ;;
	esac
done

for tool in dumpimage mkimage mksquashfs unsquashfs dtc; do
	command -v "$tool" >/dev/null || die "$tool is not installed"
done
[ -f "$ap_image" ] || die "AP sysupgrade not found: $ap_image (run tools/fetch-firmware.sh)"
[ -d "$wr_rootfs" ] || die "WR rootfs not found: $wr_rootfs (run tools/fetch-firmware.sh)"
[ -f "$base" ] || die "WR sysupgrade not found: $base"
case "$kernel" in
	ap) [ -f "$ap_kernel" ] || die "AP kernel not found: $ap_kernel (run tools/fetch-firmware.sh)" ;;
	wr) ;;
	*) die "--kernel must be ap or wr" ;;
esac
if [ -n "$ssh_key" ]; then
	[ -f "$ssh_key" ] || die "SSH key not found: $ssh_key"
	ssh_key=$(cd "$(dirname "$ssh_key")" && pwd)/$(basename "$ssh_key")
	grep -qE '^(ssh-|ecdsa-|sk-)[^ ]+ [A-Za-z0-9+/]+=* ?' "$ssh_key" ||
		die "--ssh-key needs an OpenSSH public key: $ssh_key"
	grep -q 'PRIVATE KEY' "$ssh_key" && die "--ssh-key is a private key: $ssh_key"
fi

# Only image/ feeds the work tree, so only changes there mark the build dirty.
rev=$(git -C "$proj" rev-parse --short HEAD 2>/dev/null) || rev=unknown
if [ "$rev" != unknown ] && [ -n "$(git -C "$proj" status --porcelain -- image)" ]; then
	rev=$rev-dirty
fi
[ -n "$ssh_key" ] && rev=$rev-ssh

: "${out:=$proj/artifacts/ap-r82-$rev.bin}"
: "${work:=$proj/build/ap-r82-rootfs}"

tmp=$(mktemp -d "${TMPDIR:-/tmp}/ap-build.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

fit_index() { # fit_index <fit> <image-name>
	dumpimage -l "$1" 2>/dev/null |
		awk -v want="$2" '/^ Image/ { n=$3; gsub(/[()]/, "", n); if (n == want) { print $2; exit } }'
}

fit_extract() { # fit_extract <fit> <image-name> <out>
	local idx
	idx=$(fit_index "$1" "$2")
	[ -n "$idx" ] || die "no $2 image in $1"
	dumpimage -T flat_dt -p "$idx" -o "$3" "$1" >/dev/null || die "failed to extract $2 from $1"
}

# The vendor rootfs, unpacked fresh, so nothing but the vendor's files and
# ours reaches the image. Device nodes need CAP_MKNOD to unpack; none is
# kept in the tree, and mksquashfs adds the vendor's from pseudo
# definitions.
unpack_rootfs() {
	local vendor=$tmp/vendor.squashfs rc=0
	if [ -e "$work" ]; then
		[ -z "$(ls -A "$work")" ] || [ -f "$work/etc/rc.common" ] ||
			die "--work $work is not empty and holds no rootfs"
		rm -rf "$work"
	fi
	mkdir -p "$(dirname "$work")"
	fit_extract "$ap_image" nand_squashfs "$vendor"
	unsquashfs -q -n -d "$work" "$vendor" >"$tmp/unsquashfs.log" 2>&1 || rc=$?
	[ "$rc" = 0 ] || [ "$rc" = 2 ] || die "unsquashfs failed: $(tail -n 1 "$tmp/unsquashfs.log")"
	find "$work" \( -type b -o -type c \) -delete
	unsquashfs -lln "$vendor" | awk '
		/^[bc]/ {
			mode = 0
			for (i = 2; i <= 10; i++)
				mode = mode * 2 + (substr($1, i, 1) != "-")
			split($2, owner, "/")
			major = $3
			sub(/,$/, "", major)
			path = $7
			sub(/^squashfs-root\//, "", path)
			printf "%s %s %o %s %s %s %s\n", path, substr($1, 1, 1), mode,
				owner[1], owner[2], major, $4
		}' >"$tmp/devices.pseudo"
	unsquashfs -l "$vendor" | sed -n 's#^squashfs-root##p' | grep -v '^$' |
		LC_ALL=C sort >"$tmp/vendor.list"
	sed 's#^#/#; s# .*##' "$tmp/devices.pseudo" | LC_ALL=C sort >"$tmp/devices.list"
	(cd "$work" && find . -mindepth 1 | sed 's#^\.##' | LC_ALL=C sort) >"$tmp/tree.list"
	LC_ALL=C comm -23 "$tmp/vendor.list" "$tmp/devices.list" >"$tmp/want.list"
	cmp -s "$tmp/want.list" "$tmp/tree.list" ||
		die "the unpacked rootfs differs from the vendor image: $(diff "$tmp/want.list" "$tmp/tree.list" | sed -n 2p)"
}

# The bootfs (WR R82 DTB, AP or WR kernel) and the rootfs as a two-image FIT
# that tools/flash-custom.sh writes to the inactive slot.
build_fit() { # build_fit <label>
	local label=$1 name listing src pseudo=
	label=${label//\\/\\\\}
	label=${label//\"/\\\"}

	fit_extract "$base" bootfs "$tmp/wr-bootfs.fit"
	if [ "$kernel" = ap ]; then
		python3 -I "$here/bootfs.py" "$tmp/wr-bootfs.fit" "$ap_kernel" "$tmp/bootfs.bin"
	else
		cp "$tmp/wr-bootfs.fit" "$tmp/bootfs.bin"
	fi
	[ "$(od -An -tx1 -N4 "$tmp/bootfs.bin" | tr -d ' \n')" = "d00dfeed" ] ||
		die "the bootfs is not a FIT (bad magic)"

	[ -e "$work/sbin/init" ] || die "$work does not look like an OpenWrt rootfs (no /sbin/init)"
	[ -s "$tmp/devices.pseudo" ] && pseudo="-pf $tmp/devices.pseudo"
	# shellcheck disable=SC2086
	mksquashfs "$work" "$tmp/rootfs.squashfs" $pseudo \
		-comp xz -b 262144 -all-root -noappend -no-progress -quiet
	[ "$(od -An -tx1 -N4 "$tmp/rootfs.squashfs" | tr -d ' \n')" = "68737173" ] ||
		die "the rootfs is not a SquashFS image (bad magic)"
	while read -r name _; do
		listing=$(unsquashfs -lln "$tmp/rootfs.squashfs" "$name")
		printf '%s\n' "$listing" | grep -q "^[bc].* squashfs-root/$name\$" ||
			die "the rootfs lacks the device node /$name"
	done <"$tmp/devices.pseudo"

	cat >"$tmp/image.its" <<EOF
/dts-v1/;

/ {
	description = "$label";
	#address-cells = <1>;

	images {
		bootfs {
			description = "bootfs";
			data = /incbin/("$tmp/bootfs.bin");
			type = "multi";
			arch = "arm";
			os = "linux";
			compression = "none";
			hash-1 { algo = "sha256"; };
		};

		nand_squashfs {
			description = "rootfs";
			data = /incbin/("$tmp/rootfs.squashfs");
			type = "filesystem";
			arch = "arm";
			os = "linux";
			compression = "none";
			hash-1 { algo = "sha256"; };
		};
	};

	configurations {
		default = "conf_custom";
		conf_custom {
			description = "custom bundle";
			bootfs = "bootfs";
			compatible = "flash=nand;chip=6764;rev=a0+;ip=ipv6,ipv4;ddr=ddr3,ddr4;fstype=squashfs";
		};
	};
};
EOF
	mkimage -f "$tmp/image.its" "$out" >/dev/null || die "mkimage failed"

	# Re-extract and compare, so a broken ITS cannot silently produce a
	# wrong image.
	fit_extract "$out" bootfs "$tmp/check.bin"
	cmp -s "$tmp/bootfs.bin" "$tmp/check.bin" || die "built bootfs differs from its input"
	fit_extract "$out" nand_squashfs "$tmp/check.bin"
	cmp -s "$tmp/rootfs.squashfs" "$tmp/check.bin" || die "built rootfs differs from its input"
	for src in bootfs.bin rootfs.squashfs; do
		printf '  %-7s %10d bytes  sha256 %s\n' "${src%.*}" "$(stat -c %s "$tmp/$src")" \
			"$(sha256sum "$tmp/$src" | cut -d' ' -f1)"
	done
}

mkdir -p "$(dirname "$out")"
unpack_rootfs

defaults="$work/etc/uci-defaults"
vendor_defaults=$(cd "$defaults" && ls | LC_ALL=C sort)
ours=
for feature in $FEATURES; do
	dir=$here/features/$feature
	[ -f "$dir/install.py" ] || die "missing $dir/install.py"
	AP_WR_ROOTFS=$wr_rootfs AP_SSH_KEY=$ssh_key \
		python3 -I "$dir/install.py" "$work"
	if [ -f "$dir/uci-defaults" ]; then
		install -m 0644 "$dir/uci-defaults" "$defaults/99_zz_$feature"
		ours="$ours 99_zz_$feature"
	fi
done

echo "$rev" > "$work/etc/ap_build"

# The version strings mark the image as modified; the factory region shown
# next to them is untouched.
rel=$work/etc/openwrt_release
osr=$work/usr/lib/os-release
vrev=$(sed -n "s/^DISTRIB_REVISION='\([0-9.]*\)'\$/\1/p" "$rel")
[ -n "$vrev" ] || die "no numeric DISTRIB_REVISION in /etc/openwrt_release"
grep -q "^$vrev-" "$work/etc/rom_version" ||
	die "/etc/rom_version does not start with $vrev"
sed -i "1s/\$/-mod-$rev/" "$work/etc/rom_version"
sed -i -e "s/^DISTRIB_REVISION='$vrev'\$/DISTRIB_REVISION='$vrev-mod'/" \
	-e "s/^\(DISTRIB_DESCRIPTION='.* \)$vrev'\$/\1$vrev-mod'/" "$rel"
sed -i -e "s/^BUILD_ID=\"$vrev\"\$/BUILD_ID=\"$vrev-mod\"/" \
	-e "s/^\(OPENWRT_RELEASE=\".* \)$vrev\"\$/\1$vrev-mod\"/" "$osr"
for want in "$rel:DISTRIB_REVISION='$vrev-mod'" \
	"$rel:DISTRIB_DESCRIPTION='.* $vrev-mod'" \
	"$osr:BUILD_ID=\"$vrev-mod\"" "$osr:OPENWRT_RELEASE=\".* $vrev-mod\""; do
	grep -qx "${want#*:}" "${want%%:*}" || die "version not marked: ${want#*:}"
done

# The first-boot defaults run in 'ls' order, each in its own subshell. Ours
# (99_zz_<feature>, independent of each other) run after every numbered
# vendor default (98-board, 99_oem, 99_fixwan, ...); the vendor package
# defaults named by letter (ddns, luci-*, *.defaults) run after them, as
# they do on the AP.
for name in $vendor_defaults; do
	case "$name" in
		99_zz*) die "uci-defaults: vendor $name uses our prefix" ;;
		[0-9]*)
			[ "$(printf '%s\n' "$name" 99_zz | LC_ALL=C sort | head -n 1)" = "$name" ] ||
				die "uci-defaults: vendor $name sorts after ours"
			;;
	esac
done
got=$(cd "$defaults" && ls | grep '^99_zz' | LC_ALL=C sort | tr '\n' ' ')
want=$(printf '%s\n' $ours | LC_ALL=C sort | tr '\n' ' ')
[ "$got" = "$want" ] || die "uci-defaults: found $got, expected $want"

# Names, modes, link targets and contents; no timestamps.
python3 -I - "$work" >"$work/etc/ap_build_stamp" <<'PY'
import hashlib, os, stat, sys
root = sys.argv[1]
h = hashlib.sha256()
for top, dirs, files in os.walk(root):
    dirs.sort()
    for name in sorted(dirs + files):
        path = os.path.join(top, name)
        rel = os.path.relpath(path, root)
        if rel == "etc/ap_build_stamp":
            continue
        st = os.lstat(path)
        h.update(b"%s\0%o\0" % (rel.encode(), st.st_mode))
        if stat.S_ISLNK(st.st_mode):
            h.update(os.readlink(path).encode())
        elif stat.S_ISREG(st.st_mode):
            with open(path, "rb") as f:
                h.update(hashlib.sha256(f.read()).digest())
print(h.hexdigest()[:16])
PY

build_fit "R82 AP 2.5.11 $rev, $kernel kernel"
sha256sum "$out" > "$out.sha256"

echo
echo "built: $out"
echo "work:  $work"
echo "note:  flash it with"
echo "       tools/flash-custom.sh --once --keep-config --slot <inactive> $out"
