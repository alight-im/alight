#!/usr/bin/env python3
"""Add memory reservations to a flattened device tree.

    reserve.py <source.dtb> <destination.dtb> <base>,<size>...

Each `<base>,<size>` (hexadecimal) joins the tree's memory reservation block,
the list a boot loader keeps out of the memory it places things in and
reports as reserved. The structure and strings blocks are carried over
unchanged.
"""
import struct
import sys


def main():
    if len(sys.argv) < 4:
        sys.exit(__doc__)
    tree = open(sys.argv[1], "rb").read()
    (magic, _total, off_struct, off_strings, off_rsv, version, last, cpu,
     size_strings, size_struct) = struct.unpack(">10I", tree[:40])
    if magic != 0xD00DFEED or version < 17:
        sys.exit("reserve.py: not a flattened device tree of version 17")
    reserved, at = [], off_rsv
    while True:
        base, size = struct.unpack(">QQ", tree[at:at + 16])
        at += 16
        if base == 0 and size == 0:
            break
        reserved.append((base, size))
    for argument in sys.argv[3:]:
        base, size = (int(part, 16) for part in argument.split(","))
        reserved.append((base, size))
    block = b"".join(struct.pack(">QQ", b, s) for b, s in reserved) + bytes(16)
    structure = tree[off_struct:off_struct + size_struct]
    strings = tree[off_strings:off_strings + size_strings]
    off_rsv = 40
    off_struct = off_rsv + len(block)
    off_strings = off_struct + len(structure)
    total = off_strings + len(strings)
    header = struct.pack(">10I", magic, total, off_struct, off_strings, off_rsv, version, last,
                         cpu, size_strings, size_struct)
    open(sys.argv[2], "wb").write(header + block + structure + strings)


main()
