#!/usr/bin/env bash
# Installs the firmware analysis tools system-wide. Run as root on Debian 12 or
# Ubuntu 24.04+.
set -euo pipefail

# Each downloaded tool is pinned to a release tag and the sha256 of its download.
# renovate: datasource=github-release-attachments depName=astral-sh/uv
UV_RELEASE=0.13.7
UV_SHA256=c5221ff41b7892bfc223543883600125f6a47fe845093e0f5bdff4f359196d83
# renovate: datasource=github-release-attachments depName=jqlang/jq versioning=regex:^jq-(?<major>\d+)\.(?<minor>\d+)\.(?<patch>\d+)$
JQ_RELEASE=jq-1.8.2
JQ_SHA256=b1c22172dd303f3be49e935aa56aa48a8b7a46e0bc838b4997d3bb451495870f
# renovate: datasource=pypi depName=ubi_reader
UBI_READER_VERSION=0.8.16
# renovate: datasource=pypi depName=jefferson
JEFFERSON_VERSION=0.4.8
PYTHON_VERSION=3.13

export DEBIAN_FRONTEND=noninteractive
apt_packages=(
  # Unpacking: Broadcom pkgtb images are FIT (DTB) containers holding UBI/UBIFS
  # and SquashFS volumes; the GPL drop is a large tar.gz.
  binwalk squashfs-tools device-tree-compiler u-boot-tools mtd-utils
  p7zip-full unzip cpio lz4 zstd lzop xz-utils pigz
  # Inspecting the 32-bit ARM / AArch64 binaries, kernel modules and blobs.
  binutils-multiarch file xxd kmod bsdextrautils ripgrep tree
  # Building and diffing out of the GPL tree.
  build-essential git diffutils patch rsync gawk bc flex bison
  libncurses-dev libssl-dev python3 python3-venv curl ca-certificates
  # The host tests: the LuCI Lua (and luac5.1 for the vendor bytecode), and
  # proot for the first-boot replay of the built rootfs.
  lua5.1 proot
)
# Running target userland (uci, ubus, nvram tools) under emulation.
# qemu-user-static is a real package up to Ubuntu 24.04, but only a virtual name
# on Ubuntu 26.04, split between qemu-user-binfmt and qemu-user-binfmt-hwe, so
# apt needs a concrete choice. qemu-user-binfmt pulls the static emulators and
# their binfmt.d registration.
qemu_packages=(qemu-user-static binfmt-support)
apt-get update
apt-get install -s qemu-user-static >/dev/null 2>&1 || qemu_packages=(qemu-user-binfmt)
apt-get install -y --no-install-recommends "${apt_packages[@]}" "${qemu_packages[@]}"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Downloads a URL to $work/<name> and checks its sha256.
fetch() {
  local url=$1 sha=$2 out="$work/${1##*/}"
  curl -fsSL --retry 3 -o "$out" "$url"
  echo "$sha  $out" | sha256sum -c --quiet -
}

fetch "https://github.com/astral-sh/uv/releases/download/$UV_RELEASE/uv-x86_64-unknown-linux-gnu.tar.gz" "$UV_SHA256"
tar -xzf "$work/uv-x86_64-unknown-linux-gnu.tar.gz" -C /usr/local/bin --strip-components=1 uv-x86_64-unknown-linux-gnu/uv

# ubireader_* extract UBI images and UBIFS volumes; jefferson extracts JFFS2.
export UV_PYTHON_INSTALL_DIR=/opt/uv/python UV_TOOL_DIR=/opt/uv/tools UV_TOOL_BIN_DIR=/usr/local/bin
uv tool install --python "$PYTHON_VERSION" "ubi_reader==$UBI_READER_VERSION"
uv tool install --python "$PYTHON_VERSION" "jefferson==$JEFFERSON_VERSION"

fetch "https://github.com/jqlang/jq/releases/download/$JQ_RELEASE/jq-linux-amd64" "$JQ_SHA256"
install -m 0755 "$work/jq-linux-amd64" /usr/local/bin/jq
