#!/usr/bin/env python3
"""Write the device-tree overlay the QEMU boot sets carry (section 6.3).

    overlay.py <output>

One fragment, aimed at the root of the platform's tree, adds the node
`/tarboot-overlay-test` with `compatible = "tessera,overlay-test"`. The
boot-path test kernel looks for that node in the tree it is handed: it is
there only when tarboot merged the boot set's overlay into the tree.
"""
import struct
import sys


def flattened(root):
    """root: (name, [(property, value bytes)], [children])."""
    structure = bytearray()
    strings = bytearray()
    offsets = {}

    def pad():
        while len(structure) % 4:
            structure.append(0)

    def node(name, properties, children):
        structure.extend(struct.pack(">I", 1) + name.encode() + b"\0")
        pad()
        for key, value in properties:
            if key not in offsets:
                offsets[key] = len(strings)
                strings.extend(key.encode() + b"\0")
            structure.extend(struct.pack(">III", 3, len(value), offsets[key]) + value)
            pad()
        for child in children:
            node(*child)
        structure.extend(struct.pack(">I", 2))

    node(*root)
    structure.extend(struct.pack(">I", 9))
    structure_at = 40 + 16
    strings_at = structure_at + len(structure)
    header = struct.pack(
        ">10I", 0xD00DFEED, strings_at + len(strings), structure_at, strings_at, 40, 17, 16, 0,
        len(strings), len(structure))
    return header + bytes(16) + bytes(structure) + bytes(strings)


overlay = flattened(
    ("", [], [
        ("fragment@0", [("target-path", b"/\0")], [
            ("__overlay__", [], [
                ("tarboot-overlay-test", [("compatible", b"tessera,overlay-test\0")], []),
            ]),
        ]),
    ]))
with open(sys.argv[1], "wb") as output:
    output.write(overlay)
