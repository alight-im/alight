"""Third-party 9P2000 server harness.

Every protocol decision, frame parse and file-system behavior in the server
this script exposes belongs to the pinned third-party aio9p package: its
Simple9P2000 in-memory implementation served through its own asyncio
Py9PServer transport. This script is only plumbing: it binds that server to
the unix domain socket whose path is argv[1] and serves until the process is
killed. It adds no protocol logic of its own, so wire behavior observed
through the socket is the third-party implementation's alone.
"""

import asyncio
import os
import sys

from aio9p.example.simple import Simple9P2000
from aio9p.protocol import Py9PServer

# The implementation's own negotiated ceiling. The connecting client offers
# its message size and the server lowers it to at most this value, exactly as
# version negotiation requires.
SERVER_MAXSIZE = 65535


async def serve(path):
    try:
        os.unlink(path)
    except FileNotFoundError:
        pass
    loop = asyncio.get_running_loop()
    server = await loop.create_unix_server(
        lambda: Py9PServer(Simple9P2000(SERVER_MAXSIZE)), path=path)
    async with server:
        await server.serve_forever()


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.stderr.write("usage: aio9p_server.py <unix-socket-path>\n")
        sys.exit(2)
    asyncio.run(serve(sys.argv[1]))
