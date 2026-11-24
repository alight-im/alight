"""Reference encoder pieces for LZRAVEN: the forward model pass that turns
tokens into probability and raw-bit records, and the backward rANS pass."""
from ravdec import Model, LAM_CONTEXT, NEXT_STATE, M64

M32 = 0xFFFFFFFF


class Recorder:
    """Mirrors the decoder's model updates, recording each coded symbol as
    ('P', start, end) or a raw field ('R', bits, value)."""

    def __init__(self):
        self.records = []

    def binary(self, probs, i, bit):
        p = probs[i]
        if bit:
            self.records.append(("P", p, 0x4000))
            probs[i] = p - (p >> 5)
        else:
            self.records.append(("P", 0, p))
            probs[i] = p + ((0x4000 - p) >> 5)

    def symbol(self, cdf, rate, sym):
        start = cdf[sym - 1] & 0x3FFF if sym else 0
        self.records.append(("P", start, cdf[sym]))
        high = 0x403F if rate == 6 else 0x407F
        for i in range(16):
            t = high - 32 * (15 - i) if i >= sym else 32 * (i + 1)
            d = t - cdf[i]
            d = ((d + 0x8000) & 0xFFFF) - 0x8000
            cdf[i] = (cdf[i] + (d >> rate)) & 0xFFFF

    def raw(self, bits, value):
        self.records.append(("R", bits, value))


def ladder_symbols(w):
    """Inverse of the length ladder: list of (which, symbol) with which in
    'first', 'ext10', 'low', 'ext14'."""
    if w <= 9:
        return [("first", w)]
    if w <= 25:
        return [("first", 10), ("ext10", w - 10)]
    if w == 330:
        return [("first", 15)]
    v = w + 150
    hi, lo = v >> 4, v & 15
    if hi <= 13:
        return [("first", hi), ("low", lo)]
    return [("first", 14), ("ext14", hi - 14), ("low", lo)]


def distance_symbols(dist):
    """(command class, s1, s2, extra bits, extra value) for a new distance."""
    v = dist - 1
    if v < 256:
        return 0, v >> 4, v & 15, 0, 0
    n = v.bit_length() - 7
    cls, high = (n + 2) // 4, (n + 2) % 4
    lo2 = (v >> (n + 4)) & 3
    return cls, high << 2 | lo2, v & 15, n, (v >> 4) & ((1 << n) - 1)


def model_pass(model, data, start, size, tokens):
    """Records for one block: size header, first byte, tokens (the last 32
    bytes travel in the final lane states)."""
    m, rec = model, Recorder()
    delta = (size - m.total) & M32
    zz = ((delta << 1) ^ (-(delta >> 31) & M32)) & M32
    v = zz + 1
    n = v.bit_length() - 1
    rec.raw(5, n)
    if n:
        rec.raw(n, v & ((1 << n) - 1))
    m.total = size
    pos = start
    if start == 0:
        rec.raw(8, data[0])
        pos = 1
    for tok in tokens:
        pos = encode_token(m, rec, data, pos, tok)
    assert pos == start + size - 32, (pos, start + size - 32)
    return rec.records


def encode_token(model, rec, data, pos, tok):
    """Records one token at `pos` and updates the model; returns the next position."""
    m = model
    p4 = pos & 3
    prev = data[pos - 1]
    st = m.state
    if tok[0] == "L":
        rec.binary(m.binary[st], p4, 1)
        byte = data[pos]
        hi, lo = byte >> 4, byte & 15
        c6 = prev >> 6
        if st < 3:
            rec.symbol(m.lit_hi[p4 * 4 + c6], 7, hi)
            rec.symbol(m.lit_lo[(p4 * 4 + c6) * 16 + hi], 7, lo)
        else:
            mb = data[pos - m.recent[0]]
            ctx = LAM_CONTEXT[st]
            rec.symbol(m.lam_hi[(ctx * 4 + c6) * 16 + (mb >> 4)], 6, hi)
            if hi == mb >> 4:
                rec.symbol(m.lam_lo[ctx * 16 + (mb & 15)], 6, lo)
            else:
                rec.symbol(m.lit_lo[(p4 * 4 + c6) * 16 + hi], 7, lo)
        m.state = NEXT_STATE["literal"][st]
        return pos + 1
    rec.binary(m.binary[st], p4, 0)
    if tok[0] == "S":
        rec.symbol(m.command[st], 6, 7)
        m.state = NEXT_STATE["shortrep"][st]
        return pos + 1
    if tok[0] == "M":
        _, length, dist = tok
        cls, s1, s2, nbits, extra = distance_symbols(dist)
        rec.symbol(m.command[st], 6, cls)
        tables = {"first": m.len_first[cls * 4 + p4], "ext10": m.len_ext10,
                  "low": m.len_low[p4], "ext14": m.len_ext14}
        for which, sym in ladder_symbols(length - 2):
            rec.symbol(tables[which], 6, sym)
        rec.symbol(m.dist[cls * 2], 7, s1)
        rec.symbol(m.dist[cls * 2 + 1], 7, s2)
        if cls:
            rec.raw(nbits, extra)
        m.recent = [dist] + m.recent[:3]
        m.state = NEXT_STATE["match"][st]
        return pos + length
    _, k, length = tok
    if length <= 17:
        rec.symbol(m.command[st], 6, 8 + k)
        rec.symbol(m.rep_short[p4], 6, length - 2)
    else:
        rec.symbol(m.command[st], 6, 12 + k)
        tables = {"first": m.rep_long[p4], "ext10": m.rep_long_ext10,
                  "low": m.rep_long_low[p4], "ext14": m.rep_long_ext14}
        for which, sym in ladder_symbols(length - 18):
            rec.symbol(tables[which], 6, sym)
    dist = m.recent[k]
    m.recent = [dist] + m.recent[:k] + m.recent[k + 1:]
    m.state = NEXT_STATE["rep"][st]
    return pos + length


def rans_pass(records, tail):
    """Backward rANS over the records with states seeded from the 32 tail
    bytes; returns the payload bytes (forward order)."""
    states = [(1 << 32) | int.from_bytes(tail[4 * i:4 * i + 4], "little") for i in range(8)]
    emitted = []
    for idx in range(len(records) - 1, -1, -1):
        lane = idx & 7
        s = states[lane]
        r = records[idx]
        if r[0] == "P":
            start, end = r[1], r[2]
            freq = (end - start) & 0xFFFF
            if not freq > (s >> 50):
                emitted.append(s & M32)
                s >>= 32
            q, rem = divmod(s, freq)
            s = ((q << 14) + rem + start) & M64
        else:
            n, value = r[1], r[2]
            if s >> ((64 - n) & 63):
                emitted.append(s & M32)
                s >>= 32
            s = ((s << n) + value) & M64
        states[lane] = s
    acc = states[0]
    fold = 0
    for lane in range(7, 0, -1):
        st = states[lane]
        hi = st >> 32
        n = hi.bit_length() - 1
        if n:
            if acc >> ((64 - n) & 63):
                emitted.append(acc & M32)
                acc >>= 32
            acc = ((acc << n) + (hi & ((1 << n) - 1))) & M64
        if acc >> 59:
            emitted.append(acc & M32)
            acc >>= 32
            fold = (n & 31) | ((acc << 5) & M64)
            emitted.append(fold & M32)
            fold = acc >> 27
        else:
            fold = (n & 31) | ((acc << 5) & M64)
            if acc >> 27:
                emitted.append(fold & M32)
                fold = acc >> 27
        acc = ((fold & M32) << 32) | (st & M32)
    words = [fold & M32, states[1] & M32] + emitted[::-1]
    return b"".join(w.to_bytes(4, "little") for w in words)
