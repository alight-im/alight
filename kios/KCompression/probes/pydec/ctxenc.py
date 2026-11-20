"""Reference encoder for cosl and cosmix streams (mirrors cosldec / cosmixdec)."""
from cosldec import K, M32, nibble
from cosmixdec import checked


class Encoder:
    def __init__(self):
        self.x1, self.x2, self.out = 0, M32, bytearray()

    def _normalize(self):
        while ((self.x1 ^ self.x2) >> 24) == 0:
            self.out.append(self.x1 >> 24)
            self.x1 = (self.x1 << 8) & M32
            self.x2 = ((self.x2 << 8) | 0xFF) & M32

    def bit(self, y, p8=None):
        span = (self.x2 - self.x1) & M32
        mid = (self.x1 + (span >> 1 if p8 is None else (p8 * span) >> 8)) & M32
        if y:
            self.x2 = mid
        else:
            self.x1 = (mid + 1) & M32
        self._normalize()

    def flush(self):
        while (self.x1 >> 24) + 1 == self.x2 >> 24:
            low_room = 0xFFFFFF - (self.x1 & 0xFFFFFF)
            if (self.x2 & 0xFFFFFF) > low_room:
                self.x1 = self.x2 & 0xFF000000
            else:
                self.x2 = self.x1 | 0xFFFFFF
            self._normalize()
        self.out.append(((self.x1 >> 24) + 1) & 0xFF)
        return bytes(self.out)


def fibonacci_codeword(n):
    """Zeckendorf bits over 1, 2, 3, 5, ... (least significant first) with
    a terminating 1 above the highest term."""
    fibs = [1, 2]
    while fibs[-1] + fibs[-2] <= n:
        fibs.append(fibs[-1] + fibs[-2])
    while fibs and fibs[-1] > n:
        fibs.pop()
    word, rest = 1 << len(fibs), n
    for i in range(len(fibs) - 1, -1, -1):
        if rest >= fibs[i]:
            rest -= fibs[i]
            word |= 1 << i
    return word


def header(e, n, mode):
    word = fibonacci_codeword(n)
    while True:
        e.bit(word & 1)
        if word <= 1:
            break
        word >>= 1
    e.bit(mode)


def encode(model_bits, data, cap):
    """model_bits(encoder, data) codes the modelled payload."""
    if not data:
        return b""
    n = len(data)
    threshold = n + (fibonacci_codeword(n).bit_length() + 9) // 8
    e = Encoder()
    header(e, n, 1)
    model_bits(e, data)
    out = e.flush()
    if len(out) <= cap and len(out) - 1 < threshold:
        return out
    e = Encoder()
    header(e, n, 0)
    for c in data:
        for i in range(7, -1, -1):
            e.bit((c >> i) & 1)
    out = e.flush()
    return out if len(out) <= cap else b""


def cosl_bits(codec):
    def run(e, data):
        shift = 32 - codec.bits
        prev, h2, h3, h4, word = 0x20, 0, 0, 0, 0
        for c in data:
            i2, i4, iw = h2 >> shift, h4 >> shift, word >> shift
            partial = 1
            for i in range(7, -1, -1):
                n1 = nibble(codec.order1, partial + (prev << 8))
                n2 = nibble(codec.hashed, partial + i2)
                n3 = nibble(codec.hashed, partial + i4)
                n4 = nibble(codec.hashed, partial + iw)
                y = (c >> i) & 1
                e.bit(y, codec.mixer[n1 * 4096 + n2 * 256 + n3 * 16 + n4])
                partial = (partial << 1) | y
            new_h2 = ((c | (prev << 8)) * K) & M32
            new_h3 = ((h2 + c) * K) & M32
            h4 = ((h3 + c) * K) & M32
            h2, h3 = new_h2, new_h3
            low = c + 0x20 if 0x41 <= c <= 0x5A else c
            word = ((word + low) * K) & M32 if 0x41 <= (low & 0xDF) <= 0x5A or low >= 0x80 else 0
            prev = c
    return run


def cosmix_bits(codec):
    def run(e, data):
        shift = 32 - codec.bits
        prev = 0x20
        o2 = o3 = o4 = o5 = o6 = word = 0
        for c in data:
            hashes = [o2, o3, o4, o5, o6, word]
            bases = [h >> shift for h in hashes]
            partial = 1
            for i in range(7, -1, -1):
                n0 = checked(codec.order1[prev * 256 + partial], partial)
                n = [checked(codec.hashed[b + partial], h & 0xFF) for b, h in zip(bases, hashes)]
                a = codec.mixA[n[0] * 256 + n[1] * 16 + n[2]]
                b = codec.mixB[n[3] * 256 + n[4] * 16 + n[5]]
                y = (c >> i) & 1
                e.bit(y, codec.final[n0 * 256 + (a & 0xF0) + (b >> 4)])
                partial = (partial << 1) | y
            word = 0 if c < 0x21 else ((word + c) * K) & M32
            o6 = ((o5 + c) * K) & M32
            o5 = ((o4 + c) * K) & M32
            o4 = ((o3 + c) * K) & M32
            o3 = ((o2 + c) * K) & M32
            o2 = ((c | (prev << 8)) * K) & M32
            prev = c
    return run
