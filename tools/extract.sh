#!/usr/bin/env bash
# Unpacks a Cudy BCM6764 sysupgrade zip (or .bin) into <outdir>:
#   <name>.bin, trailer.bin, pkgtb.dts (data blobs stripped), loader.bin,
#   uboot/{atf,uboot,fdt_96764SV1}, bootfs/{kernel,fdt_96764SV1}, Image,
#   kernel.dts, rootfs/
# Usage: tools/extract.sh <firmware.zip|firmware.bin> <outdir>
set -euo pipefail

src=$(realpath "$1") out=$2
tools=$(dirname "$(realpath "$0")")
mkdir -p "$out"
cd "$out"

if [[ $src == *.zip ]]; then
  unzip -oqj "$src" '*.bin' -d .
  bin=$(ls -1 ./*.bin | grep -v -e trailer -e loader | head -1)
else
  cp "$src" .
  bin=./$(basename "$src")
fi

fit_size=$(python3 -I -c 'import sys,struct;print(struct.unpack(">I",open(sys.argv[1],"rb").read()[4:8])[0])' "$bin")
tail -c +$((fit_size + 1)) "$bin" > trailer.bin
dtc -I dtb -O dts "$bin" 2>/dev/null | grep -v 'data = \[' > pkgtb.dts

declare -A part=([0]=loader.bin [1]=uboot.fit [2]=bootfs.fit [3]=rootfs.squashfs)
for i in 0 1 2 3; do
  dumpimage -T flat_dt -p "$i" -o "${part[$i]}" "$bin" >/dev/null
done
python3 -I "$tools/fitx.py" uboot.fit uboot >/dev/null
python3 -I "$tools/fitx.py" bootfs.fit bootfs >/dev/null
rm -f uboot.fit bootfs.fit

python3 -I -c 'import lzma,sys;open(sys.argv[2],"wb").write(lzma.LZMADecompressor(lzma.FORMAT_ALONE).decompress(open(sys.argv[1],"rb").read()))' bootfs/kernel Image
dtc -I dtb -O dts -s -o kernel.dts bootfs/fdt_96764SV1 2>/dev/null

rm -rf rootfs
# Device nodes need CAP_MKNOD; unsquashfs exits 2 without it. Nothing but
# device nodes may be missing then.
unsquashfs -q -ignore-errors -d rootfs rootfs.squashfs >/dev/null 2>&1 || [ $? -eq 2 ]
missing=$(LC_ALL=C comm -23 \
  <(unsquashfs -l rootfs.squashfs | sed -n 's#^squashfs-root##p' | grep -v '^$' | LC_ALL=C sort) \
  <(cd rootfs && find . -mindepth 1 | sed 's#^\.##' | LC_ALL=C sort))
devices=$(unsquashfs -lls rootfs.squashfs | awk '/^[bc]/ { sub(/^.* squashfs-root/, ""); print }' |
  LC_ALL=C sort)
extra=$(LC_ALL=C comm -23 <(printf '%s\n' "$missing" | grep -v '^$') <(printf '%s\n' "$devices"))
[ -z "$extra" ] || { echo "error: not unpacked: $extra" >&2; exit 1; }
[ -z "$missing" ] || echo "device nodes not unpacked (the build adds them): $missing"
rm -f rootfs.squashfs
echo "extracted $(basename "$bin") -> $out"
