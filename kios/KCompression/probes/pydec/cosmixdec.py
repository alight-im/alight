"""Reference decoder for cosmix streams, given a cosmix codec file. Shares
the arithmetic decoder and stream header with cosl (cosldec)."""
from cosldec import Decoder, read_size, K, M32


class CosmixError(Exception):
    pass


class Codec:
    def __init__(self, blob):
        if len(blob) < 8 or int.from_bytes(blob[4:6], "little") != 1:
            raise CosmixError("codec header")
        self.id = int.from_bytes(blob[0:4], "little")
        self.level = int.from_bytes(blob[6:8], "little")
        if self.level > 5:
            raise CosmixError("codec level")
        self.bits = 20 + self.level
        entries = (1 << self.bits) | 0x100
        h = 8
        self.hashed = blob[h:h + entries]
        d = h + entries
        self.order1 = blob[d:d + 0x10000]
        self.mixA = blob[d + 0x10000:d + 0x11000]
        self.mixB = blob[d + 0x11000:d + 0x12000]
        self.final = blob[d + 0x12000:d + 0x13000]
        if len(blob) != d + 0x13000:
            raise CosmixError("codec size")


def checked(byte, check):
    return byte >> 4 if (byte ^ check) & 0xF == 0 else 8


def decode(codec, src, cap):
    if not src:
        return b""
    d = Decoder(src)
    size = min(read_size(d), cap)
    out = bytearray()
    if not d.bit():
        for _ in range(size):
            c = 1
            while c < 0x100:
                c = (c << 1) | d.bit()
            out.append(c & 0xFF)
        return bytes(out)
    shift = 32 - codec.bits
    prev = 0x20
    o2 = o3 = o4 = o5 = o6 = word = 0
    for _ in range(size):
        hashes = [o2, o3, o4, o5, o6, word]
        bases = [h >> shift for h in hashes]
        c = 1
        while c < 0x100:
            n0 = checked(codec.order1[prev * 256 + c], c)
            n = [checked(codec.hashed[b + c], h & 0xFF) for b, h in zip(bases, hashes)]
            a = codec.mixA[n[0] * 256 + n[1] * 16 + n[2]]
            b = codec.mixB[n[3] * 256 + n[4] * 16 + n[5]]
            p = codec.final[n0 * 256 + (a & 0xF0) + (b >> 4)]
            c = (c << 1) | d.bit(p)
        c &= 0xFF
        out.append(c)
        word = 0 if c < 0x21 else ((word + c) * K) & M32
        o6 = ((o5 + c) * K) & M32
        o5 = ((o4 + c) * K) & M32
        o4 = ((o3 + c) * K) & M32
        o3 = ((o2 + c) * K) & M32
        o2 = ((c | (prev << 8)) * K) & M32
        prev = c
    return bytes(out)
