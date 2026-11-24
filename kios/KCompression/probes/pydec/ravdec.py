"""Reference decoder for LZRAVEN streams: compressed and verbatim blocks and
the x86 / ARM64 executable post-filters."""

M64 = (1 << 64) - 1
MAGIC = 0xECCA002B

LIT_STATE_COUNT = [17, 1, 1, 1, 1, 1, 1, 17, 17, 1, 1, 1, 1, 1, 1, 1]
MAT_STATE_COUNT = [17, 17, 17] + [1] * 13
LAM_CONTEXT = [4, 3, 3, 2, 1, 2, 1, 2, 1, 0, 0, 0, 0, 0]
NEXT_STATE = {"match": [11] * 9 + [13] * 5, "shortrep": [9] * 9 + [12] * 5,
              "rep": [10] * 9 + [12] * 5, "literal": [0, 0, 0, 2, 3, 1, 5, 1, 7, 4, 6, 8, 6, 8]}


class RavError(Exception):
    pass


def cdf_from_counts(counts):
    out, total = [], 0
    for c in counts:
        total += c
        out.append(total << 8)
    return out


def uniform():
    return [(i + 1) * 0x400 for i in range(16)]


class Model:
    def __init__(self):
        self.binary = [[0x2000] * 4 for _ in range(14)]
        self.command = [cdf_from_counts(LIT_STATE_COUNT) for _ in range(9)] + \
                       [cdf_from_counts(MAT_STATE_COUNT) for _ in range(5)]
        U = lambda n: [uniform() for _ in range(n)]
        self.lit_hi = U(16)        # [pos&3][prev>>6]
        self.lit_lo = U(256)       # [pos&3][prev>>6][hi]
        self.lam_hi = U(192)       # [ctx][prev>>6][match>>4]
        self.lam_lo = U(48)        # [ctx][match&15]
        self.rep_short = U(4)      # [pos&3]
        self.rep_long = U(4)       # [pos&3]
        self.rep_long_low = U(4)   # [pos&3]
        self.rep_long_ext10 = uniform()
        self.rep_long_ext14 = uniform()
        self.len_first = U(28)     # [cmd][pos&3]
        self.len_low = U(4)        # [pos&3]
        self.len_ext10 = uniform()
        self.len_ext14 = uniform()
        self.dist = U(14)          # [cmd][2]
        self.recent = [1, 1, 1, 1]
        self.total = 0
        self.state = 0


class Lanes:
    def __init__(self, words):
        self.words = words
        self.n = len(words)
        self.idx = 0          # relative index; words[n + idx], valid while idx < 0
        self.states = [0] * 8
        self.counter = 0

    def word(self, i):
        return self.words[self.n + i] if i < 0 else 0

    def refill(self, lane):
        s = self.states[lane]
        if s >> 32 == 0:
            s = ((s << 32) | self.word(self.idx)) & M64
            self.idx += 1
        self.states[lane] = s
        return s

    def next_lane(self):
        lane = self.counter & 7
        self.counter += 1
        return lane, self.refill(lane)

    def binary(self, probs, i):
        lane, s = self.next_lane()
        p = probs[i]
        x = s & 0x3FFF
        if x >= p:
            start, freq, probs[i] = p, 0x4000 - p, p - (p >> 5)
            bit = 1
        else:
            start, freq, probs[i] = 0, p, p + ((0x4000 - p) >> 5)
            bit = 0
        self.states[lane] = (((s >> 14) * freq) + x - start) & M64
        return bit

    def symbol(self, cdf, rate):
        lane, s = self.next_lane()
        x = s & 0x3FFF
        sym = sum(1 for c in cdf if c <= x)
        start = cdf[sym - 1] & 0x3FFF if sym else 0
        freq = (cdf[sym] - start) & 0xFFFF
        high = 0x403F if rate == 6 else 0x407F
        for i in range(16):
            t = high - 32 * (15 - i) if i >= sym else 32 * (i + 1)
            d = t - cdf[i]
            d = ((d + 0x8000) & 0xFFFF) - 0x8000     # 16-bit signed lane
            cdf[i] = (cdf[i] + (d >> rate)) & 0xFFFF
        self.states[lane] = (((s >> 14) * freq) + x - start) & M64
        return sym

    def raw(self, count):
        lane, s = self.next_lane()
        value = s & ((1 << count) - 1)
        self.states[lane] = s >> count
        return value


def init_lanes(payload):
    n = len(payload) // 4
    words = [int.from_bytes(payload[4 * i:4 * i + 4], "little") for i in range(n)]
    L = Lanes(words)
    first_word = words[0] if n >= 1 else 0
    second_word = words[1] if n >= 2 else 0
    L.idx = 2 - n
    window = second_word | (first_word << 32)
    for lane in range(1, 8):
        if window >> 32:
            current = window
        else:
            current = (L.word(L.idx) | (window << 32)) & M64
            L.idx += 1
        cur = L.idx
        L.idx = cur + 1
        if cur >= 0:
            width, field = 0, 0
            window = (current >> 5) & 0x7FFFFFFF8000000
        else:
            field = L.word(cur)
            window = ((current & 0xFFFFFFFF00000000) | field) >> 5
            width = field & 0x1F
            if width:
                if (current >> 37) == 0:
                    extra_word = L.word(cur + 1)
                    L.idx = cur + 2
                    window = (extra_word | (window << 32)) & M64
                field = (window & 0xFFFFFFFF) & ((1 << width) - 1)
                window >>= width
            else:
                field = 0
        hi = (field + (1 << width)) & 0xFFFFFFFF
        L.states[lane] = (current & 0xFFFFFFFF) | (hi << 32)
    if window >> 32 == 0:
        window = (L.word(L.idx) | (window << 32)) & M64
        L.idx += 1
    L.states[0] = window >> 5
    n0 = window & 0x1F
    if n0:
        s1 = L.refill(1)
        bits = (s1 & 0xFFFFFFFF) & ((1 << n0) - 1)
        L.states[1] = s1 >> n0
        value = (bits + (1 << n0) - 1) & 0xFFFFFFFF
        L.counter = 2
    else:
        value, L.counter = 0, 1
    return L, value


def decode_block(model, out, cap, payload, tokens=None):
    """`tokens`, when a list, receives ('L',) / ('S',) / ('M', length, dist) / ('R', slot, length)."""
    L, value = init_lanes(payload)
    delta = ((-(value & 1)) ^ (value >> 1)) & 0xFFFFFFFF
    total = (model.total + delta) & 0xFFFFFFFF
    model.total = total
    if not (64 <= total <= 0x80000):
        raise RavError("block size")
    start = len(out)
    if total > cap - start:
        raise RavError("block capacity")
    if start == 0:
        lane, s = L.next_lane()
        out.append(s & 0xFF)
        L.states[lane] = s >> 8
    if any(r > len(out) for r in model.recent):
        raise RavError("recent distance")
    end = start + total - 32
    m = model
    while len(out) < end:
        pos = len(out)
        p4 = pos & 3
        prev = out[pos - 1]
        st = m.state
        if L.binary(m.binary[st], p4):
            c6 = prev >> 6
            if st < 3:
                hi = L.symbol(m.lit_hi[p4 * 4 + c6], 7)
                lo = L.symbol(m.lit_lo[(p4 * 4 + c6) * 16 + hi], 7)
            else:
                mb = out[pos - m.recent[0]]
                ctx = LAM_CONTEXT[st]
                hi = L.symbol(m.lam_hi[(ctx * 4 + c6) * 16 + (mb >> 4)], 6)
                if hi == mb >> 4:
                    lo = L.symbol(m.lam_lo[ctx * 16 + (mb & 15)], 6)
                else:
                    lo = L.symbol(m.lit_lo[(p4 * 4 + c6) * 16 + hi], 7)
            out.append(hi << 4 | lo)
            if tokens is not None:
                tokens.append(("L",))
            m.state = NEXT_STATE["literal"][st]
            continue
        cmd = L.symbol(m.command[st], 6)
        if cmd == 7 and tokens is not None:
            tokens.append(("S",))
        if cmd == 7:
            out.append(out[pos - m.recent[0]])
            m.state = NEXT_STATE["shortrep"][st]
            continue
        if cmd < 7:
            sym = L.symbol(m.len_first[cmd * 4 + p4], 6)
            length = ladder(L, sym, m.len_ext10, m.len_low[p4], m.len_ext14) + 2
            s1 = L.symbol(m.dist[cmd * 2], 7)
            s2 = L.symbol(m.dist[cmd * 2 + 1], 7)
            if cmd:
                nbits = (s1 >> 2) + 4 * cmd - 2
                extra = L.raw(nbits)
                dist = (((4 | (s1 & 3)) << (nbits + 4)) + (extra << 4) + s2 + 1) & 0xFFFFFFFF
            else:
                dist = s1 * 16 + s2 + 1
            if dist > pos:
                raise RavError("distance")
            m.recent = [dist] + m.recent[:3]
            if tokens is not None:
                tokens.append(("M", length, dist))
            m.state = NEXT_STATE["match"][st]
        else:
            k = cmd & 3
            if cmd <= 11:
                length = L.symbol(m.rep_short[p4], 6) + 2
            else:
                sym = L.symbol(m.rep_long[p4], 6)
                length = ladder(L, sym, m.rep_long_ext10, m.rep_long_low[p4], m.rep_long_ext14) + 18
            dist = m.recent[k]
            m.recent = [dist] + m.recent[:k] + m.recent[k + 1:]
            if tokens is not None:
                tokens.append(("R", k, length))
            m.state = NEXT_STATE["rep"][st]
        if pos + length > end:
            raise RavError("match overrun")
        for _ in range(length):
            out.append(out[-dist])
    if len(out) != end:
        raise RavError("block end")
    for s in L.states:
        out += (s & 0xFFFFFFFF).to_bytes(4, "little")
    if L.idx != 0:
        raise RavError("payload not consumed")
    return total


def ladder(L, sym, ext10, low, ext14):
    if sym <= 9:
        return sym
    if sym == 10:
        return 10 + L.symbol(ext10, 6)
    if sym == 15:
        return 330
    if sym == 14:
        sym = L.symbol(ext14, 6) + 14
    return sym * 16 + L.symbol(low, 6) - 150


def decode(src, cap, blocks=None):
    """`blocks`, when a list, receives per compressed block (start, size, tokens, payload)."""
    if len(src) < 12 or int.from_bytes(src[0:4], "little") != MAGIC or \
            int.from_bytes(src[4:8], "little") & 0x3FFFFFF:
        raise RavError("header")
    model = Model()
    out = bytearray()
    flags = {}
    pos = 8
    while True:
        h = int.from_bytes(src[pos:pos + 4], "little")
        if h < 0x1000:
            unfilter(out, flags)
            return bytes(out)
        size = h >> 12
        if len(out) >= cap or len(out) & 0x7FFFF:
            raise RavError("block position")
        if pos + 4 + size > len(src):
            raise RavError("block length")
        payload = src[pos + 4:pos + 4 + size]
        flags[len(out) >> 19] = h & 0xFFF
        if h & 1:
            if size > cap - len(out):
                raise RavError("verbatim capacity")
            out += payload
        else:
            toks = [] if blocks is not None else None
            start = len(out)
            decode_block(model, out, cap, payload, toks)
            if blocks is not None:
                blocks.append((start, len(out) - start, toks, payload))
        pos += 4 + size
        if pos + 4 > len(src):
            raise RavError("truncated")


def unfilter(out, flags):
    total = len(out)
    for chunk in range(0, total, 0x80000):
        length = min(total - chunk, 0x80000)
        if length < 64:
            continue
        f = flags.get(chunk >> 19, 0)
        end = chunk + length
        if f & 4:
            p = chunk
            while p + 5 <= end:
                if out[p] & 0xFE != 0xE8:
                    p += 1
                    continue
                o = p + 1
                if out[o + 3] not in (0x00, 0xFF):
                    p = o + 3
                    continue
                w = int.from_bytes(out[o:o + 4], "little")
                v = (w & 0x1000000) - o + (w & 0xFF00) + ((w & 0xFF) << 16) + ((w >> 16) & 0xFF)
                v &= 0xFFFFFFFF
                v = ((v & 0x1FFFFFF) - ((v << 1) & 0x2000000)) & 0xFFFFFFFF
                out[o:o + 4] = v.to_bytes(4, "little")
                p = o + 4
        if f & 2:
            start = chunk + (f >> 10)
            if start + 4 > end:
                continue
            for q in range(start, end - 3, 4):
                w = int.from_bytes(out[q:q + 4], "little")
                if w & 0xFC000000 == 0x94000000:
                    if (w + 0x800000) & 0x3000000:
                        continue
                    w = (w - (q >> 2)) & 0xFFFFFFFF
                    b23 = (w >> 23) & 1
                    w = 0x94000000 | (b23 << 25) | (b23 << 24) | (w & 0xFFFFFF)
                elif w & 0x9F000000 == 0x90000000:
                    if (w + 0x400000) & 0x800000:
                        continue
                    v = ((w >> 11) & 0x1C0000) | ((w >> 5) & 0x3FFFF)
                    v = (v - (q >> 12)) & 0xFFFFFFFF
                    w = (w & 0x9000001F) | ((v << 29) & 0xFFFFFFFF) | ((v << 4) & 0x800000) | ((v << 3) & 0x7FFFE0)
                else:
                    continue
                out[q:q + 4] = w.to_bytes(4, "little")
