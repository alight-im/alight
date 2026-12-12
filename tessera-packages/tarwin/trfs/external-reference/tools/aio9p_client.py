"""Third-party 9P2000 client harness.

Drives a server over the connected socket the parent process installed as
this process's standard input/output, using the pinned third-party aio9p
package for the wire protocol: connection framing, tag allocation, version
negotiation, error-reply parsing, field codecs, the stat record parser and
the walk/write/remove/clunk operation messages are all aio9p's own.

aio9p 0.3.3 is a work-in-progress implementation whose open, read and create
client helpers carry incorrect message types or reply parsing (its upstream
documentation lists the client side as incomplete). Where those three
operations are exercised, this harness assembles their fixed payload layout
from aio9p's own field codecs and parses replies with the same codecs; it
introduces no framing, sizing or versioning logic of its own. Every byte on
the wire is therefore either an unmodified upstream operation or a fixed
protocol layout the upstream package does not implement correctly, never a
copy of the Swift implementation being tested.

A second upstream defect shapes the scenario: the aio9p client receive loop
only scans its buffer while more than seven bytes are buffered, so a
zero-payload reply (Rclunk, Rremove, Rwstat — exactly seven bytes) is never
retired when it is the tail of the byte stream, however correct the server
was. Operations with empty replies are therefore fired without awaiting
their replies and verified through the non-empty reply of the next ordered
operation: clunking is unnecessary session hygiene here, while truncation,
rename and removal are mutations whose effects the following walk, read or
enumeration either observes or fails the harness.

Exit status zero means every operation and every assertion below completed;
any failure raises and exits nonzero with the mismatch on standard error.
Standard output is the protocol socket and must never carry a log byte.
"""

import asyncio
import socket
import sys

import aio9p.constant as c
from aio9p.dialect.client.Py9P2000 import (
    p9_attach,
    p9_walk,
    p9_write,
)
from aio9p.helper import extract, extract_bytefields, mkbytefields, mkfield
from aio9p.protocol import Py9PClient, Py9PError
from aio9p.stat import Py9P2000Stat

OREAD = 0
ORDWR = 2
DMDIR = 0x80000000
NOFID = b"\xff\xff\xff\xff"


def fid(number):
    return mkfield(number, 4)


async def open_fid(client, number, mode):
    """TOPEN assembled from aio9p's codecs: upstream's helper sends TWALK."""
    _, msgbody = await client.message((c.TOPEN, 5, (fid(number), mkfield(mode, 1))))
    return msgbody[:13], extract(msgbody, 13, 4)


async def read_fid(client, number, offset, count):
    """TREAD assembled from aio9p's codecs: upstream's helper parses the
    reply as an open reply rather than a counted byte string."""
    _, msgbody = await client.message(
        (c.TREAD, 16, (fid(number), mkfield(offset, 8), mkfield(count, 4))))
    length = extract(msgbody, 0, 4)
    return msgbody[4:4 + length]


async def create_in(client, number, name, perm, mode):
    """TCREATE assembled from aio9p's codecs: upstream's helper sends TWRITE
    with a payload length one byte larger than the fixed layout, so neither
    its type nor its size can be used."""
    namelen, namefields = mkbytefields(name)
    fields = (fid(number),) + namefields + (mkfield(perm, 4), mkfield(mode, 1))
    _, msgbody = await client.message((c.TCREATE, 9 + namelen, fields))
    return msgbody[:13], extract(msgbody, 13, 4)


def fire(client, msg):
    # Issue one operation whose correct reply is empty, without awaiting
    # that reply. The task stays pending on the uncompensated upstream
    # receive defect documented above; the mutation is proved or disproved
    # by the next non-empty reply on the same ordered stream.
    return asyncio.ensure_future(client.message(msg))


def stat_records(data):
    """Parse a base-9P directory byte stream with aio9p's own stat parser.
    Directory data carries plain stat structures, each starting at its own
    size field; the doubled envelope exists only in Rstat and Twstat."""
    entries = []
    offset = 0
    while offset < len(data):
        size = extract(data, offset, 2)
        record = Py9P2000Stat.from_bytes(data, offset)
        entries.append(record)
        offset += 2 + size
    return entries


async def scenario(client):
    msize, _ = await client.negotiate(versionstring=b"9P2000", maxsize=8192)
    assert msize <= 8192, msize

    rootqid = await p9_attach(client, fid(1), NOFID, b"tarwin", b"")
    assert len(rootqid) == 13
    assert rootqid[0] & 0x80, rootqid.hex()  # QTDIR

    # Clone the root fid, then create and write one file in the root.
    await p9_walk(client, fid(1), fid(2), ())
    await create_in(client, 2, b"alpha", 0o644, ORDWR)
    written = await p9_write(client, fid(2), 0, b"third-party")
    assert written == 11, written
    written = await p9_write(client, fid(2), 11, b"-client")
    assert written == 7, written
    assert (await read_fid(client, 2, 0, 64)) == b"third-party-client"
    assert (await read_fid(client, 2, 5, 5)) == b"-part"
    assert (await read_fid(client, 2, 18, 8)) == b""

    # The file is reachable by name from the root afterwards.
    qids = await p9_walk(client, fid(1), fid(3), (b"alpha",))
    assert len(qids) == 1, qids

    # Create a directory, then a file inside it, and enumerate the
    # directory's byte stream through aio9p's own stat parser.
    await p9_walk(client, fid(1), fid(4), ())
    await create_in(client, 4, b"sub", DMDIR | 0o755, OREAD)

    await p9_walk(client, fid(1), fid(5), (b"sub",))
    await create_in(client, 5, b"inner", 0o644, ORDWR)
    written = await p9_write(client, fid(5), 0, b"nested")
    assert written == 6, written

    await p9_walk(client, fid(1), fid(6), (b"sub",))
    await open_fid(client, 6, OREAD)
    listing = stat_records(await read_fid(client, 6, 0, 4096))
    assert [entry.p9name for entry in listing] == [b"inner"], [
        entry.p9name for entry in listing]
    assert listing[0].p9length == 6, listing[0].p9length

    # Multi-component walk to the nested file, then remove it through the
    # exact fid. Removal is fired without awaiting its empty reply; the
    # enumeration behind it on the same ordered stream is the proof.
    qids = await p9_walk(client, fid(1), fid(7), (b"sub", b"inner"))
    assert len(qids) == 2, qids
    fire(client, (c.TREMOVE, 4, (fid(7),)))

    await p9_walk(client, fid(1), fid(8), (b"sub",))
    await open_fid(client, 8, OREAD)
    assert stat_records(await read_fid(client, 8, 0, 4096)) == []

    # wstat truncation and same-directory rename through the unmodified
    # upstream helper. The qid field has no protocol don't-touch value, so
    # the serialized fixed layout carries thirteen one-bits there; every
    # other field is the upstream default don't-touch value.
    await p9_walk(client, fid(1), fid(10), ())
    await create_in(client, 10, b"beta", 0o644, ORDWR)
    written = await p9_write(client, fid(10), 0, b"12345678")
    assert written == 8, written
    truncating = Py9P2000Stat(p9qid=b"\xff" * 13, p9length=5).to_bytes(with_envelope=True)
    fire(client, (c.TWSTAT, 4 + len(truncating), (fid(10), truncating)))
    assert (await read_fid(client, 10, 0, 64)) == b"12345"
    renaming = Py9P2000Stat(p9qid=b"\xff" * 13, p9name=b"gamma").to_bytes(with_envelope=True)
    fire(client, (c.TWSTAT, 4 + len(renaming), (fid(10), renaming)))
    raised = None
    try:
        await p9_walk(client, fid(1), fid(11), (b"beta",))
    except Py9PError as error:
        raised = error
    assert raised is not None, "the old name survived a wstat rename"
    qids = await p9_walk(client, fid(1), fid(12), (b"gamma",))
    assert len(qids) == 1, qids
    fire(client, (c.TREMOVE, 4, (fid(12),)))

    # The removal behind the fire is proved exactly like the directory one:
    # the same ordered stream now refuses the name.
    raised = None
    try:
        await p9_walk(client, fid(1), fid(12), (b"gamma",))
    except Py9PError as error:
        raised = error
    assert raised is not None, "removed file still resolves"

    # Dot and dot-dot components are fid-relative namespace walks: sub, back
    # to the root, then alpha resolves in three exact qids.
    qids = await p9_walk(client, fid(1), fid(13), (b"sub", b"..", b"alpha"))
    assert len(qids) == 3, qids
    assert qids[0] != qids[1], qids

    # A failed walk is a base Rerror of exactly one string: aio9p's own
    # error parser must accept the server's shape and raise it.
    raised = None
    try:
        await p9_walk(client, fid(1), fid(9), (b"absent",))
    except Py9PError as error:
        raised = error
    assert raised is not None, "server accepted a walk to an absent name"

    # The failure cost nothing: the session keeps answering.
    qids = await p9_walk(client, fid(1), fid(9), (b"alpha",))
    assert len(qids) == 1, qids


async def main():
    # The parent installed one end of a connected socket pair as both
    # standard input and standard output. asyncio's create_connection adopts
    # the already connected socket object; no protocol byte ever touches a
    # pipe or a log stream.
    transport_socket = socket.socket(fileno=0)
    client = Py9PClient(remote={"sock": transport_socket}, maxsize=8192)
    await client.connect({"sock": transport_socket})
    try:
        await scenario(client)
    finally:
        await client.disconnect()


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except BaseException:  # noqa: BLE001 - the exit status is the verdict
        import traceback
        traceback.print_exc()
        sys.exit(1)
