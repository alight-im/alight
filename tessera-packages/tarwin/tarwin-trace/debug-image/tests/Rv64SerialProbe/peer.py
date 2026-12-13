#!/usr/bin/env python3
# The host debugger of the rv64 debug serial probe: one remote-protocol
# client at the other end of QEMU's serial server. It connects to the
# serial line's forwarded port, lets firmware boot noise pass, negotiates
# features, reads the register file back exactly as the probe seeded it,
# replaces it and reads the replacement back, reads and writes exact memory
# both ways in hexadecimal and binary form, requires exact memory-search
# first-occurrence and not-found evidence, an exact memory checksum,
# exact breakpoint insertion, refusal and removal dispatch evidence and
# exact thread-inventory, selection, halt-reason and per-thread register
# evidence and exact monitor-console and per-processor attribute
# evidence and exact chunked query-transfer, memory-map,
# region-info and JSON inventory evidence, requires an exact refusal of an out-of-range read and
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

# Feature negotiation is one exact reply: the machine's whole capability
# set is deterministic composition evidence.
require(session.command(b"qSupported") == b'PacketSize=1000;swbreak+;hwbreak+;binary-upload+;MultiMemRead+;jMultiBreakpoint+;QThreadSuffixSupported+;QListThreadsInStopReply+;vContSupported+;qXfer:memory-map:read+;qXfer:threads:read+;qXfer:osdata:read+;jThreadsInfo+',
        "the feature negotiation reply was not the exact capability set")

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

# Thread inventory, selection, liveness and per-thread register evidence.
# The machine model is four processors, each with its own register window
# seeded per thread; thread one's window is the file the whole-file
# operations above already proved. The peer models every window itself,
# so a byte attributed to the wrong processor anywhere between the wire
# and the machine model fails the run.
def register_seed(thread, index):
    return (index * 29 + 3 + (thread - 1) * 53) & 0xFF

registers = {}
for thread in range(1, 5):
    registers[thread] = bytearray(register_seed(thread, i) for i in range(register_count))
# The whole-file write above rewrote thread one's window.
registers[1] = bytearray(replacement)

# The thread inventory is exactly the machine's four processors in order,
# ending after the fourth and restarting exactly on a new query.
require(session.command(b"qfThreadInfo") == b"m1,2,3,4",
        "the first thread inventory page is not the exact processor list")
require(session.command(b"qsThreadInfo") == b"l",
        "the thread inventory did not end after the fourth processor")
require(session.command(b"qfThreadInfo") == b"m1,2,3,4",
        "the thread inventory did not restart exactly")

# The current thread is the processor that stopped the machine; liveness
# answers exactly inside the processor inventory.
require(session.command(b"qC") == b"QC1",
        "the current thread is not the stopping processor")
for thread in range(1, 5):
    require(session.command(b"T%x" % thread) == b"OK",
            "a processor of the machine was reported not alive")
for dead in (0, 5):
    require(session.command(b"T%x" % dead).startswith(b"E"),
            "a thread outside the machine was not refused")

# Register selection is exact dispatch evidence: Hg names the processor
# later whole-file and single-register operations act on, zero leaves the
# selection unchanged and anything outside the machine is refused. These
# packets run before thread-suffix negotiation because the negotiated
# form deliberately refuses the unsuffixed spellings.
require(session.command(b"Hg2") == b"OK", "selecting the second processor was refused")
reply = session.command(b"g")
require(hexbytes(reply) == bytes(registers[2]),
        "the selected processor's register file is not its exact seed")
require(session.command(b"Hg0") == b"OK", "the any-thread selection was refused")
reply = session.command(b"g")
require(hexbytes(reply) == bytes(registers[2]),
        "the any-thread selection did not leave the selection unchanged")
require(session.command(b"Hg5").startswith(b"E"),
        "selecting a processor outside the machine was not refused")
require(session.command(b"Hg1") == b"OK", "selecting the first processor back was refused")
reply = session.command(b"g")
require(hexbytes(reply) == bytes(registers[1]),
        "the first processor's register file does not hold its written bytes")

# Without a suffix a single-register packet acts on the selected
# processor; a register outside the described sixteen has no
# single-register form.
reply = session.command(b"p1")
require(hexbytes(reply) == bytes(registers[1][8:16]),
        "a selected-processor register read does not match the model")
require(session.command(b"p10") == b"",
        "a register with no description was not answered as unsupported")
register_write = bytes((i * 13 + 41) & 0xFF for i in range(8))
require(session.command(b"P3=" + register_write.hex().encode("ascii")) == b"OK",
        "a selected-processor register write was refused")
registers[1][24:32] = register_write
reply = session.command(b"p3")
require(hexbytes(reply) == register_write,
        "the selected-processor register write did not read back exactly")
reply = session.command(b"p1")
require(hexbytes(reply) == bytes(registers[1][8:16]),
        "a selected-processor write changed a register beside it")

# The halt-reason query is exact stop evidence: the trap signal, the
# negotiated processor list, every processor's execution point and the
# stopping processor, in the protocol's own field order.
require(session.command(b"QListThreadsInStopReply") == b"OK",
        "stop-reply thread-list negotiation was refused")
require(session.command(b"?") ==
        b"T05threads:1,2,3,4;thread-pcs:1000,2000,3000,4000;thread:1;",
        "the halt-reason reply is not the exact machine stop evidence")

# Negotiated explicit-thread evidence: the suffix form exists only
# because the composition carries per-thread register access in both
# directions, and once negotiated the unsuffixed spellings are exact
# refusals rather than silent selected-thread operations.
require(session.command(b"QThreadSuffixSupported") == b"OK",
        "thread-suffix negotiation was refused")
reply = session.command(b"p0;thread:3;")
require(hexbytes(reply) == bytes(registers[3][0:8]),
        "an explicit-thread register read does not match the model")
explicit_write = bytes((i * 23 + 9) & 0xFF for i in range(8))
require(session.command(b"P2=" + explicit_write.hex().encode("ascii") + b";thread:4;") == b"OK",
        "an explicit-thread register write was refused")
registers[4][16:24] = explicit_write
reply = session.command(b"p2;thread:4;")
require(hexbytes(reply) == explicit_write,
        "the explicit-thread register write did not read back exactly")
reply = session.command(b"p2;thread:3;")
require(hexbytes(reply) == bytes(registers[3][16:24]),
        "an explicit-thread write changed another processor's window")
reply = session.command(b"g;thread:4;")
require(hexbytes(reply) == bytes(registers[4]),
        "an explicit-thread register file read does not match the model")
thread_file_write = bytes((i * 17 + 5) & 0xFF for i in range(register_count))
require(session.command(b"G" + thread_file_write.hex().encode("ascii") + b";thread:3;") == b"OK",
        "an explicit-thread register file write was refused")
registers[3] = bytearray(thread_file_write)
reply = session.command(b"g;thread:3;")
require(hexbytes(reply) == bytes(registers[3]),
        "the explicit-thread register file write did not read back exactly")
# Malformed, unterminated and out-of-inventory suffixes are exact
# refusals, as is the unsuffixed spelling the negotiation replaced.
require(session.command(b"p0;thread:5;").startswith(b"E"),
        "a register read of a thread outside the machine was not refused")
require(session.command(b"p0;thread:1").startswith(b"E"),
        "an unterminated thread suffix was not refused")
require(session.command(b"p0;thread:0;").startswith(b"E"),
        "a zero thread suffix was not refused")
require(session.command(b"p1").startswith(b"E"),
        "an unsuffixed register read was not refused after negotiation")

# The monitor console is exact read-only stop evidence over the wire:
# every fixed verb's output is the hex-encoded ASCII the composition
# evidence determines, an unknown verb is reported in output and a
# damaged command encoding is packet damage rather than an unknown verb.
def monitor(verb):
    return session.command(b"qRcmd," + verb.encode("ascii").hex().encode("ascii"))

def ascii_of_hex(payload):
    try:
        return bytes.fromhex(payload.decode("ascii")).decode("ascii")
    except (ValueError, UnicodeDecodeError):
        print("peer: a reply that should be hex-encoded ASCII is not", file=sys.stderr)
        sys.exit(1)

require(ascii_of_hex(monitor("help")) == "commands:help,version,threads,stopcause\n",
        "the monitor help line is not the exact console inventory")
require(ascii_of_hex(monitor("version")) == "tarwin-debug-image 26.11.1\n",
        "the monitor version line is not the exact image identity")
require(ascii_of_hex(monitor("threads")) == "processors:4;selected:1;state:stopped\n",
        "the monitor threads line is not the exact machine state")
require(ascii_of_hex(monitor("stopcause")) == "cause:trap;thread:1;\n",
        "the monitor stop-cause line is not the exact stop evidence")
require(ascii_of_hex(monitor("restart")) == "unknown command\n",
        "an unknown monitor command was not reported in output")
require(session.command(b"qRcmd,abc").startswith(b"E"),
        "an odd-length monitor command encoding was not refused")
require(session.command(b"qRcmd,zz").startswith(b"E"),
        "a monitor command encoding with non-hexadecimal digits was not refused")

# Per-processor attributes are exact stop evidence: each processor's
# printable information names its identity and the machine's stop cause,
# and anything outside the inventory is refused.
for thread in range(1, 5):
    reply = session.command(b"qThreadExtraInfo,%x" % thread)
    require(ascii_of_hex(reply) == "processor %d stopped: debug halt" % thread,
            "a processor's attribute string is not the exact stop evidence")
for dead in (0, 5):
    require(session.command(b"qThreadExtraInfo,%x" % dead).startswith(b"E"),
            "a thread-attribute query outside the machine was not refused")

# Query transfers are exact chunked evidence: the peer reassembles every
# document through deliberately small chunks, so continuation framing,
# offsets and final-chunk boundaries all cross the wire, and requires the
# exact canonical bytes of the machine's inventory documents.
def qxfer_read(obj, annex, chunk):
    document = bytearray()
    offset = 0
    while True:
        reply = session.command(
            b"qXfer:" + obj + b":read:" + annex + b":"
            + ("%x" % offset).encode("ascii") + b"," + ("%x" % chunk).encode("ascii"))
        require(len(reply) > 0 and reply[:1] in (b"m", b"l"),
                "a query transfer reply is neither a more nor a last chunk")
        piece = reply[1:]
        if reply[:1] == b"m":
            require(len(piece) == min(chunk, 256),
                    "a more-chunk does not carry exactly its bounded length")
        document += piece
        if reply[:1] == b"l":
            break
        offset += len(piece)
    return bytes(document)

threads_doc = ('<?xml version="1.0"?><threads>'
               '<thread id="1"/><thread id="2"/><thread id="3"/><thread id="4"/>'
               '</threads>').encode("ascii")
require(qxfer_read(b"threads", b"", 17) == threads_doc,
        "the thread-list transfer is not the exact canonical document")

types_doc = ('<?xml version="1.0"?><osdata type="types">'
             '<item><column name="Type">cpus</column>'
             '<column name="Description">Listing of all cpus/cores on the system</column>'
             '<column name="Title">CPUs</column></item></osdata>').encode("ascii")
cpus_doc = ('<?xml version="1.0"?><osdata type="cpus">'
            + ''.join('<item><column name="processor">%d</column></item>' % cpu
                      for cpu in range(4))
            + '</osdata>').encode("ascii")
# The empty annex is the discovery inventory; naming types explicitly is
# the same exact document.
require(qxfer_read(b"osdata", b"", 29) == types_doc,
        "the inventory discovery transfer is not the exact canonical document")
require(qxfer_read(b"osdata", b"types", 23) == types_doc,
        "the explicit types annex is not the exact discovery document")
require(qxfer_read(b"osdata", b"cpus", 31) == cpus_doc,
        "the processor inventory transfer is not the exact canonical document")

# The JSON thread inventory is exact decimal machine evidence over one
# packet; its closing braces cross the wire as escape pairs.
require(session.command(b"jThreadsInfo") == b'[{"tid":1},{"tid":2},{"tid":3},{"tid":4}]',
        "the JSON thread inventory is not the exact machine evidence")

# Transfer edges are exact: a read at the document end is the empty final
# chunk, and nonempty annexes, zero lengths, unknown inventories and
# malformed fields are unsupported rather than machine errors.
require(session.command(b"qXfer:threads:read::%x,10" % len(threads_doc)) == b"l",
        "a transfer at the document end is not the empty final chunk")
require(session.command(b"qXfer:threads:read:annex:0,10") == b"",
        "a thread-list transfer with a nonempty annex was not unsupported")
require(session.command(b"qXfer:threads:read::0,0") == b"",
        "a zero-length thread-list transfer was not unsupported")
require(session.command(b"qXfer:osdata:read:processes:0,10") == b"",
        "an unknown operating-system inventory was not unsupported")
require(session.command(b"qXfer:osdata:read:CPUs:0,10") == b"",
        "a capitalized inventory name was not unsupported")
require(session.command(b"qXfer:osdata:read:cpus:x,10") == b"",
        "a malformed transfer offset was not unsupported")
require(session.command(b"qXfer:osdata:read:cpus:0") == b"",
        "a transfer missing its length field was not unsupported")

# The machine's memory map is exact chunked evidence as well: one ram
# region covering exactly the flat memory window, after which the address
# space is a hole. The peer reassembles the canonical document through
# small chunks, requires the exact region-info answers inside the region
# and inside the hole beyond it, and requires the exact refusal of a
# nonempty annex.
memory_map_doc = (b'<?xml version="1.0"?><!DOCTYPE memory-map PUBLIC "+//IDN gnu.org//DTD GDB Memory Map V1.0//EN" "http://sourceware.org/gdb/gdb-memory-map.dtd"><memory-map>'
                  b'<memory type="ram" start="0x0" length="0x800"/></memory-map>')
require(qxfer_read(b"memory-map", b"", 19) == memory_map_doc,
        "the memory-map document did not reassemble exactly")
require(session.command(b"qXfer:memory-map:read:annex:0,10") == b"",
        "a memory-map transfer with a nonempty annex was not unsupported")
require(session.command(b"qMemoryRegionInfoSupported") == b"OK",
        "memory-region-info support was not acknowledged")
require(session.command(b"qMemoryRegionInfo:0") == b"start:0;size:800;permissions:rwx;",
        "the region-info answer at the window base was not exact")
require(session.command(b"qMemoryRegionInfo:400") == b"start:0;size:800;permissions:rwx;",
        "the region-info answer inside the window was not exact")
require(session.command(b"qMemoryRegionInfo:800") == b"start:800;size:fffffffffffff800;",
        "the region-info answer in the hole was not exact")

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
      "evidence, exact thread-inventory, selection, halt-reason and per-thread "
      "register evidence, exact monitor-console and per-processor attribute "
      "evidence, exact chunked query-transfer, memory-map, region-info and JSON inventory evidence, "
      "an exact out-of-range refusal, a clean detach and the machine's "
      "pass evidence over the same wire")
