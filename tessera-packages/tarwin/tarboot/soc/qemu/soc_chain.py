#!/usr/bin/env python3
"""The part of a SoC boot chain that QEMU does not play.

A real chain verifies tarboot, loads the boot sets, enrolls the roots and
describes all of it in the device tree (decisions BO-051, BO-053), on a
device whose TPM was provisioned at manufacture (BO-054). QEMU's `virt`
machine only loads a kernel and a tree, so the harness does the rest:

  soc_chain.py provision <swtpm data socket> <active slot: a|b> [soc|uefi]
  soc_chain.py root <BOOT.SIG> <output DER>
  soc_chain.py revocations <year> <month> <week> <output>
  soc_chain.py tree <input dtb> <output dtb> <aarch64|rv64> <property>=<value>...

`tree` values: `flag`, `cells:<u32>,...`, `u64:<n>,...`.
"""
import base64
import json
import socket
import struct
import sys
import zlib

# ---- flattened device tree -------------------------------------------------

BEGIN, END_NODE, PROP, NOP, END = 1, 2, 3, 4, 9


class Node:
    def __init__(self, name):
        self.name, self.props, self.children = name, [], []

    def child(self, name):
        return next((c for c in self.children if c.name == name), None)

    def prop(self, name):
        return next((v for n, v in self.props if n == name), None)

    def set(self, name, value):
        self.props = [(n, v) for n, v in self.props if n != name] + [(name, value)]


def parse_tree(blob):
    magic, total, off_struct, off_strings, off_rsv, version, last, cpu, size_strings, size_struct = \
        struct.unpack(">10I", blob[:40])
    assert magic == 0xD00DFEED
    reserved, at = [], off_rsv
    while True:
        base, size = struct.unpack(">QQ", blob[at:at + 16])
        at += 16
        if base == 0 and size == 0:
            break
        reserved.append((base, size))
    strings = blob[off_strings:off_strings + size_strings]
    at, stack, root = off_struct, [], None
    while True:
        token = struct.unpack(">I", blob[at:at + 4])[0]
        at += 4
        if token == BEGIN:
            end = blob.index(b"\0", at)
            node = Node(blob[at:end].decode())
            at = (end + 4) & ~3
            if stack:
                stack[-1].children.append(node)
            else:
                root = node
            stack.append(node)
        elif token == END_NODE:
            stack.pop()
        elif token == PROP:
            length, name_at = struct.unpack(">II", blob[at:at + 8])
            at += 8
            name = strings[name_at:strings.index(b"\0", name_at)].decode()
            stack[-1].props.append((name, blob[at:at + length]))
            at = (at + length + 3) & ~3
        elif token == END:
            return root, reserved, cpu


def write_tree(root, reserved, cpu):
    strings, offsets, body = bytearray(), {}, bytearray()

    def name_offset(name):
        if name not in offsets:
            offsets[name] = len(strings)
            strings.extend(name.encode() + b"\0")
        return offsets[name]

    def pad():
        while len(body) % 4:
            body.append(0)

    def emit(node):
        body.extend(struct.pack(">I", BEGIN) + node.name.encode() + b"\0")
        pad()
        for name, value in node.props:
            body.extend(struct.pack(">III", PROP, len(value), name_offset(name)) + value)
            pad()
        for child in node.children:
            emit(child)
        body.extend(struct.pack(">I", END_NODE))

    emit(root)
    body.extend(struct.pack(">I", END))
    rsv = b"".join(struct.pack(">QQ", b, s) for b, s in reserved) + bytes(16)
    off_rsv = 40
    off_struct = off_rsv + len(rsv)
    off_strings = off_struct + len(body)
    total = off_strings + len(strings)
    header = struct.pack(">10I", 0xD00DFEED, total, off_struct, off_strings, off_rsv, 17, 16,
                         cpu, len(strings), len(body))
    return header + rsv + bytes(body) + bytes(strings)


def lift_tpm(root):
    """QEMU hangs its TPM under the platform bus; tarboot looks for platform
    devices at the root (BO-051), as SoC trees have them."""
    for bus in root.children:
        ranges = bus.prop("ranges")
        if not bus.name.startswith("platform-bus@") or ranges is None:
            continue
        for device in list(bus.children):
            compatible = device.prop("compatible") or b""
            if b"tcg,tpm-tis-mmio" not in compatible.split(b"\0"):
                continue
            # The bus has one address and one size cell and one range
            # (child, 2-cell parent, size).
            child, high, low, _ = struct.unpack(">4I", ranges[:16])
            offset, size = struct.unpack(">II", device.prop("reg")[:8])
            base = (high << 32 | low) + offset - child
            lifted = Node("tpm@%x" % base)
            lifted.set("compatible", b"tcg,tpm-tis-mmio\0")
            lifted.set("reg", struct.pack(">QQ", base, size))
            bus.children.remove(device)
            root.children.append(lifted)
            return
    sys.exit("soc_chain.py: the tree has no TPM under the platform bus")


def lift_serial(root):
    """QEMU's rv64 machine hangs its 16550 under /soc, which maps addresses
    one to one; tarboot looks for the console at the root."""
    bus = root.child("soc")
    for device in list(bus.children if bus else []):
        if b"ns16550a" in (device.prop("compatible") or b"").split(b"\0"):
            bus.children.remove(device)
            root.children.append(device)


def name_profile(root):
    """A chain names what its harts conform to. QEMU 10.1's `max` hart
    implements the privileged architecture 1.13 that RVA23S64 requires but
    its tree has no `ss1p13` name for it; the chain adds the name."""
    for hart in root.child("cpus").children:
        extensions = hart.prop("riscv,isa-extensions")
        if extensions is not None and b"ss1p13" not in extensions.split(b"\0"):
            hart.set("riscv,isa-extensions", extensions + b"ss1p13\0")


def fragment_memory(root):
    """Describe the same RAM as more than 64 contiguous banks. QEMU supplies
    one large reg entry, where real firmware inventories are shaped by the
    platform rather than by a small fixed node count."""
    def cell_count(name, default):
        value = root.prop(name)
        if value is None:
            return default
        if len(value) != 4:
            sys.exit("soc_chain.py: malformed memory cell count")
        return struct.unpack(">I", value)[0]

    address_cells, size_cells = cell_count("#address-cells", 2), cell_count("#size-cells", 1)
    if not 1 <= address_cells <= 2 or not 1 <= size_cells <= 2:
        sys.exit("soc_chain.py: unsupported memory reg cell counts")
    stride = 4 * (address_cells + size_cells)
    banks = 0
    for node in root.children:
        if node.prop("device_type") != b"memory\0":
            continue
        status = node.prop("status")
        if status is not None and status != b"okay\0":
            continue
        reg = node.prop("reg")
        if reg is None or len(reg) % stride:
            sys.exit("soc_chain.py: malformed memory reg")
        fragmented = bytearray()
        at = 0
        while at < len(reg):
            base = int.from_bytes(reg[at:at + 4 * address_cells], "big")
            at += 4 * address_cells
            size = int.from_bytes(reg[at:at + 4 * size_cells], "big")
            at += 4 * size_cells
            if size == 0:
                sys.exit("soc_chain.py: empty memory reg entry")
            piece = max(1, size // 65)
            remaining = size
            while remaining:
                length = min(piece, remaining)
                fragmented.extend(base.to_bytes(4 * address_cells, "big"))
                fragmented.extend(length.to_bytes(4 * size_cells, "big"))
                base += length
                remaining -= length
                banks += 1
        node.set("reg", bytes(fragmented))
    if banks <= 64:
        sys.exit("soc_chain.py: the memory inventory was not fragmented")


def reserved_memory(root):
    parent = root.child("reserved-memory")
    if parent is None:
        parent = Node("reserved-memory")
        parent.set("#address-cells", struct.pack(">I", 2))
        parent.set("#size-cells", struct.pack(">I", 2))
        parent.set("ranges", b"")
        root.children.append(parent)
    return parent


def tree(source, destination, arch, assignments):
    root, reserved, cpu = parse_tree(open(source, "rb").read())
    lift_tpm(root)
    fragment_memory(root)
    if arch == "rv64":
        lift_serial(root)
        name_profile(root)
    chosen = root.child("chosen")
    if chosen is None:
        chosen = Node("chosen")
        root.children.append(chosen)
    for assignment in assignments:
        name, _, value = assignment.partition("=")
        kind, _, numbers = value.partition(":")
        if name == "panic-record":
            # The memory this chain keeps across a warm reset for the
            # kernel's panic record (BO-081): a static reservation.
            base, size = (int(n, 0) for n in numbers.split(","))
            parent = reserved_memory(root)
            region = Node("panic-record@%x" % base)
            region.set("compatible", b"tarwin,panic-record\0")
            region.set("reg", struct.pack(">QQ", base, size))
            parent.children.append(region)
        elif name == "framebuffer":
            # The display this chain left configured (BO-082): a
            # `simple-framebuffer` under /chosen, its memory reserved unless
            # the kind is `unreserved`. Numbers: base, width, height, bytes
            # per line; then the format name.
            numbers, _, pixel = numbers.partition("/")
            base, width, height, stride = (int(n, 0) for n in numbers.split(","))
            size = (stride * height + 0xFFF) & ~0xFFF
            if kind != "unreserved":
                parent = reserved_memory(root)
                region = Node("framebuffer@%x" % base)
                region.set("reg", struct.pack(">QQ", base, size))
                region.set("no-map", b"")
                parent.children.append(region)
            chosen.set("#address-cells", struct.pack(">I", 2))
            chosen.set("#size-cells", struct.pack(">I", 2))
            chosen.set("ranges", b"")
            display = Node("framebuffer@%x" % base)
            display.set("compatible", b"simple-framebuffer\0")
            display.set("reg", struct.pack(">QQ", base, size))
            display.set("width", struct.pack(">I", width))
            display.set("height", struct.pack(">I", height))
            display.set("stride", struct.pack(">I", stride))
            display.set("format", pixel.encode() + b"\0")
            chosen.children.append(display)
        elif kind == "flag":
            chosen.set(name, b"")
        elif kind == "cells":
            chosen.set(name, b"".join(struct.pack(">I", int(n, 0)) for n in numbers.split(",")))
        elif kind == "u64":
            chosen.set(name, b"".join(struct.pack(">Q", int(n, 0)) for n in numbers.split(",")))
        else:
            sys.exit("soc_chain.py: unknown value kind in " + assignment)
    open(destination, "wb").write(write_tree(root, reserved, cpu))


# ---- TPM manufacture -------------------------------------------------------

PLATFORM = 0x4000000C
SLOT_INDEX, FLOOR_INDEX = 0x01505401, 0x01505402
PLATFORMCREATE, NO_DA, AUTHREAD = 1 << 30, 1 << 25, 1 << 18
WRITEALL, AUTHWRITE, PPWRITE, COUNTER = 1 << 12, 1 << 2, 1 << 0, 1 << 4
WRITE_STCLEAR = 1 << 14
PASSWORD = struct.pack(">IIHBH", 9, 0x40000009, 0, 0, 0)  # one empty password session


class TPM:
    def __init__(self, path):
        self.socket = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.socket.connect(path)

    def command(self, tag, code, body, accept=(0,)):
        self.socket.sendall(struct.pack(">HII", tag, 10 + len(body), code) + body)
        reply = b""
        while len(reply) < 10 or len(reply) < struct.unpack(">I", reply[2:6])[0]:
            chunk = self.socket.recv(4096)
            if not chunk:
                sys.exit("soc_chain.py: the TPM closed the connection")
            reply += chunk
        result = struct.unpack(">I", reply[6:10])[0]
        if result not in accept:
            sys.exit("soc_chain.py: TPM command %#x failed with %#x" % (code, result))
        return reply


def define(tpm, index, attributes, size):
    public = struct.pack(">IHIHH", index, 0x000B, attributes, 0, size)
    tpm.command(0x8002, 0x12A, struct.pack(">I", PLATFORM) + PASSWORD
                + struct.pack(">H", 0) + struct.pack(">H", len(public)) + public)


def provision(path, active, loader="soc"):
    """Define Tarwin's two NV indices. The counter is written by the platform
    hierarchy for the raw payload (`soc`), and by its own password until
    write-locked for the UEFI application (`uefi`): firmware closes the
    platform hierarchy before it starts one (decision BO-067)."""
    tpm = TPM(path)
    tpm.command(0x8001, 0x144, struct.pack(">H", 0), accept=(0, 0x100))
    define(tpm, SLOT_INDEX, PLATFORMCREATE | NO_DA | AUTHREAD | WRITEALL | AUTHWRITE, 16)
    writer = PPWRITE if loader == "soc" else AUTHWRITE | WRITE_STCLEAR
    define(tpm, FLOOR_INDEX, PLATFORMCREATE | NO_DA | AUTHREAD | COUNTER | writer, 8)
    # Revision 1 slot variable: active slot, three tries each, none confirmed.
    slot = b"TSLT" + bytes([1, 0 if active == "a" else 1, 3, 0, 3, 0, 0, 0])
    slot += struct.pack("<I", zlib.crc32(slot))
    tpm.command(0x8002, 0x137, struct.pack(">II", SLOT_INDEX, SLOT_INDEX) + PASSWORD
                + struct.pack(">H", 16) + slot + struct.pack(">H", 0))
    # A counter index reads only after its first increment.
    tpm.command(0x8002, 0x134, struct.pack(
        ">II", PLATFORM if loader == "soc" else FLOOR_INDEX, FLOOR_INDEX) + PASSWORD)
    tpm.command(0x8001, 0x145, struct.pack(">H", 0))  # orderly shutdown


def offline(path):
    tpm = TPM(path)
    tpm.command(0x8001, 0x144, struct.pack(">H", 0), accept=(0, 0x100))
    return tpm


def read_index(tpm, index, size):
    reply = tpm.command(0x8002, 0x14E, struct.pack(">II", index, index) + PASSWORD
                        + struct.pack(">HH", size, 0))
    return reply[16:16 + size]


def state(path):
    """Print the protected slot variable and the anti-rollback counter."""
    tpm = offline(path)
    slot = read_index(tpm, SLOT_INDEX, 16)
    floor = struct.unpack(">Q", read_index(tpm, FLOOR_INDEX, 8))[0]
    tpm.command(0x8001, 0x145, struct.pack(">H", 0))
    if slot[:5] != b"TSLT\x01" or struct.unpack("<I", slot[12:])[0] != zlib.crc32(slot[:12]):
        sys.exit("soc_chain.py: the slot variable is malformed")
    print("active=%s a=%d%s b=%d%s recovery=%d floor=%d%s" % (
        "AB"[slot[5]], slot[6], "+" if slot[7] else "-", slot[8], "+" if slot[9] else "-",
        slot[10], floor, " developer=1" if slot[11] else ""))


def update(path, changes):
    """Rewrite fields of the slot variable, as the running system would:
    active=a|b, a=<tries>+|- and b=<tries>+|- (+ is confirmed), recovery=0|1,
    developer=0|1 (developer mode, decision BO-077)."""
    tpm = offline(path)
    slot = bytearray(read_index(tpm, SLOT_INDEX, 16)[:12])
    for change in changes:
        name, value = change.split("=")
        if name == "active":
            slot[5] = "ab".index(value)
        elif name in ("a", "b"):
            at = 6 if name == "a" else 8
            slot[at], slot[at + 1] = int(value[:-1]), "-+".index(value[-1])
        elif name == "recovery":
            slot[10] = int(value)
        elif name == "developer":
            slot[11] = int(value)
        else:
            sys.exit("soc_chain.py: unknown slot field " + name)
    slot += struct.pack("<I", zlib.crc32(slot))
    tpm.command(0x8002, 0x137, struct.pack(">II", SLOT_INDEX, SLOT_INDEX) + PASSWORD
                + struct.pack(">H", 16) + bytes(slot) + struct.pack(">H", 0))
    tpm.command(0x8001, 0x145, struct.pack(">H", 0))


# ---- trust material --------------------------------------------------------

def root(signature, destination):
    """The DER root certificate that anchors a TSG1 envelope's chains."""
    blob = open(signature, "rb").read()
    magic, length = struct.unpack("<II", blob[:8])
    if magic != 0x31475354:
        sys.exit("soc_chain.py: not a TSG1 envelope")
    chains = json.loads(blob[8:8 + length])  # the envelope's existing wire format
    roots = {base64.b64decode(chains[key][-1]) for key in ("ed25519", "mldsa65")}
    if len(roots) != 1:
        sys.exit("soc_chain.py: the two chains do not share a root")
    open(destination, "wb").write(roots.pop())


def revocations(year, month, week, destination):
    """An empty TRV1 revocation list for a train."""
    open(destination, "wb").write(
        b"TRV1" + bytes([int(year), int(month), int(week), 0]) + bytes(12))


if __name__ == "__main__":
    command, arguments = sys.argv[1], sys.argv[2:]
    if command == "provision":
        provision(*arguments)
    elif command == "state":
        state(*arguments)
    elif command == "update":
        update(arguments[0], arguments[1:])
    elif command == "root":
        root(*arguments)
    elif command == "revocations":
        revocations(*arguments)
    elif command == "tree":
        tree(arguments[0], arguments[1], arguments[2], arguments[3:])
    else:
        sys.exit(__doc__)
