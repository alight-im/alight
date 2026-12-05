#!/usr/bin/env python3
"""Validate the machine device tree check-tree-main builds.

Reads the flattened tree named by the first argument strictly — header,
token stream, strings block — and prints a property listing. Exits nonzero
on any structural defect, so a malformed tree fails here rather than being
screened out by missing content later."""
import struct
import sys


def fail(message):
    print(f"check-tree.py: {message}", file=sys.stderr)
    sys.exit(1)


def main():
    if len(sys.argv) != 2:
        fail("usage: check-tree.py <dtb>")
    blob = open(sys.argv[1], "rb").read()
    if len(blob) < 40:
        fail("shorter than a header")
    (magic, total, off_struct, off_strings, off_rsv, version, _compat,
     boot_cpu, len_strings, len_struct) = struct.unpack(">10I", blob[:40])
    if magic != 0xD00DFEED:
        fail("bad magic")
    if version != 17:
        fail(f"version {version}, want 17")
    if total != len(blob):
        fail(f"totalsize {total} but the file is {len(blob)}")
    if off_struct + len_struct > total or off_strings + len_strings > total:
        fail("blocks exceed the tree")
    strings = blob[off_strings:off_strings + len_strings]

    def name(at):
        end = strings.index(b"\0", at)
        return strings[at:end].decode()

    lines = []
    depth = 0
    cursor = off_struct
    end_struct = off_struct + len_struct
    while cursor < end_struct:
        (token,) = struct.unpack(">I", blob[cursor:cursor + 4])
        cursor += 4
        if token == 1:  # begin node
            end = blob.index(b"\0", cursor)
            node = blob[cursor:end].decode()
            cursor = (end + 4) & ~3
            lines.append("  " * depth + (node or "/") + " {")
            depth += 1
        elif token == 2:
            depth -= 1
            if depth < 0:
                fail("unbalanced nodes")
        elif token == 3:
            length, nameoff = struct.unpack(">2I", blob[cursor:cursor + 8])
            cursor += 8
            if nameoff >= len_strings:
                fail("property name outside the strings block")
            value = blob[cursor:cursor + length]
            cursor = (cursor + length + 3) & ~3
            prop = name(nameoff)
            if length == 0:
                lines.append("  " * depth + prop)
            elif value.endswith(b"\0") and 32 <= value[0] < 127 \
                    and all(32 <= b < 127 or b == 0 for b in value[:-1]):
                text = value[:-1].replace(b"\0", b" ").decode()
                lines.append("  " * depth + f'{prop} = "{text}"')
            else:
                cells = " ".join(
                    hex(x) for x in struct.unpack(f">{length // 4}I", value[:length // 4 * 4]))
                lines.append("  " * depth + f"{prop} = <{cells}>")
        elif token == 4:
            continue
        elif token == 9:
            break
        else:
            fail(f"unknown token {token}")
    else:
        fail("no end token")
    if depth != 0:
        fail("unbalanced nodes")
    print("\n".join(lines))


if __name__ == "__main__":
    main()
