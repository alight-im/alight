"""Third-party 9P2000 server harness.

Every protocol decision, frame parse and file-system behavior in the server
this script exposes belongs to the pinned third-party aio9p package: its
Simple9P2000 in-memory implementation served through its own asyncio
Py9PServer transport. This script is plumbing plus initial state: it seeds
a fixed initial tree through the implementation's own qid, stat and
content records, binds that server to the unix domain socket whose path is
argv[1] and serves until the process is killed. It adds no protocol logic
of its own, so wire behavior observed through the socket is the third-party
implementation's alone.
"""

import asyncio
import os
import sys

from aio9p.constant import DMDIR, DMFILE
from aio9p.example.simple import Simple9P2000
from aio9p.helper import mkqid
from aio9p.protocol import Py9PServer
from aio9p.stat import Py9P2000Stat

# The implementation's own negotiated ceiling. The connecting client offers
# its message size and the server lowers it to at most this value, exactly as
# version negotiation requires.
SERVER_MAXSIZE = 65535

SEED_NAME = b"seed.txt"
SEED_BYTES = b"third-party-server-seed"
SEED_DIRECTORY = b"dir"
EMPTY_DIRECTORY = b"empty"
NESTED_NAME = b"nested.txt"
NESTED_BYTES = b"nested-payload"


def stat(qid, mode, length, name):
    return Py9P2000Stat(
        p9type=0,
        p9dev=0,
        p9qid=qid,
        p9mode=mode,
        p9atime=0,
        p9mtime=0,
        p9length=length,
        p9name=name,
        p9uid=b"root",
        p9gid=b"root",
        p9muid=b"root",
    )


class SeededSimple9P2000(Simple9P2000):
    """The upstream in-memory server with a fixed initial tree.

    Seeding uses the upstream object's own stat, qid and content records and
    changes no protocol decision: once attach returns, every frame parse,
    walk, open, read, write, wstat, remove and error answer is the upstream
    implementation's own behavior.
    """

    async def attach(self, fid, afid, uname, aname):
        root = await super().attach(fid, afid, uname, aname)
        seed_qid = mkqid(DMFILE, 1)
        directory_qid = mkqid(DMDIR, 2)
        nested_qid = mkqid(DMFILE, 3)
        empty_qid = mkqid(DMDIR, 4)
        self._direntry[root] = {
            SEED_DIRECTORY: directory_qid,
            EMPTY_DIRECTORY: empty_qid,
            SEED_NAME: seed_qid,
        }
        self._direntry[directory_qid] = {NESTED_NAME: nested_qid}
        self._direntry[empty_qid] = {}
        self._content[seed_qid] = SEED_BYTES
        self._content[nested_qid] = NESTED_BYTES
        self._stat[seed_qid] = stat(seed_qid, DMFILE | 0o644, len(SEED_BYTES), SEED_NAME)
        self._stat[directory_qid] = stat(directory_qid, DMDIR | 0o755, 0, SEED_DIRECTORY)
        self._stat[empty_qid] = stat(empty_qid, DMDIR | 0o755, 0, EMPTY_DIRECTORY)
        self._stat[nested_qid] = stat(
            nested_qid, DMFILE | 0o644, len(NESTED_BYTES), NESTED_NAME)
        return root


async def serve(path):
    try:
        os.unlink(path)
    except FileNotFoundError:
        pass
    loop = asyncio.get_running_loop()
    server = await loop.create_unix_server(
        lambda: Py9PServer(SeededSimple9P2000(SERVER_MAXSIZE)), path=path)
    async with server:
        await server.serve_forever()


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.stderr.write("usage: aio9p_server.py <unix-socket-path>\n")
        sys.exit(2)
    asyncio.run(serve(sys.argv[1]))
