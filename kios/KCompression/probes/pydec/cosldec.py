"""Reference decoder for cosl streams, given a cosl codec file."""

K = 0x9E3779B1
M32 = 0xFFFFFFFF


class CoslError(Exception):
    pass


class Codec:
    def __init__(self, blob):
        if len(blob) < 8 or int.from_bytes(blob[4:6], "little") != 0x1000:
            raise CoslError("codec header")
        self.id = int.from_bytes(blob[0:4], "little")
        self.level = int.from_bytes(blob[6:8], "little")
        if self.level > 5:
            raise CoslError("codec level")
        entries = (0x40000 << self.level) | 0x100
        self.bits = 18 + self.level
        start = 8
        self.hashed = blob[start:start + entries // 2]
        self.order1 = blob[start + entries // 2:start + entries // 2 + 0x8000]
        self.mixer = blob[start + entries // 2 + 0x8000:start + entries // 2 + 0x18000]
        if len(blob) != start + entries // 2 + 0x18000:
            raise CoslError("codec size")


def nibble(table, index):
    return (table[index >> 1] >> ((index & 1) * 4)) & 15


class Decoder:
    def __init__(self, src):
        self.src = src
        self.pos = 0
        self.x1 = self.x2 = self.x = 0

    def renorm(self):
        while ((self.x1 ^ self.x2) >> 24) == 0:
            self.x1 = (self.x1 << 8) & M32
            self.x2 = ((self.x2 << 8) | 0xFF) & M32
            i = self.pos if self.pos < len(self.src) else 0
            self.x = ((self.x << 8) | self.src[i]) & M32
            self.pos += 1

    def bit(self, p8=None):
        self.renorm()
        span = (self.x2 - self.x1) & M32
        mid = self.x1 + (span >> 1 if p8 is None else (p8 * span) >> 8)
        mid &= M32
        if self.x <= mid:
            self.x2 = mid
            return 1
        self.x1 = (mid + 1) & M32
        return 0


def read_size(d):
    bits = 0
    for i in range(64):
        bits |= d.bit() << i
        if ((bits << 1) >> i) == 3:
            break
    if bits < 2:
        return 0
    value, a, b = 0, 1, 2
    while True:
        if bits & 1:
            value += a
        a, b = b, a + b
        done = bits <= 3
        bits >>= 1
        if done:
            return value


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
    prev, h2, h3, h4, word = 0x20, 0, 0, 0, 0
    for _ in range(size):
        c = 1
        i2, i4, iw = h2 >> shift, h4 >> shift, word >> shift
        while c < 0x100:
            n1 = nibble(codec.order1, c + (prev << 8))
            n2 = nibble(codec.hashed, c + i2)
            n3 = nibble(codec.hashed, c + i4)
            n4 = nibble(codec.hashed, c + iw)
            p = codec.mixer[n1 * 4096 + n2 * 256 + n3 * 16 + n4]
            c = (c << 1) | d.bit(p)
        c &= 0xFF
        out.append(c)
        new_h2 = ((c | (prev << 8)) * K) & M32
        new_h3 = ((h2 + c) * K) & M32
        h4 = ((h3 + c) * K) & M32
        h2, h3 = new_h2, new_h3
        low = c + 0x20 if 0x41 <= c <= 0x5A else c
        if (low & 0xDF) - 0x41 < 26 and (low & 0xDF) >= 0x41 or low >= 0x80:
            word = ((word + low) * K) & M32
        else:
            word = 0
        prev = c
    return bytes(out)
