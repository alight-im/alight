#!/usr/bin/env python3
"""Small device-tree binary reader/writer for the timer probe scripts.

The probes need only whole-cell properties, string properties and removal of a
node. Keeping that narrow operation set here avoids a host dependency on the
device-tree-compiler tools, which are not installed on every build machine.
"""

import struct
import sys

MAGIC = 0xD00DFEED
BEGIN_NODE = 1
END_NODE = 2
PROP = 3
NOP = 4
END = 9


def aligned(pos, alignment=4):
    return (pos + alignment - 1) & ~(alignment - 1)


class Node:
    def __init__(self):
        self.properties = {}
        self.children = {}


class Tree:
    def __init__(self, data):
        self.data = data
        header = struct.unpack_from(">10I", data, 0)
        if header[0] != MAGIC:
            raise ValueError("not a device-tree binary")
        (
            _magic,
            self.total_size,
            self.struct_offset,
            self.strings_offset,
            self.reserved_offset,
            self.version,
            self.compatible_version,
            self.boot_cpu,
            self.strings_size,
            self.struct_size,
        ) = header
        self.strings = data[self.strings_offset:self.strings_offset + self.strings_size]
        if struct.unpack_from(">I", data, self.struct_offset)[0] != BEGIN_NODE:
            raise ValueError("missing root node")
        root_name_end = data.index(b"\0", self.struct_offset + 4)
        self.root, end = self._node(aligned(root_name_end + 1))
        if end > self.struct_offset + self.struct_size:
            raise ValueError("truncated structure block")

    def string(self, offset):
        end = self.strings.index(b"\0", offset)
        return self.strings[offset:end].decode()

    def _node(self, pos):
        node = Node()
        while True:
            token = struct.unpack_from(">I", self.data, pos)[0]
            pos += 4
            if token == NOP:
                continue
            if token == END_NODE:
                return node, pos
            if token == PROP:
                length, name_offset = struct.unpack_from(">II", self.data, pos)
                pos += 8
                value = self.data[pos:pos + length]
                pos = aligned(pos + length)
                node.properties[self.string(name_offset)] = value
                continue
            if token != BEGIN_NODE:
                raise ValueError(f"bad device-tree token {token}")
            end = self.data.index(b"\0", pos)
            name = self.data[pos:end].decode()
            pos = aligned(end + 1)
            child, pos = self._node(pos)
            node.children[name] = child

    def find(self, path):
        node = self.root
        if path in ("", "/"):
            return node
        for part in path.strip("/").split("/"):
            node = node.children[part]
        return node

    def remove(self, path):
        parts = path.strip("/").split("/")
        parent = self.root
        for part in parts[:-1]:
            parent = parent.children[part]
        del parent.children[parts[-1]]

    def write_node(self, node, name, strings, out):
        out.extend(struct.pack(">I", BEGIN_NODE))
        out.extend(name.encode() + b"\0")
        out.extend(b"\0" * ((aligned(len(out)) - len(out))))
        for prop, value in node.properties.items():
            if prop not in strings:
                strings[prop] = sum(len(item) + 1 for item in strings)
            encoded = struct.pack(">III", PROP, len(value), strings[prop]) + value
            out.extend(encoded)
            out.extend(b"\0" * ((aligned(len(out)) - len(out))))
        for child_name, child in node.children.items():
            self.write_node(child, child_name, strings, out)
        out.extend(struct.pack(">I", END_NODE))

    def serialize(self):
        strings = {}
        body = bytearray()
        self.write_node(self.root, "", strings, body)
        body.extend(struct.pack(">I", END))
        string_data = bytearray()
        offsets = {}
        for name in strings:
            offsets[name] = len(string_data)
            string_data.extend(name.encode() + b"\0")
        # Re-emit now that string offsets are known. The first pass establishes
        # insertion order; the table itself is what the header references.
        strings = dict(offsets)
        body = bytearray()
        self.write_node(self.root, "", strings, body)
        body.extend(struct.pack(">I", END))

        reserved_end = self.struct_offset
        reserved = self.data[self.reserved_offset:reserved_end]
        header_size = 40
        struct_offset = aligned(header_size + len(reserved), 8)
        strings_offset = aligned(struct_offset + len(body), 8)
        total = strings_offset + len(string_data)
        header = struct.pack(
            ">10I",
            MAGIC,
            total,
            struct_offset,
            strings_offset,
            header_size,
            self.version,
            self.compatible_version,
            self.boot_cpu,
            len(string_data),
            len(body),
        )
        output = bytearray(header + reserved)
        output.extend(b"\0" * (struct_offset - len(output)))
        output.extend(body)
        output.extend(b"\0" * (strings_offset - len(output)))
        output.extend(string_data)
        return bytes(output)


def cells(value):
    if len(value) % 4:
        raise ValueError("property is not made of 32-bit cells")
    return struct.unpack(f">{len(value) // 4}I", value)


def show(value, kind):
    if kind == "x":
        return " ".join(format(cell, "x") for cell in cells(value))
    if kind == "u":
        return str(cells(value)[0])
    if kind == "s":
        return " ".join(part.decode() for part in value.rstrip(b"\0").split(b"\0"))
    # fdtget's useful default for the probe properties is text when possible.
    if value.endswith(b"\0"):
        return show(value, "s")
    try:
        return value.decode()
    except UnicodeDecodeError:
        return show(value, "x")


def encode(values, kind):
    if kind == "s":
        return b"".join(value.encode() + b"\0" for value in values)
    return b"".join(struct.pack(">I", int(value, 16 if kind == "x" else 10)) for value in values)


def load(path):
    with open(path, "rb") as source:
        return Tree(source.read())


def save(path, tree):
    with open(path, "wb") as target:
        target.write(tree.serialize())


def main(argv):
    if len(argv) >= 5 and argv[1] == "get":
        kind = None
        index = 2
        if argv[index] == "-t":
            kind = argv[index + 1]
            index += 2
        tree = load(argv[index])
        value = tree.find(argv[index + 1]).properties[argv[index + 2]]
        print(show(value, kind))
        return 0
    if len(argv) >= 7 and argv[1] == "put" and argv[2] == "-t":
        tree = load(argv[4])
        tree.find(argv[5]).properties[argv[6]] = encode(argv[7:], argv[3])
        save(argv[4], tree)
        return 0
    if len(argv) == 4 and argv[1] == "rm":
        tree = load(argv[2])
        tree.remove(argv[3])
        save(argv[2], tree)
        return 0
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    try:
        raise SystemExit(main(sys.argv))
    except (KeyError, IndexError, ValueError, struct.error) as error:
        print(f"fdt.py: {error}", file=sys.stderr)
        raise SystemExit(1)
