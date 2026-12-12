#!/usr/bin/env python3
# The host debugger of the rv64 debug serial probe: one remote-protocol
# client at the other end of QEMU's serial server. It connects to the
# serial line's forwarded port, lets firmware boot noise pass, negotiates
# features, reads the register file back exactly as the probe seeded it,
# replaces it and reads the replacement back, reads and writes exact memory
# both ways, requires an exact refusal of an out-of-range read and
# detaches. After the detach the probe's own pass evidence is the last
# bytes on the wire. Exiting nonzero means the wire byte stream was not
# exactly what the production byte pump was given.
import socket
import sys
import time

port = int(sys.argv[1])

register_count = 128
memory_bytes = 2048


def frame(payload):
    return b"$" + payload + b"#" + ("%02x" % (sum(payload) & 0xFF)).encode("ascii")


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
print("peer: exact register and memory reads and writes both ways, "
      "an exact out-of-range refusal, a clean detach and the machine's "
      "pass evidence over the same wire")
