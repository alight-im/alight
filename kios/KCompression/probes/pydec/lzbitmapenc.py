"""Model of the platform LZBITMAP encoder (levels 0, 1, 2 = 0x700, 0x701, 0x702).

Usage: python3 lzbitmapenc.py <oracle binary built from meshoracle.c for 0x70n> <level>
"""
import sys

M32 = 0xFFFFFFFF


def popcount(x): return bin(x).count("1")


class Params:
    def __init__(self, level):
        self.level = level
        self.flags = [0x0C, 0x09, 0x09][level]
        self.hash_bits = 15 if level == 0 else 18
        self.block = 0x4000 << (self.flags & 1)
        self.slots = 12 | ((self.flags >> 2) & 1)
        self.rle = not (self.flags & 4)


def rle(values):
    """The mode run-length coder: a run of four equal values becomes the value,
    0x0f and the count of further repeats (chained in fifteens)."""
    n = len(values)
    src = list(values) + [172, 206] * 8
    out = []
    i = 0
    while i < n:
        eq = [src[i + k] == src[i + k + 1] for k in range(16)]
        run = None
        for t in range(14):
            if eq[t] and eq[t + 1] and eq[t + 2]:
                run = t; break
        if run is None:
            out += src[i:i + 14]; i += 14; continue
        out += src[i:i + run + 1]; i += run + 1
        out.append(15)
        i += 3
        while True:
            c = 0
            while c < 15 and src[i - 1 + c] == src[i + c]: c += 1
            out.append(c); i += c
            if c != 15: break
    return out[:len(out) - (i - n)] if i > n else out


class Encoder:
    def __init__(self, data, level):
        self.p = Params(level)
        self.data = bytes(data)
        self.n = len(data)
        self.table = [8] * ((1 << self.p.hash_bits) + 8)

    def h(self, pos):
        d = self.data
        w = int.from_bytes(d[pos:pos + 4].ljust(4, b"\0"), "little")
        return ((w * 0x9E3779B1) & M32) >> (32 - self.p.hash_bits)

    def insert(self, h, value):
        if self.p.level == 2:
            self.table[h + 1] = self.table[h]
        self.table[h] = value & 0xFFFF

    def mask_at(self, pos, dist, count=8):
        d = self.data; m = 0
        for k in range(count):
            a = pos + k
            b = d[a - dist] if a - dist >= 0 else None
            if a >= self.n or b is None or d[a] != b: m |= 1 << k
        return m

    def block(self, start, length, o, end):
        p = self.p; d = self.data
        rows = []           # row codes
        pool = bytearray(); dists = bytearray()
        hist = {}
        cur = 8
        end_main = min(start + length, self.n - 16)
        pos = start
        def add(code):
            rows.append(code); hist[code] = hist.get(code, 0) + 1
        while pos + 0x80 <= end_main:
            if o + 0x8F + len(pool) > end: return None
            for r in range(16):
                if pos == 0:
                    add(0xFF); pool += d[0:8]; pos = 8; continue
                hs = [self.h(pos + k) for k in range(8)]
                if d[pos:pos + 8] == d[pos - cur:pos - cur + 8]:
                    add(0)
                    for k in (1, 2, 3, 5, 6, 7, 4, 0): self.insert(hs[k], pos + k)
                    pos += 8; continue
                old = [self.table[hs[k]] for k in range(8)]
                old2 = [self.table[hs[k] + 1] for k in range(8)]
                for k in (1, 2, 3, 5, 6, 7, 4, 0): self.insert(hs[k], pos + k)
                order = (0, 4, 2, 3, 1, 5, 6, 7)
                cands = [((pos + k) - old[k]) & 0xFFFF for k in order]
                if p.level == 2:
                    cands += [((pos + k) - old2[k]) & 0xFFFF for k in order]
                keys = []
                masks = []
                for idx, dd in enumerate(cands):
                    if dd < 8:
                        m16 = 0xFFFF
                    else:
                        m16 = self.mask_at(pos, dd, 8) | (self.mask_at(pos + 8, dd, 8) << 8)
                    masks.append(m16)
                    db = 2 if dd > 255 else 1
                    lits = popcount(m16 & 0xFF)
                    if p.level == 0:
                        key = lits + db
                    else:
                        key = ((((lits + db) * 4) & 0xFF) + popcount(m16 >> 8)) & 0xFF
                    keys.append((key << 8) | idx)
                curm = self.mask_at(pos, cur, 8) | (self.mask_at(pos + 8, cur, 8) << 8)
                if p.level == 0:
                    curcost = popcount(curm & 0xFF)
                else:
                    curcost = 4 * popcount(curm & 0xFF) + popcount(curm >> 8)
                idx = None
                if p.level == 2 and any(m == 0 for m in masks):
                    bestc = curcost; pen = 0
                    for i in range(16):
                        c = (keys[i] >> 8) - pen
                        if bestc > c:
                            bestc = c; pen = 4 if masks[i] == 0 else 0; idx = i
                else:
                    best = min(k if k < 0x8000 else k - 0x10000 for k in keys)
                    if curcost > (best >> 8): idx = best & 0xFF
                if idx is not None:
                    dist = cands[idx]; mask = masks[idx] & 0xFF; db = 2 if dist > 255 else 1
                else:
                    dist = cur; mask = curm & 0xFF; db = 0
                if db: dists += dist.to_bytes(2, "little")[:db]
                cur = dist
                for k in range(8):
                    if mask >> k & 1: pool.append(d[pos + k])
                add(mask | (db << 8))
                pos += 8
        tail_end = start + ((length + 63) & ~63)
        if o + 15 + len(pool) + (tail_end - pos) > end: return None
        while pos < tail_end:
            m = 0
            for k in range(8):
                a = pos + k
                if a < self.n and d[a] != d[a - cur]:
                    pool.append(d[a]); m |= 1 << k
            add(m); pos += 8
        return rows, pool, dists, hist

    def select(self, hist):
        """Most frequent codes, partially ordered as the platform's quickselect leaves them."""
        p = self.p
        arr = [(c << 16) | code for code, c in sorted(hist.items())]
        n = len(arr); k = p.slots
        if k < n:
            lo, hi = 0, n
            while True:
                l = lo
                a, b = arr[l], arr[hi - 1]
                if a > b: arr[l], arr[hi - 1] = b, a
                pv_hi = arr[hi - 1]
                mid = (l + hi) >> 1
                if arr[mid] > pv_hi: arr[mid], arr[hi - 1] = arr[hi - 1], arr[mid]
                if arr[mid] > arr[l]: arr[l], arr[mid] = arr[mid], arr[l]
                pivot = arr[l]
                i = l - 1; j = hi
                while True:
                    i += 1
                    while arr[i] > pivot: i += 1
                    j -= 1
                    while arr[j] < pivot: j -= 1
                    if i >= j: break
                    arr[i], arr[j] = arr[j], arr[i]
                split = j + 1
                if split < k: lo = split
                else: hi = split
                if split == k: break
            return arr[:k]
        return arr + [0] * (k - n)

    def encode_block(self, o, start, length, end):
        p = self.p
        if length < 0x91 or o + 15 > end: return None
        r = self.block(start, length, o, end)
        if r is None: return None
        rows, pool, dists, hist = r
        base = o + 15 + len(pool)
        if base + len(dists) > end: return None
        nrows = (((length + 63) >> 3) & ~7)
        slots = self.select(hist)
        T = {}
        slotbits = 0
        covered = 0
        for i, e in enumerate(slots):
            if e < 0x10000: break
            code = e & 0xFFFF
            slotbits |= code << (10 * i)
            T[code] = i + 3
            covered += e >> 16
        modes = []; esc = bytearray()
        for code in rows[:nrows]:
            if code in T: modes.append(T[code])
            else: modes.append(code >> 8); esc.append(code & 0xFF)
        base += len(dists)
        if base + len(esc) > end: return None
        base += len(esc)
        if base + nrows // 2 > end: return None
        if p.rle: modes = rle(modes)
        nib = bytearray((len(modes) + 1) // 2)
        for i, m in enumerate(modes): nib[i >> 1] |= m << (4 * (i & 1))
        offA = 15 + len(pool); offB = offA + len(dists); offC = offB + len(esc)
        body = pool + dists + esc + nib + slotbits.to_bytes(17, "little")
        span = 15 + len(body)
        if o + span > end: return None
        if span < length + 6:
            hdr = span.to_bytes(3, "little") + length.to_bytes(3, "little") + offA.to_bytes(3, "little") + offB.to_bytes(3, "little") + offC.to_bytes(3, "little")
            return hdr + body
        return None


def encode(data, level, cap=1 << 30):
    """The stream the platform writes into a buffer of `cap` bytes, or b"" when it does not fit."""
    p = Params(level)
    if cap < 0x23: return b""
    end = cap - 31
    enc = Encoder(data, level)
    out = bytearray(b"ZBM" + bytes([p.flags]))
    pos = 0
    n = len(data)
    while True:
        length = min(n - pos, p.block)
        o = len(out)
        if o + 6 > end: return b""
        blk = enc.encode_block(o, pos, length, end) if length else None
        if blk is None:
            if o + 6 + length > end: return b""
            blk = (length + 6).to_bytes(3, "little") + length.to_bytes(3, "little") + data[pos:pos + length]
        out += blk
        pos += length
        if length == 0: return bytes(out)


if __name__ == "__main__":
    import os
    here = os.path.dirname(os.path.abspath(__file__))
    sys.path.insert(0, os.path.dirname(here))
    from meshlab import Oracle
    level = int(sys.argv[2])
    o = Oracle(sys.argv[1])
    txt = open(os.path.join(here, "..", "..", "SPEC.md"), "rb").read()
    import random
    random.seed(2)
    cases = [("txt200", txt[:200]), ("txt300", txt[:300]), ("zeros4096", bytes(4096)), ("txt5000", txt[:5000]), ("txt40000", txt[:40000]), ("rand2000", bytes(random.randrange(256) for _ in range(2000)))]
    for name, v in cases:
        a = o.encode(v); m = encode(v, level)
        k = next((i for i, (x, y) in enumerate(zip(a, m)) if x != y), None)
        print(name, len(a), len(m), "OK" if a == m else "DIFF at %s" % k)
