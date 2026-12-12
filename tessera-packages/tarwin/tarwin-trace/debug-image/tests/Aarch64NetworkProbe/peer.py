#!/usr/bin/env python3
# The host peer of the aarch64 debug network probe: one TCP client through
# QEMU's host forwarding. It connects to the endpoint's forwarded port,
# writes a fixed 2,000-byte pattern in uneven chunks, reads the echo back
# exactly and closes. Exiting nonzero means the wire byte stream was not
# exactly what the endpoint was given.
import socket
import sys

port = int(sys.argv[1])
total = 2000

pattern = bytes((i * 37 + 11) % 256 for i in range(total))

deadline = socket.create_connection(("127.0.0.1", port), timeout=60)
deadline.settimeout(60)
sent = 0
chunk = 7
while sent < total:
    piece = pattern[sent:sent + chunk]
    deadline.sendall(piece)
    sent += len(piece)
    chunk = chunk * 3 + 1 if chunk < 499 else 13

received = bytearray()
while len(received) < total:
    block = deadline.recv(total - len(received))
    if not block:
        print("peer: connection closed with %d of %d echo bytes" % (len(received), total),
              file=sys.stderr)
        sys.exit(1)
    received.extend(block)

if bytes(received) != pattern:
    print("peer: echo differs from the pattern", file=sys.stderr)
    sys.exit(1)

deadline.close()
print("peer: 2000 bytes echoed exactly and the connection closed")
