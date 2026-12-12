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

A third upstream defect is compensated in main(): the client never clears a
tag's completion event, so a recycled tag would answer its next operation
with the previous one's completion state. The harness performs each
operation through the same upstream wire steps with that one missing state
transition restored, documented at the substitution point.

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
    p9_remove,
    p9_stat,
    p9_walk,
    p9_write,
)
from aio9p.helper import extract, extract_bytefields, mkbytefields, mkfield
from aio9p.protocol import Py9PClient, Py9PError
from aio9p.stat import Py9P2000Stat

OREAD = 0
ORDWR = 2
OTRUNC = 16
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


async def fire(client, msg):
    # Issue one operation whose correct reply is empty, without awaiting
    # that reply. The task stays pending on the uncompensated upstream
    # receive defect documented above; the mutation is proved or disproved
    # by the next non-empty reply on the same ordered stream. Scheduling the
    # task is not enough: it writes its frame only when the event loop first
    # runs it, so without this yield the proof operation behind it would
    # reach the wire first and the sequence would test nothing.
    task = asyncio.ensure_future(client.message(msg))
    await asyncio.sleep(0)
    return task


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
    assert msize == 8192, msize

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

    # A positional write beyond EOF is a sparse extension, never an implicit
    # append: positions 18 through 23 read as zero before the far bytes.
    written = await p9_write(client, fid(2), 24, b"far")
    assert written == 3, written
    sparse = b"third-party-client" + (b"\0" * 6) + b"far"
    assert (await read_fid(client, 2, 0, 64)) == sparse
    assert (await read_fid(client, 2, 18, 6)) == b"\0" * 6

    # The file is reachable by name from the root afterwards.
    qids = await p9_walk(client, fid(1), fid(3), (b"alpha",))
    assert len(qids) == 1, qids
    assert not qids[0][0] & 0x80, qids[0].hex()  # a file, not QTDIR

    # TSTAT through the unmodified upstream helper: the answer is the exact
    # object the walk qid already identified, with its mutation generation
    # in the qid version. A write through the other open fid advances that
    # version, so a client caching metadata by qid never serves stale bytes
    # as current.
    alpha_stat = await p9_stat(client, fid(3))
    assert alpha_stat.p9name == b"alpha", alpha_stat.p9name
    assert alpha_stat.p9length == len(sparse), alpha_stat.p9length
    assert not alpha_stat.p9qid[0] & 0x80, alpha_stat.p9qid.hex()
    assert alpha_stat.p9qid == qids[0], (alpha_stat.p9qid.hex(), qids[0].hex())
    written = await p9_write(client, fid(2), 27, b"+")
    assert written == 1, written
    mutated_stat = await p9_stat(client, fid(3))
    assert mutated_stat.p9qid[1:5] != alpha_stat.p9qid[1:5], (
        alpha_stat.p9qid.hex(), mutated_stat.p9qid.hex())
    assert mutated_stat.p9length == len(sparse) + 1, mutated_stat.p9length
    # Restore the exact sparse shape the rest of the scenario proves. The
    # shrink is fired without awaiting its empty reply; the exact read behind
    # it on the same ordered stream is the proof.
    truncating_tail = Py9P2000Stat(
        p9qid=b"\xff" * 13, p9length=len(sparse)).to_bytes(with_envelope=True)
    await fire(client, (c.TWSTAT, 4 + len(truncating_tail), (fid(2), truncating_tail)))
    assert (await read_fid(client, 2, 0, 64)) == sparse

    # Object operations require the open transaction: reading the walked but
    # not yet opened fid is an error, and the error costs the fid nothing.
    raised = None
    try:
        await read_fid(client, 3, 0, 1)
    except Py9PError as error:
        raised = error
    assert raised is not None, "an unopened fid accepted a read"

    # The mode granted at open is enforced on later operations: a write on
    # this read-only file fid is a protocol error, never a partial mutation.
    await open_fid(client, 3, OREAD)
    raised = None
    try:
        await p9_write(client, fid(3), 0, b"denied")
    except Py9PError as error:
        raised = error
    assert raised is not None, "a read-only fid accepted a write"
    assert (await read_fid(client, 3, 0, 64)) == sparse

    # Opening a separately walked fid with OTRUNC atomically discards the
    # file's prior bytes before any write on that fid.
    await p9_walk(client, fid(1), fid(14), ())
    await create_in(client, 14, b"trunc", 0o644, ORDWR)
    written = await p9_write(client, fid(14), 0, b"before")
    assert written == 6, written
    await p9_walk(client, fid(1), fid(15), (b"trunc",))
    await open_fid(client, 15, ORDWR | OTRUNC)
    assert (await read_fid(client, 15, 0, 64)) == b""
    written = await p9_write(client, fid(15), 0, b"z")
    assert written == 1, written
    assert (await read_fid(client, 15, 0, 64)) == b"z"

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

    # A directory that still contains entries cannot be removed: TREMOVE
    # must answer an error and the tree must survive unchanged. The failure
    # reply is non-empty, so it is awaited directly with a ceiling — a
    # successful empty reply would hit the upstream receive defect instead,
    # which the timeout turns into the harness failure it is.
    await p9_walk(client, fid(1), fid(16), (b"sub",))
    raised = None
    try:
        await asyncio.wait_for(p9_remove(client, fid(16)), 5)
    except Py9PError as error:
        raised = error
    assert raised is not None, "a nonempty directory accepted removal"
    qids = await p9_walk(client, fid(1), fid(17), (b"sub", b"inner"))
    assert len(qids) == 2, qids

    # Directory byte streams are positioned: a read beginning at the exact
    # byte boundary of the second entry continues the enumeration there.
    # The root holds alpha, trunc and sub in creation order at this point;
    # the boundary arithmetic is the upstream stat parser's own size field,
    # never the Swift implementation's layout knowledge.
    await p9_walk(client, fid(1), fid(20), ())
    await open_fid(client, 20, OREAD)
    whole = await read_fid(client, 20, 0, 4096)
    records = stat_records(whole)
    assert [entry.p9name for entry in records] == [b"alpha", b"trunc", b"sub"], [
        entry.p9name for entry in records]
    boundary = 2 + extract(whole, 0, 2)
    rest = stat_records(await read_fid(client, 20, boundary, 4096))
    assert [entry.p9name for entry in rest] == [b"trunc", b"sub"], [
        entry.p9name for entry in rest]
    # A read beginning inside an entry rather than at its boundary is not a
    # valid positioned continuation; the server refuses it rather than
    # inventing a parse. The refusal is protocol evidence, so it must be an
    # error reply — awaited with the same ceiling as the removal above.
    raised = None
    try:
        await asyncio.wait_for(read_fid(client, 20, boundary + 1, 4096), 5)
    except Py9PError as error:
        raised = error
    assert raised is not None, "a mid-entry directory read position was accepted"

    # Multi-component walk to the nested file, then remove it through the
    # exact fid. Removal is fired without awaiting its empty reply; the
    # enumeration behind it on the same ordered stream is the proof.
    qids = await p9_walk(client, fid(1), fid(7), (b"sub", b"inner"))
    assert len(qids) == 2, qids
    assert qids[0][0] & 0x80, qids[0].hex()
    assert not qids[1][0] & 0x80, qids[1].hex()
    await fire(client, (c.TREMOVE, 4, (fid(7),)))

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
    await fire(client, (c.TWSTAT, 4 + len(truncating), (fid(10), truncating)))
    assert (await read_fid(client, 10, 0, 64)) == b"12345"
    renaming = Py9P2000Stat(p9qid=b"\xff" * 13, p9name=b"gamma").to_bytes(with_envelope=True)
    await fire(client, (c.TWSTAT, 4 + len(renaming), (fid(10), renaming)))
    raised = None
    try:
        await p9_walk(client, fid(1), fid(11), (b"beta",))
    except Py9PError as error:
        raised = error
    assert raised is not None, "the old name survived a wstat rename"
    qids = await p9_walk(client, fid(1), fid(12), (b"gamma",))
    assert len(qids) == 1, qids
    await fire(client, (c.TREMOVE, 4, (fid(12),)))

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

    # The now empty directory accepts removal where the nonempty one was
    # refused above. The empty reply is fired without awaiting it; the walk
    # refusal behind it on the same ordered stream is the proof.
    await p9_walk(client, fid(1), fid(18), (b"sub",))
    await fire(client, (c.TREMOVE, 4, (fid(18),)))
    raised = None
    try:
        await p9_walk(client, fid(1), fid(19), (b"sub",))
    except Py9PError as error:
        raised = error
    assert raised is not None, "removed empty directory still resolves"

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

    # aio9p 0.3.3's error parser intends to attach the decoded error string
    # and request fields to Py9PError, but passes those keyword arguments
    # through to Exception.__init__, which rejects them before the exception
    # can exist. Decode with the same upstream byte-field codec and construct
    # the same upstream exception without forwarding the keywords, preserving
    # the intended object the package's callers catch.
    def error_parser(tmsg_type, tmsg_fields, errmsgbody):
        (errmsg,) = extract_bytefields(errmsgbody, 0, 1)
        error = Py9PError(errmsgbody)
        error.errmsg = errmsg
        error.tmsg_type = tmsg_type
        error.tmsg_fields = tmsg_fields
        return error

    client._connection._errparser = error_parser

    # aio9p 0.3.3 never clears a tag's completion event, so once a tag is
    # recycled — the pool is only 255 entries, and the fired mutations'
    # empty replies do retire whenever later traffic fills the receive
    # buffer — the next operation on that tag returns from wait()
    # immediately and pops a stale or missing result instead of its own
    # reply. The harness performs the same upstream wire operation with the
    # one missing state-machine step restored: the tag's event is cleared
    # before its frame is written, so completion exactly tracks the reply
    # of the operation the tag currently carries. Nothing else about the
    # exchange changes: same tag allocation, same frame bytes, same error
    # decoding.
    connection = client._connection

    async def message(msg):
        msgtype, msglen, fields = msg
        async with connection._semaphore:
            tag = connection._tags.pop()
            connection._event[tag].clear()
            connection._result.pop(tag, None)
            connection._transport.writelines(
                (mkfield(msglen + 7, 4), mkfield(msgtype, 1), tag) + fields)
            await connection._event[tag].wait()
            msgtype, msgbody = connection._result.pop(tag)
            connection._tags.add(tag)
            if msgtype == c.RERROR:
                raise connection._errparser(msgtype, fields, msgbody)
            return msgtype, msgbody

    client.message = message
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
