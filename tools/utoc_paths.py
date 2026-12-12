#!/usr/bin/env python3
"""List every asset path in an IoStore .utoc (its directory index).

Usage: tools/utoc_paths.py <Paks>/pakchunk0-Windows.utoc > paths.txt
Used to find the game icons in Config.MapIcons (e.g. grep icon_ paths.txt).
"""
import struct, sys
d = open(sys.argv[1], 'rb').read()
def fstr(o):
    l, = struct.unpack_from('<i', d, o); o += 4
    if l < 0: s = d[o:o - 2 * l].decode('utf-16-le').rstrip('\0'); return s, o - 2 * l
    return d[o:o + l].decode('utf-8', 'replace').rstrip('\0'), o + l
# The directory index starts with its mount point, the FString "../../../".
o = d.find(b'\x0a\x00\x00\x00../../../\x00'); assert o > 0
mount, o = fstr(o)
c, = struct.unpack_from('<I', d, o); o += 4
dirs = [struct.unpack_from('<4I', d, o + 16 * i) for i in range(c)]; o += 16 * c
c, = struct.unpack_from('<I', d, o); o += 4
files = [struct.unpack_from('<3I', d, o + 12 * i) for i in range(c)]; o += 12 * c
c, = struct.unpack_from('<I', d, o); o += 4
strs = []
for _ in range(c):
    s, o = fstr(o); strs.append(s)
N = 0xFFFFFFFF
def walk(i, path):
    while i != N:
        name, child, sib, f = dirs[i]
        p = path + ('/' + strs[name] if name != N else '')
        while f != N:
            fn, nxt, _ = files[f]; print(mount + p.lstrip('/') + '/' + strs[fn]); f = nxt
        walk(child, p); i = sib
walk(0, '')
