#!/usr/bin/env python3
"""Replaces the kernel in a WR bootfs FIT and keeps its R82 device tree.

The FIT keeps its data external: the kernel at offset 0 and the DTB after
it, 4-byte aligned, behind the 4-byte aligned end of the header. Only
fixed-width header cells change (the kernel size and sha256, the DTB
offset), so the header layout stays the vendor's; with the WR kernel the
output is byte-identical to the input.

Usage: bootfs.py <wr-bootfs.fit> <kernel.lzma> <out.fit>
"""

import hashlib
import struct
import subprocess
import sys


def fail(message):
    raise SystemExit("bootfs: " + message)


def images(fit):
    """Returns {name: (size, offset)} from the FIT header."""
    dts = subprocess.run(["dtc", "-I", "dtb", "-O", "dts", fit],
                         capture_output=True, text=True, check=True).stdout
    found = {}
    name = None
    for line in dts.splitlines():
        line = line.strip()
        if line.endswith("{") and name is None and line[:-1].strip() in ("kernel", "fdt_96764SV1"):
            name = line[:-1].strip()
            found[name] = [None, None]
        elif name and line.startswith("data-size = <"):
            found[name][0] = int(line.split("<")[1].split(">")[0], 16)
        elif name and line.startswith("data-offset = <"):
            found[name][1] = int(line.split("<")[1].split(">")[0], 16)
            name = None
    if set(found) != {"kernel", "fdt_96764SV1"} or None in sum(found.values(), []):
        fail("%s: kernel/fdt_96764SV1 sizes and offsets not found" % fit)
    return {k: tuple(v) for k, v in found.items()}


def replace_once(buf, old, new):
    if buf.count(old) != 1:
        fail("header cell %s occurs %d times, expected 1" % (old.hex(), buf.count(old)))
    i = buf.find(old)
    buf[i:i + len(old)] = new


def main():
    if len(sys.argv) != 4:
        raise SystemExit(__doc__.strip().splitlines()[-1])
    fit_path, kernel_path, out_path = sys.argv[1:]
    src = open(fit_path, "rb").read()
    if src[:4] != b"\xd0\x0d\xfe\xed":
        fail("%s is not a FIT" % fit_path)
    total = struct.unpack(">I", src[4:8])[0]
    base = (total + 3) & ~3
    layout = images(fit_path)
    k_size, k_off = layout["kernel"]
    f_size, f_off = layout["fdt_96764SV1"]
    if k_off != 0 or f_off != (k_size + 3) & ~3:
        fail("unexpected data layout: kernel at %#x, fdt at %#x" % (k_off, f_off))

    old_kernel = src[base:base + k_size]
    fdt = src[base + f_off:base + f_off + f_size]
    kernel = open(kernel_path, "rb").read()
    if kernel[:1] not in (b"\x5d", b"\x6d"):
        fail("%s is not an LZMA kernel" % kernel_path)
    new_f_off = (len(kernel) + 3) & ~3

    header = bytearray(src[:total])
    be = lambda v: struct.pack(">I", v)
    replace_once(header, hashlib.sha256(old_kernel).digest(), hashlib.sha256(kernel).digest())
    replace_once(header, be(k_size), be(len(kernel)))
    replace_once(header, be(f_off), be(new_f_off))

    blob = bytes(header) + src[total:base] + kernel.ljust(new_f_off, b"\0") + fdt
    blob = blob.ljust((len(blob) + 3) & ~3, b"\0")
    with open(out_path, "wb") as f:
        f.write(blob)


if __name__ == "__main__":
    main()
