#!/usr/bin/env python3
# The host debugger of the rv64 debug serial probe: one remote-protocol
# client at the other end of QEMU's serial server. It connects to the
# serial line's forwarded port, lets firmware boot noise pass, negotiates
# features, reads the register file back exactly as the probe seeded it,
# replaces it and reads the replacement back, reads and writes exact memory
# both ways in hexadecimal and binary form, requires exact memory-search
# first-occurrence and not-found evidence, an exact memory checksum
# and exact breakpoint insertion, refusal and removal dispatch
# evidence, requires an exact refusal of an out-of-range read and
# detaches. After the detach the probe's own pass evidence is the
# last bytes on the wire. Exiting nonzero means the wire byte stream was not
# exactly what the production byte pump was given.
import socket
import sys
import time

port = int(sys.argv[1])

register_count = 128
memory_bytes = 2048


def frame(payload):
    # '$', '#' and '}' cannot appear literally inside a frame: the first two
    # are frame boundaries and the third introduces the XOR-0x20 binary
    # escape. The checksum covers the transmitted bytes, escape pair
    # included, exactly as the stub's PacketReader validates it.
    wire = bytearray()
    for byte in payload:
        if byte in (0x24, 0x23, 0x7D):
            wire.append(0x7D)
            wire.append(byte ^ 0x20)
        else:
            wire.append(byte)
    return b"$" + bytes(wire) + b"#" + ("%02x" % (sum(wire) & 0xFF)).encode("ascii")


def crc32_msb(data):
    # The qCRC checksum: CRC-32 as defined by IEEE 802.3, most significant
    # bit first, initial pattern 0xffffffff and no final inversion.
    crc = 0xFFFFFFFF
    for byte in data:
        crc ^= byte << 24
        for _ in range(8):
            if crc & 0x80000000:
                crc = ((crc << 1) ^ 0x04C11DB7) & 0xFFFFFFFF
            else:
                crc = (crc << 1) & 0xFFFFFFFF
    return crc


class Session:
    def __init__(self, sock):
        self.sock = sock

    def byte(self):
        block = self.sock.recv(1)
        if not block:
            print("peer: connection closed inside a reply", file=sys.stderr)
            sys.exit(1)
        return block

    def message(self):
        """One protocol input: ('ack', None), ('nack', None) or ('packet', payload)."""
        while True:
            first = self.byte()
            if first == b"+":
                return ("ack", None)
            if first == b"-":
                return ("nack", None)
            if first == b"$":
                break
            # Anything else before a frame is line noise the protocol
            # itself discards; keep reading.
        raw = bytearray()
        payload = bytearray()
        while True:
            char = self.byte()
            if char == b"#":
                break
            raw += char
            if char == b"}":
                escaped = self.byte()
                raw += escaped
                payload.append(escaped[0] ^ 0x20)
            else:
                payload += char
        digits = self.byte() + self.byte()
        try:
            stated = int(digits, 16)
        except ValueError:
            print("peer: malformed reply checksum digits", file=sys.stderr)
            sys.exit(1)
        if stated != sum(raw) & 0xFF:
            print("peer: reply checksum does not match its bytes", file=sys.stderr)
            sys.exit(1)
        return ("packet", bytes(payload))

    def command(self, payload):
        """One command packet; the exact reply payload after the stub's acknowledgement."""
        self.sock.sendall(frame(payload))
        while True:
            kind, reply = self.message()
            if kind == "nack":
                print("peer: the stub rejected a well-formed command", file=sys.stderr)
                sys.exit(1)
            if kind == "packet":
                # RSP acknowledgements run both ways.
                self.sock.sendall(b"+")
                return reply


def require(condition, what):
    if not condition:
        print("peer: " + what, file=sys.stderr)
        sys.exit(1)


def hexbytes(payload):
    try:
        return bytes.fromhex(payload.decode("ascii"))
    except (ValueError, UnicodeDecodeError):
        print("peer: a reply that should be hexadecimal is not", file=sys.stderr)
        sys.exit(1)


# QEMU's serial server accepts the connection once the machine is up;
# retry while it boots. Bytes written before a client attaches are the
# emulator's to drop, so firmware boot noise ahead of the probe never
# reaches this peer.
deadline = time.time() + 30
while True:
    try:
        line = socket.create_connection(("127.0.0.1", port), timeout=60)
        break
    except OSError:
        if time.time() > deadline:
            print("peer: the serial server never accepted a connection", file=sys.stderr)
            sys.exit(1)
        time.sleep(0.2)
line.settimeout(60)

# Whatever noise remains ahead of the probe's session is not a reply:
# drain until the line is quiet before speaking. The probe itself emits
# nothing before the first packet start, so a quiet line is a clean one.
line.settimeout(0.5)
while True:
    try:
        noise = line.recv(4096)
        if not noise:
            print("peer: the serial line closed before the session", file=sys.stderr)
            sys.exit(1)
    except socket.timeout:
        break
line.settimeout(60)

session = Session(line)

# Feature negotiation. The answer is the stub's own; only its shape is the
# peer's business: nonempty, hexadecimal-friendly feature text rather than
# an error reply.
supported = session.command(b"qSupported")
require(len(supported) > 0 and not supported.startswith(b"E"),
        "feature negotiation was refused")

# The register file exactly as the probe seeded it.
seeded = bytes((i * 29 + 3) & 0xFF for i in range(register_count))
reply = session.command(b"g")
require(hexbytes(reply) == seeded, "the first register read does not match the seed")

# Replacing the whole file and reading it back exactly.
replacement = bytes((i * 7 + 19) & 0xFF for i in range(register_count))
require(session.command(b"G" + replacement.hex().encode("ascii")) == b"OK",
        "the register write was refused")
reply = session.command(b"g")
require(hexbytes(reply) == replacement, "the second register read does not match the write")

# Exact memory both ways: the seeded pattern, a written block read back,
# and bytes beside the write still seeded.
seeded_memory = bytes((i * 41 + 7) & 0xFF for i in range(memory_bytes))
reply = session.command(b"m0,40")
require(hexbytes(reply) == seeded_memory[:0x40], "the first memory read does not match the seed")

written = bytes((i * 3 + 1) & 0xFF for i in range(0x20))
require(session.command(b"M40,20:" + written.hex().encode("ascii")) == b"OK",
        "the memory write was refused")
reply = session.command(b"m40,20")
require(hexbytes(reply) == written, "the written memory did not read back exactly")
reply = session.command(b"m0,10")
require(hexbytes(reply) == seeded_memory[:0x10], "bytes beside the write changed")

# The peer's own model of the flat memory: the seed with every write of
# this session applied in order. Binary access, search and checksum
# evidence below is exact because the peer independently predicts the
# bytes the wire must carry, never because it trusts the wire.
memory = bytearray(seeded_memory)
memory[0x40:0x60] = written

# Binary memory access both ways. The written block carries the three
# byte values the wire has to escape ('$', '#' and '}'), a zero byte and
# every high-bit shape, so the write exercises the stub's binary
# unescaping rather than the hexadecimal text path, and the binary read
# exercises its output escape.
binary = bytes([
    0x24, 0x23, 0x7D, 0x2A, 0x00, 0xFF, 0x01, 0x80,
    0x24, 0x41, 0x23, 0x42, 0x7D, 0x43, 0x2A, 0x44,
    0x55, 0x66, 0x77, 0x88, 0x99, 0xAA, 0xBB, 0xCC,
    0x24, 0x23, 0x7D, 0x00, 0xFF, 0x10, 0x20, 0x30,
])
require(session.command(b"X100,20:" + binary) == b"OK",
        "the binary memory write was refused")
memory[0x100:0x120] = binary
reply = session.command(b"x100,20")
require(reply == binary, "the binary memory read does not match the binary write")
reply = session.command(b"m100,20")
require(hexbytes(reply) == binary,
        "the hexadecimal read of binary-written memory differs")
reply = session.command(b"m120,10")
require(hexbytes(reply) == bytes(memory[0x120:0x130]),
        "bytes beside the binary write changed")

# Memory search is exact first-occurrence evidence against the model. The
# pattern begins inside the binary-written block and carries escaped wire
# bytes, so the search also exercises binary packet unescaping on this
# path; the required answer is the model's own first occurrence wherever
# the seeded bytes place it.
pattern = bytes(memory[0x102:0x10C])
expected = bytes(memory).find(pattern)
require(expected >= 0, "the peer's own model lost the pattern it wrote")
reply = session.command(b"qSearch:memory:0;%x;" % memory_bytes + pattern)
require(reply == b"1," + ("%x" % expected).encode("ascii"),
        "memory search did not find the model's exact first occurrence")

# A pattern the model proves absent is exactly not-found. Flipping one
# byte of a present pattern with the first XOR value the model excludes
# keeps the case deterministic without trusting position luck.
absent = None
for flip in range(1, 256):
    candidate = bytes(memory[0x104:0x10C])[:-1] + bytes([memory[0x10B] ^ flip])
    if bytes(memory).find(candidate) < 0:
        absent = candidate
        break
require(absent is not None, "the peer could not construct an absent pattern")
reply = session.command(b"qSearch:memory:0;%x;" % memory_bytes + absent)
require(reply == b"0", "a memory search for absent bytes was not reported not-found")

# The memory checksum is the protocol's most-significant-bit-first CRC-32
# of exactly the modelled range, initial pattern 0xffffffff with no final
# inversion.
reply = session.command(b"qCRC:0,100")
require(reply == b"C" + ("%x" % crc32_msb(bytes(memory[:0x100]))).encode("ascii"),
        "the memory checksum does not match the model")

# Breakpoint mutation is exact dispatch evidence. The machine model accepts
# exactly one software breakpoint of kind 4 inside its flat memory, so every
# acceptance and refusal below proves the type, address and kind tuple the
# packet parser handed the composition: a valid insertion, a duplicate of
# the same tuple, the wrong type, the wrong kind, the exact removal and a
# removal with nothing present.
require(session.command(b"Z0,200,4") == b"OK",
        "a valid software breakpoint insertion was refused")
require(session.command(b"Z0,200,4").startswith(b"E"),
        "a duplicate breakpoint insertion was not refused")
require(session.command(b"Z1,200,4").startswith(b"E"),
        "a hardware breakpoint insertion was not refused by the software-only model")
require(session.command(b"Z0,200,8").startswith(b"E"),
        "a breakpoint of a kind the model does not implement was not refused")
require(session.command(b"Z0,%x,4" % memory_bytes).startswith(b"E"),
        "an out-of-range breakpoint insertion was not refused")
require(session.command(b"z0,200,4") == b"OK",
        "a present software breakpoint's removal was refused")
require(session.command(b"z0,200,4").startswith(b"E"),
        "removing an absent breakpoint was not refused")

# An out-of-range read is an exact refusal, never silent bytes.
reply = session.command(b"m%x,10" % memory_bytes)
require(reply.startswith(b"E"), "an out-of-range memory read was not refused")

# Detach resumes the machine model and ends the session with the protocol's
# own acknowledgement.
require(session.command(b"D") == b"OK", "detach was refused")

# The probe's pass evidence is the last bytes on the debugger line itself:
# once the session has exactly closed, the machine reports over the same
# wire and resets. Anything else in the tail is evidence the line carried
# bytes the session did not produce.
tail = bytearray()
while True:
    try:
        block = line.recv(4096)
    except socket.timeout:
        print("peer: the machine never reported over the closed session", file=sys.stderr)
        sys.exit(1)
    except OSError:
        print("peer: the wire broke before the machine's pass evidence arrived", file=sys.stderr)
        sys.exit(1)
    if not block:
        break
    tail += block
line.close()
if bytes(tail) != b"RV64-DEBUG-SERIAL\n":
    print("peer: the wire tail after detach is not the probe's exact pass evidence: %r"
          % bytes(tail), file=sys.stderr)
    sys.exit(1)
print("peer: exact register and memory reads and writes both ways in hexadecimal "
      "and binary form, exact memory-search, checksum and breakpoint dispatch "
      "evidence, an exact out-of-range refusal, a clean detach and the machine's "
      "pass evidence over the same wire")
