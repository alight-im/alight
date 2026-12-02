"""Driver for the LZMESH oracle (meshoracle.c): encode and decode through the
platform codec from Python."""
import subprocess, sys

class Oracle:
    def __init__(self, binary):
        self.p = subprocess.Popen([binary], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)

    def _ask(self, line):
        self.p.stdin.write(line + "\n"); self.p.stdin.flush()
        n, _, h = self.p.stdout.readline().strip().partition(" ")
        return bytes.fromhex(h) if int(n) else b""

    def encode(self, data: bytes) -> bytes:
        return self._ask("e " + data.hex())

    def decode(self, stream: bytes, size: int) -> bytes:
        return self._ask(f"d {size} " + stream.hex())
