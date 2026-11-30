#!/usr/bin/env bash
# Guided installer: turns a stock Cudy WR3600E V1.0 (R82) into this
# AP3600-style access point, or puts the stock firmware back.
#
# The install build is the public image: no SSH key, SSH off. The wizard
# downloads Cudy's pinned firmware once, builds the image locally, opens a
# temporary root shell on the stock WR (the web UI login plus
# tools/enable-root.py), copies the image and tools/flash-custom.sh to the
# unit, checks the UBI space, writes the inactive slot, commits and selects
# it, reboots and waits for the new web UI.
#
# Revert needs SSH on the running AP image (web UI: System -> SSH, add the
# public key and switch SSH on). It flashes Cudy's stock WR3600E image to
# the inactive slot without --keep-config, so the settings overlay is reset
# and the stock firmware starts with its first-boot defaults.
#
# Usage: ./install.sh [options]
#   --host <ip>        router address (default: prompt, 192.168.10.1)
#   --key <file>       SSH key for the temporary root shell
#                      (default: generated as build/install-key)
#   --user <name>      web UI user (default: admin)
#   --password-stdin   read the web UI password from stdin (non-interactive)
#   --cookie <value>   use an existing LuCI sysauth cookie instead
#   --image <file>     flash this image instead of building one
#   --yes              skip the FLASH / REVERT confirmation
#   --dry-run          prepare, log in, copy and run the on-device dry-run
#   --revert           restore the stock WR3600E firmware (settings reset)
#   --force            continue on an unverified hardware revision
#   -h, --help         this text
#
# Run ./env-setup.sh once first; the build tools must be installed.
set -euo pipefail

start_dir=$PWD
here=$(cd "$(dirname "$0")" && pwd)

die() { echo "error: $*" >&2; exit 1; }
say() { printf '%s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
step() { printf '\n== %s ==\n' "$*"; }

usage() { sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; }

HOST=
SCHEME=
PORT=
WEB_USER="admin"
PASSWORD_STDIN=0
COOKIE=
KEY=$here/build/install-key
IMAGE=
ASSUME_YES=0
DRY=0
REVERT=0
FORCE=0
KEY_INSTALLED=0
DEF_HOST=192.168.10.1
STOCK_VERSION=2.3.15-20250905-191956
STOCK_VERSION_BASE=${STOCK_VERSION%%[!0-9.]*}
WORK=$here/build/install

abspath() {
	case "$1" in
		/*) printf '%s' "$1" ;;
		*) printf '%s/%s' "$start_dir" "$1" ;;
	esac
}

# image_id <file>: the /etc/ap_build id inside a two-section FIT, or empty.
image_id() {
	local idx rootfs id=
	idx=$(dumpimage -l "$1" 2>/dev/null |
		awk '/^ Image/ { n=$3; gsub(/[()]/, "", n); if (n == "nand_squashfs") { print $2; exit } }')
	[ -n "$idx" ] || return 1
	rootfs=$(mktemp "${TMPDIR:-/tmp}/ap-image.XXXXXX") || return 1
	if dumpimage -T flat_dt -p "$idx" -o "$rootfs" "$1" >/dev/null 2>&1; then
		id=$(unsquashfs -cat "$rootfs" etc/ap_build 2>/dev/null) || id=
	fi
	rm -f "$rootfs"
	printf '%s' "$id"
}

while [ $# -gt 0 ]; do
	case "$1" in
		--host) HOST=${2:-}; shift 2 ;;
		--key) KEY=$(abspath "${2:-}"); shift 2 ;;
		--user) WEB_USER=${2:-}; shift 2 ;;
		--password-stdin) PASSWORD_STDIN=1; shift ;;
		--cookie) COOKIE=${2:-}; shift 2 ;;
		--image) IMAGE=$(abspath "${2:-}"); shift 2 ;;
		--yes) ASSUME_YES=1; shift ;;
		--dry-run) DRY=1; shift ;;
		--revert) REVERT=1; shift ;;
		--force) FORCE=1; shift ;;
		-h|--help) usage; exit 0 ;;
		*) die "unknown option: $1 (try --help)" ;;
	esac
done

[ -n "$KEY" ] || die "empty --key"
[ -n "$WEB_USER" ] || die "empty --user"
if [ "$PASSWORD_STDIN" = 1 ] && [ -n "$COOKIE" ]; then
	die "use either --password-stdin or --cookie"
fi
if [ "$PASSWORD_STDIN" = 1 ] && [ -z "$HOST" ] && [ -z "${AP_HOST:-}" ] &&
	[ "$REVERT" != 1 ]; then
	die "pass --host with --password-stdin"
fi
if [ "$REVERT" = 1 ] && [ -n "$IMAGE" ]; then
	die "--image is for installs; revert always uses Cudy's stock image"
fi
if [ "$REVERT" = 1 ] && { [ "$PASSWORD_STDIN" = 1 ] || [ -n "$COOKIE" ]; }; then
	die "--password-stdin/--cookie are for installs; revert uses SSH"
fi

for tool in ssh scp ssh-keygen curl python3 sha256sum; do
	command -v "$tool" >/dev/null 2>&1 ||
		die "$tool is not installed; run ./env-setup.sh first"
done

# Splits http://host:port and https://host:port into SCHEME, HOST and PORT.
set_target() {
	local h=$1
	SCHEME=
	PORT=
	case "$h" in
		http://*) SCHEME=http; h=${h#http://} ;;
		https://*) SCHEME=https; h=${h#https://} ;;
	esac
	h=${h%%/*}
	case "$h" in
		*:*) PORT=${h##*:}; h=${h%:*} ;;
	esac
	[ -n "$h" ] || die "empty router address"
	HOST=$h
}

prompt_host() {
	local h
	printf 'Router address [%s]: ' "$DEF_HOST"
	IFS= read -r h || true
	set_target "${h:-$DEF_HOST}"
}

# fetch_page <scheme> <host> <port> <path>: prints the page body.
fetch_page() {
	local scheme=$1 host=$2 port=$3 path=$4 url
	url="$scheme://$host"
	[ -n "$port" ] && url="$url:$port"
	url="$url$path"
	curl -k -L -sS --max-time 8 "$url" 2>/dev/null
}

version_from_page() {
	printf '%s\n' "$1" | grep -o 'FW: [^<]*' | head -n 1 | sed 's/^FW: //'
}

hw_from_page() {
	printf '%s\n' "$1" | grep -o 'HW: [^<]*' | head -n 1 | sed 's/^HW: //'
}

# stock_version_base <text>: the leading dotted version, e.g. 2.5.42.
stock_version_base() {
	printf '%s' "$1" |
		sed -n 's/.*\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\).*/\1/p'
}

# stock_version_newer <text>: true when it names firmware newer than the
# tested stock build.
stock_version_newer() {
	local base
	base=$(stock_version_base "$1")
	[ -n "$base" ] && [ "$base" != "$STOCK_VERSION_BASE" ] &&
		[ "$(printf '%s\n%s\n' "$base" "$STOCK_VERSION_BASE" |
			sort -V | tail -n 1)" = "$base" ]
}

choose_scheme() {
	local page
	[ -n "$SCHEME" ] && return 0
	if page=$(fetch_page https "$HOST" "$PORT" /cgi-bin/luci/) &&
		[ -n "$page" ] && printf '%s' "$page" | grep -q 'luci_password'; then
		SCHEME=https
		return 0
	fi
	if page=$(fetch_page http "$HOST" "$PORT" /cgi-bin/luci/) &&
		[ -n "$page" ] && printf '%s' "$page" | grep -q 'luci_password'; then
		SCHEME=http
		return 0
	fi
	die "no Cudy web UI at $HOST${PORT:+:$PORT}"
}

SSH_OPTS=(
	-o BatchMode=yes
	-o StrictHostKeyChecking=no
	-o UserKnownHostsFile=/dev/null
	-o LogLevel=ERROR
	-o ConnectTimeout=8
)

rssh() { ssh -i "$KEY" "${SSH_OPTS[@]}" "root@$HOST" "$@"; }

scp_to() {
	scp -O -i "$KEY" "${SSH_OPTS[@]}" "$@" "root@$HOST:/tmp/"
}

ensure_key() {
	if [ ! -f "$KEY" ]; then
		mkdir -p "$(dirname "$KEY")"
		ssh-keygen -q -t ed25519 -N '' -C cudy-install -f "$KEY" ||
			die "cannot create the SSH key $KEY"
		say "created the temporary install key $KEY"
	fi
	chmod 600 "$KEY" 2>/dev/null || true
	if [ ! -f "$KEY.pub" ]; then
		ssh-keygen -y -f "$KEY" >"$KEY.pub" ||
			die "cannot read the public key from $KEY"
	fi
}

ssh_ready() {
	[ -f "$KEY" ] && rssh true >/dev/null 2>&1
}

# Opens the temporary root shell on the stock firmware.
enable_root_shell() {
	local auth=(--host "$HOST" --scheme "$SCHEME" --key "$KEY"
		--user "$WEB_USER" --wait 120)
	[ -n "$PORT" ] && auth+=(--port "$PORT")
	if [ -n "$COOKIE" ]; then
		python3 -I "$here/tools/enable-root.py" "${auth[@]}" \
			--cookie "$COOKIE" --ipsec-install ||
			die "could not open the root shell with that cookie"
		return 0
	fi
	local password
	if [ "$PASSWORD_STDIN" = 1 ]; then
		IFS= read -r password || die "no password on stdin"
	else
		printf 'Web UI admin password (input hidden): '
		IFS= read -rs password || true
		printf '\n'
	fi
	[ -n "$password" ] || die "empty web UI password"
	printf '%s\n' "$password" | python3 -I "$here/tools/enable-root.py" \
		"${auth[@]}" --password-stdin --ipsec-install ||
		die "could not log in and open the root shell"
	unset password
	KEY_INSTALLED=1
}

# Removes the temporary key and dropbear this run installed on the stock
# firmware (a dry run should not leave root SSH behind).
cleanup_temporary_key() {
	[ "$KEY_INSTALLED" = 1 ] || return 0
	# shellcheck disable=SC2016  # expanded by the router's shell
	rssh 'rm -f /etc/dropbear/authorized_keys
		if [ -f /var/run/dropbear-recovery.pid ]; then
			pid=$(cat /var/run/dropbear-recovery.pid)
			rm -f /var/run/dropbear-recovery.pid
			kill "$pid" 2>/dev/null
		fi' >/dev/null 2>&1 || true
	KEY_INSTALLED=0
}

# Fails after removing a temporary key this run installed.
die_checked() { cleanup_temporary_key; die "$@"; }

# prepare_image: fetch and build the public (SSH-off) image.
prepare_image() {
	if [ -n "$IMAGE" ]; then
		[ -f "$IMAGE" ] || die "image not found: $IMAGE"
		for tool in dumpimage unsquashfs; do
			command -v "$tool" >/dev/null 2>&1 ||
				die "$tool is not installed; run ./env-setup.sh first"
		done
		local id
		id=$(image_id "$IMAGE") || id=
		[ -n "$id" ] ||
			die "$IMAGE has no /etc/ap_build; build it with image/build.sh"
		case "$id" in
			*-ssh)
				die "$IMAGE is an --ssh-key build ($id); install a public SSH-off image"
				;;
		esac
		say "image build: $id"
		return 0
	fi

	step "Downloading Cudy's pinned firmware (once)"
	"$here/tools/fetch-firmware.sh"

	step "Building the access-point image (SSH off)"
	mkdir -p "$WORK"
	local log=$WORK/build.log
	if ! "$here/image/build.sh" 2>&1 | tee "$log"; then
		die "the build failed; the log is in $log"
	fi
	IMAGE=$(sed -n 's/^built: //p' "$log" | tail -n 1)
	if [ -z "$IMAGE" ] || [ ! -f "$IMAGE" ]; then
		die "the build did not report an image; see $log"
	fi
}

# Confirms a permanent, boot-changing write.
confirm_word() { # word prompt
	[ "$ASSUME_YES" = 1 ] && return 0
	local answer
	printf '%s' "$2"
	IFS= read -r answer || true
	[ "$answer" = "$1" ] || { cleanup_temporary_key; die "aborted"; }
}

# check_stock: the hardware must be a WR3600E V1.0. Firmware newer than the
# tested build is refused; an older or unparsed revision only warns.
check_stock() {
	local page ver hw
	page=$(fetch_page "$SCHEME" "$HOST" "$PORT" /cgi-bin/luci/) ||
		die "cannot open the web UI at $SCHEME://$HOST${PORT:+:$PORT}"
	[ -n "$page" ] || die "the web UI returned an empty page"
	ver=$(version_from_page "$page")
	hw=$(hw_from_page "$page")
	say "web UI: ${ver:-unknown firmware} (${hw:-unknown hardware})"
	case "$hw" in
		*WR3600E*V1.0*|*V1.0*WR3600E*) ;;
		*)
			[ "$FORCE" = 1 ] ||
				die "not a Cudy WR3600E V1.0 (hardware: ${hw:-unknown}); use --force to continue"
			warn "hardware ${hw:-unknown} is not the tested WR3600E V1.0; continuing"
			;;
	esac
	case "$ver" in
		*mod-*)
			die "this unit already runs the AP image; use --revert to restore stock"
			;;
		*2.5.11*)
			die "this is not a stock WR3600E firmware (web UI: ${ver:-unknown})"
			;;
	esac
	if stock_version_newer "$ver"; then
		die "stock firmware ${ver:-unknown} is newer than the tested $STOCK_VERSION; this installer only works on 2.3.15 or older, because newer firmware closes the root access it uses"
	fi
	case "$ver" in
		"$STOCK_VERSION"|"$STOCK_VERSION"-*) ;;
		*)
			warn "firmware ${ver:-unknown} is not the tested $STOCK_VERSION; continuing"
			;;
	esac
}

# check_ssh_stock: confirm the same versions through the root shell.
check_ssh_stock() {
	local ver board model hw
	ver=$(rssh 'cat /etc/rom_version 2>/dev/null || true' 2>/dev/null | tr -d '\r')
	board=$(rssh 'bdinfo board 2>/dev/null || true' 2>/dev/null | tr -d '\r\n')
	model=$(rssh 'bdinfo model 2>/dev/null || true' 2>/dev/null | tr -d '\r\n')
	hw="$board $model"
	say "target: $ver (${model:-${board:-unknown hardware}})"
	case "$hw" in
		*WR3600E*V1.0*|*V1.0*WR3600E*) ;;
		*)
			[ "$FORCE" = 1 ] ||
				die_checked "not a Cudy WR3600E V1.0 (board: ${board:-unknown}, model: ${model:-unknown}); use --force to continue"
			warn "hardware ${model:-${board:-unknown}} is not the tested WR3600E V1.0; continuing"
			;;
	esac
	case "$ver" in
		*mod-*)
			die_checked "this unit already runs the AP image; use --revert to restore stock"
			;;
		*2.5.11*)
			die_checked "this is not a stock WR3600E firmware (running: ${ver:-unknown})"
			;;
	esac
	if stock_version_newer "$ver"; then
		die_checked "stock firmware ${ver:-unknown} is newer than the tested $STOCK_VERSION; this installer only works on 2.3.15 or older, because newer firmware closes the root access it uses"
	fi
	case "$ver" in
		"$STOCK_VERSION"|"$STOCK_VERSION"-*) ;;
		*)
			warn "firmware ${ver:-unknown} is not the tested $STOCK_VERSION; continuing"
			;;
	esac
}

# install_image: copy, dry-run, flash, reboot and verify.
install_image() {
	local img_name dry out rc mac slot
	img_name=$(basename "$IMAGE")
	case "$img_name" in
		*[!A-Za-z0-9._-]*) die "image name has unsupported characters: $img_name" ;;
	esac

	step "Opening a temporary root shell"
	if ssh_ready; then
		say "root SSH is already available with $KEY"
	else
		choose_scheme
		check_stock
		ensure_key
		enable_root_shell
	fi
	ssh_ready || die "the root shell did not come up"
	check_ssh_stock

	mac=$(rssh 'bdinfo mac 2>/dev/null || true' 2>/dev/null | tr -d ' \r\n')
	[ -n "$mac" ] && say "unit MAC: $mac"

	step "Copying the image and flasher to the router"
	scp_to "$IMAGE" "$here/tools/flash-custom.sh" ||
		die "cannot copy the image to the router"

	step "Checking the image and the UBI space (nothing is written)"
	dry=$(rssh "sh /tmp/flash-custom.sh --dry-run --keep-config /tmp/$img_name") ||
		die "the on-device dry run failed; nothing was written"
	printf '%s\n' "$dry"
	if [ "$DRY" = 1 ]; then
		cleanup_temporary_key
		say
		say "Dry run complete; nothing was written."
		exit 0
	fi

	say
	say "The new image goes to the inactive firmware slot; the router reboots."
	say "Do not remove power while the flash runs."
	confirm_word FLASH "Type FLASH to continue: "

	step "Flashing"
	set +e
	out=$(rssh "sh /tmp/flash-custom.sh --yes --keep-config /tmp/$img_name" 2>&1)
	rc=$?
	set -e
	printf '%s\n' "$out"
	case "$out" in
		*rebooting*|*"flashing rootfs"*)
			;;
		*) die "the flash command did not finish (ssh exit $rc); check the output above before power-cycling" ;;
	esac
	slot=$(printf '%s\n' "$out" | sed -n 's/^running slot: .* -> flashing slot \([12]\)$/\1/p' | tail -n 1)

	step "Waiting for the new access point"
	local candidates=("$HOST" "192.168.10.254")
	if ! wait_for 'mod-' 240 "${candidates[@]}"; then
		say "The new firmware did not answer at ${candidates[*]} within 4 minutes."
		say "Check your router's DHCP client list for ${mac:-the unit MAC}."
		say "Without a DHCP lease the AP answers at https://192.168.10.254/ after about a minute."
		local addr
		printf 'New AP address (empty to stop): '
		IFS= read -r addr || true
		if [ -n "$addr" ]; then
			set_target "$addr"
			choose_scheme
			wait_for 'mod-' 60 "$HOST" || die "no AP image at $HOST"
		else
			die "the image was written, but the new web UI could not be verified"
		fi
	fi

	HOST=$WEB_HOST
	SCHEME=$WEB_SCHEME
	PORT=$WEB_PORT
	say
	say "Installed: $(version_from_page "$WEB_PAGE")"
	say "Web UI:    $SCHEME://$HOST${PORT:+:$PORT}/"
	say "Slot:      ${slot:-the inactive slot}, committed and selected"
	say
	say "Next:"
	say "  1. Open the web UI and create the administrator password."
	say "  2. The factory SSIDs and Wi-Fi key are on the unit's label."
	say "  3. SSH is off. To enable it (needed for revert or updates):"
	say "     System -> SSH, add a public key and switch SSH on."
	say "     The temporary install key is $KEY; its public part is:"
	sed 's/^/       /' "$KEY.pub"
	say "     Any key you own works too; pass it to --revert with --key."
}

# stock_image: Cudy's pinned WR3600E image.
stock_image() {
	local stock=$here/vendor/firmware/WR3600E-R82-2.3.15/WR3600E-R82-2.3.15-20250905-191956-sysupgrade.bin
	if [ ! -f "$stock" ]; then
		step "Downloading Cudy's pinned stock firmware" >&2
		"$here/tools/fetch-firmware.sh" >&2
	fi
	[ -f "$stock" ] || die "stock image not found: $stock"
	printf '%s' "$stock"
}

revert_image() {
	local stock stock_name dry out rc
	[ -f "$KEY" ] || die "SSH key not found: $KEY
Enable SSH on the AP image first: web UI -> System -> SSH, add the public
key and switch SSH on. Then run this with the matching private key."
	ssh_ready ||
		die "cannot SSH to root@$HOST with $KEY
Enable SSH on the AP image first: web UI -> System -> SSH, add the public
key and switch SSH on."

	local ver
	ver=$(rssh 'cat /etc/rom_version 2>/dev/null || true' 2>/dev/null | tr -d '\r')
	case "$ver" in
		*mod-*) ;;
		*) die "this unit does not look like the AP image (version: ${ver:-unknown})" ;;
	esac
	say "running: $ver"

	stock=$(stock_image)
	stock_name=$(basename "$stock")

	step "Copying the stock image and flasher to the router"
	scp_to "$stock" "$here/tools/flash-custom.sh" ||
		die "cannot copy the stock image to the router"

	step "Checking the stock image and the UBI space (nothing is written)"
	dry=$(rssh "sh /tmp/flash-custom.sh --dry-run /tmp/$stock_name") ||
		die "the on-device dry run failed; nothing was written"
	printf '%s\n' "$dry"
	if [ "$DRY" = 1 ]; then
		say
		say "Dry run complete; nothing was written."
		exit 0
	fi

	say
	say "Revert flashes Cudy's stock WR3600E image to the inactive slot,"
	say "resets the settings overlay, commits the stock slot and reboots."
	say "The admin password, Wi-Fi settings and SSH keys are reset."
	confirm_word REVERT "Type REVERT to continue: "

	step "Flashing the stock firmware"
	set +e
	out=$(rssh "sh /tmp/flash-custom.sh --yes /tmp/$stock_name" 2>&1)
	rc=$?
	set -e
	printf '%s\n' "$out"
	case "$out" in
		*rebooting*|*"flashing rootfs"*)
			;;
		*) die "the flash command did not finish (ssh exit $rc); check the output above before power-cycling" ;;
	esac

	step "Waiting for the stock firmware"
	local candidates=("192.168.10.1" "$HOST")
	if ! wait_for '2.3.15' 240 "${candidates[@]}"; then
		local addr
		say "The stock web UI did not answer at ${candidates[*]} within 4 minutes."
		printf 'Stock router address (empty to stop): '
		IFS= read -r addr || true
		[ -n "$addr" ] || die "the stock image was written, but the web UI could not be verified"
		set_target "$addr"
		choose_scheme
		wait_for '2.3.15' 60 "$HOST" || die "no stock web UI at $HOST"
	fi
	say
	say "Reverted: $(version_from_page "$WEB_PAGE")"
	say "Web UI: $WEB_SCHEME://$WEB_HOST/ (the stock setup asks for a new admin password)"
	say "The stock router serves DHCP again; reconnect your computer to it."
}

# wait_for <pattern> <timeout> <host...>: sets WEB_SCHEME, WEB_HOST,
# WEB_PORT and WEB_PAGE for the first web UI whose login page matches.
wait_for() {
	local pattern=$1 timeout=$2
	shift 2
	local end=$((SECONDS + timeout)) host scheme page waited=0
	while [ $SECONDS -lt $end ]; do
		for host in "$@"; do
			for scheme in https http; do
				if page=$(probe_pattern "$pattern" "$scheme" "$host"); then
					WEB_SCHEME=$scheme
					WEB_HOST=$host
					WEB_PORT=
					WEB_PAGE=$page
					return 0
				fi
			done
		done
		waited=$((waited + 1))
		if [ $((waited % 6)) = 0 ]; then
			printf '  still waiting for the web UI (%ss)...\n' \
				"$((waited * 5))" >&2
		fi
		sleep 5
	done
	return 1
}

probe_pattern() { # pattern scheme host
	local pattern=$1 scheme=$2 host=$3 page
	page=$(fetch_page "$scheme" "$host" "" /cgi-bin/luci/) || return 1
	[ -n "$page" ] || return 1
	printf '%s' "$page" | grep -Fq -- "$pattern" || return 1
	printf '%s' "$page"
}

# ---- main -----------------------------------------------------------------

if [ "$REVERT" = 1 ]; then
	say "Cudy WR3600E: restore the stock firmware"
	say "========================================"
	say "This resets the AP settings and puts Cudy's stock WR3600E image back."
	if [ -z "$HOST" ]; then
		HOST=${AP_HOST:-$(sed -n 's/^[[:space:]]*AP_HOST=//p' "$here/local.env" 2>/dev/null | tail -n 1)}
	fi
	if [ -z "$HOST" ]; then
		printf 'AP address: '
		IFS= read -r HOST || true
	fi
	[ -n "$HOST" ] || die "no AP address"
	set_target "$HOST"
	revert_image
	exit 0
fi

say "Cudy WR3600E -> AP3600 access point installer"
say "=============================================="
say "This turns a stock Cudy WR3600E V1.0 into a pure Wi-Fi access point"
say "running the AP3600 2.5.11 software, with SSH off."
say
say "Requirements:"
say "  - a stock WR3600E V1.0 on firmware 2.3.15 or older (newer firmware is not supported)"
say "  - the stock web UI administrator password"
say "  - a wired connection from this computer to a LAN port"
say "  - the host tools from ./env-setup.sh"

if [ -z "$HOST" ]; then
	HOST=${AP_HOST:-}
fi
if [ -n "$HOST" ]; then
	set_target "$HOST"
else
	prompt_host
fi

step "Checking the router"
if ssh_ready; then
	say "root SSH is already available with $KEY"
	check_ssh_stock
else
	choose_scheme
	check_stock
fi

prepare_image

say
say "image: $IMAGE"
say "sha256: $(sha256sum "$IMAGE" | cut -c1-64)"

install_image
