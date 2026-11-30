#!/usr/bin/env python3
"""Converts the vendor Lua 5.1 bytecode (32-bit ARM, OpenWrt LNUM integers)
into the 64-bit form, so the host luac5.1 can list it:

    tools/luabc64.py page.lua /tmp/page64.luac && luac5.1 -p -l /tmp/page64.luac
"""
import struct, sys
d = open(sys.argv[1], 'rb').read(); o = bytearray(); p = 0
def take(n):
    global p; b = d[p:p+n]; p += n; return b
def i32(): return struct.unpack('<i', take(4))[0]
def string():
    n = struct.unpack('<I', take(4))[0]
    o.extend(struct.pack('<Q', n)); o.extend(take(n))
def func():
    string(); o.extend(take(8)); o.extend(take(4))          # source, lines, nups/params/vararg/stack
    n = i32(); o.extend(struct.pack('<i', n)); o.extend(take(4*n))
    n = i32(); o.extend(struct.pack('<i', n))
    for _ in range(n):
        t = take(1); o.extend(t)
        if t == b'\x01': o.extend(take(1))
        elif t == b'\x03': o.extend(take(8))
        elif t == b'\x04': string()
        elif t != b'\x00':
            v = struct.unpack('<i', take(4))[0]
            o[-1:] = b'\x03'; o.extend(struct.pack('<d', float(v)))
    n = i32(); o.extend(struct.pack('<i', n))
    for _ in range(n): func()
    n = i32(); o.extend(struct.pack('<i', n)); o.extend(take(4*n))
    n = i32(); o.extend(struct.pack('<i', n))
    for _ in range(n): string(); o.extend(take(8))
    n = i32(); o.extend(struct.pack('<i', n))
    for _ in range(n): string()
h = bytearray(take(12)); assert h[:5] == b'\x1bLua\x51' and h[8] == 4, h
h[8] = 8; h[11] = 0; o.extend(h); func()
open(sys.argv[2], 'wb').write(o)
