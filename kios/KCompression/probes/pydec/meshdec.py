"""Reference decoder for LZMESH streams: raw, constant and Huffman
sub-streams, the eight-lane side bitstream and the token/match engine."""


class MeshError(Exception):
    pass


def le16(b, o):
    return b[o] | b[o + 1] << 8


def le32(b, o):
    return b[o] | b[o + 1] << 8 | b[o + 2] << 16 | b[o + 3] << 24


class Lanes:
    """Eight interleaved LSB-first bit readers over the side bitstream. Bits
    past the region read through to the following stream bytes."""

    def __init__(self, src, start, end):
        region = src[start:end]
        self.data = src[start:]
        self.limit = (end - start) * 8
        n = len(region)
        if n == 0:
            self.pos = [0] * 8
            return
        k = region[-1] >> 3
        if not 1 <= k <= 23:
            raise MeshError("lane table width")
        table = max(4, (7 * k + 12) >> 3)
        body = n - table
        if body <= 0:
            raise MeshError("lane table size")
        bits = int.from_bytes(region[body:], "little")
        starts, total = [0], 0
        for i in range(7):
            total += (bits >> (i * k)) & ((1 << k) - 1)
            if total > body:
                raise MeshError("lane start")
            starts.append(total)
        self.body = body
        self.pos = [s * 8 for s in starts]

    def check(self):
        if any(p > self.limit for p in self.pos):
            raise MeshError("lane overrun")

    def peek(self, lane, count):
        p = self.pos[lane]
        chunk = self.data[p >> 3:(p >> 3) + 4]
        return (int.from_bytes(chunk, "little") >> (p & 7)) & ((1 << count) - 1)

    def read(self, lane, count):
        value = 0
        for i in range(count):
            p = self.pos[lane] + i
            byte = self.data[p >> 3] if (p >> 3) < len(self.data) else 0
            value |= ((byte >> (p & 7)) & 1) << i
        self.pos[lane] += count
        return value


def fetch(mode, data, pos, limit, count, lanes):
    if mode == 0:
        if pos + count > limit:
            raise MeshError("raw stream overrun")
        return data[pos:pos + count], pos + count
    if mode == 1:
        if pos >= limit:
            raise MeshError("constant stream overrun")
        return bytes([data[pos]]) * count, pos + 1
    if mode == 2:
        if lanes.limit == 0:
            raise MeshError("huffman without side bitstream")
        return huffman_stream(lanes, count), pos
    raise MeshError("stream mode")


def huffman_table(lengths):
    """Canonical code over the given lengths: returns (maxlen, table) where
    table maps the next maxlen bits (LSB first) to (symbol, length)."""
    order = sorted((l, s) for s, l in enumerate(lengths) if l)
    if not order:
        raise MeshError("empty code")
    maxlen = order[-1][0]
    if maxlen > 10:
        raise MeshError("code length")
    table = [None] * (1 << maxlen)
    code = 0
    for l, sym in order:
        rev = int(f"{code >> (16 - l):0{l}b}"[::-1], 2)
        for fill in range(rev, 1 << maxlen, 1 << l):
            table[fill] = (sym, l)
        code += 1 << (16 - l)
    if code != 1 << 16:
        raise MeshError("incomplete code")
    return maxlen, table


def huffman_symbols(lanes, lengths, count):
    maxlen, table = huffman_table(lengths)
    lanes.check()
    out = bytearray()
    for i in range(count):
        lane = i & 7
        sym, l = table[lanes.peek(lane, maxlen)]
        lanes.pos[lane] += l
        out.append(sym)
    return bytes(out)


def huffman_stream(lanes, count):
    lanes.check()
    pre = [lanes.read(0, 3) for _ in range(11)]
    mask = lanes.read(0, 32)
    if mask == 0:
        raise MeshError("empty symbol mask")
    groups = [g for g in range(32) if mask >> g & 1]
    packed = huffman_symbols(lanes, pre, 8 * len(groups))
    lengths = [0] * 256
    for i, g in enumerate(groups):
        lengths[8 * g:8 * g + 8] = packed[8 * i:8 * i + 8]
    return huffman_symbols(lanes, lengths, count)


def decode(src, dst_size, segments=None):
    """`segments`, when a list, receives each compressed segment's streams."""
    out = bytearray()
    cache = [1, 1, 1, 1]
    pos = 0
    while True:
        if pos >= len(src):
            raise MeshError("missing terminator")
        kind = src[pos]
        if kind == 0xFF:
            return bytes(out)
        if pos + 5 > len(src):
            raise MeshError("short header")
        usize = le32(src, pos + 1)
        if usize < 1:
            raise MeshError("empty segment")
        if kind == 0:
            take = min(usize, dst_size - len(out), len(src) - pos - 5)
            out += src[pos + 5:pos + 5 + take]
            pos += 5 + take
            if len(out) >= dst_size:
                return bytes(out)
            continue
        if kind != 1 or pos + 9 > len(src):
            raise MeshError("segment kind")
        off_a, off_b = le16(src, pos + 5), le16(src, pos + 7)
        if off_a < 9 or off_a > off_b or usize <= off_b or pos + off_b + 11 > len(src):
            raise MeshError("segment offsets")
        h = pos + off_b
        modes, ntok, next_, nlit, ndist = (le16(src, h + 2 * i) for i in range(5))
        lanes = Lanes(src, pos + off_a, pos + off_b)
        spos, limit = pos + 9, pos + off_a
        lits, spos = fetch(modes & 7, src, spos, limit, nlit, lanes)
        toks, spos = fetch((modes >> 3) & 7, src, spos, limit, ntok, lanes)
        exts, spos = fetch((modes >> 6) & 7, src, spos, limit, next_, lanes)
        dbytes, spos = fetch((modes >> 9) & 7, src, spos, limit, ndist, lanes)
        lanes.check()
        dists = []
        for j, d in enumerate(dbytes):
            n = d >> 3
            extra = lanes.read(j & 7, n)
            dists.append(((8 << n) | (d & 7)) + (extra << 3) - 7)
        if segments is not None:
            segments.append({"modes": modes, "lits": bytes(lits), "toks": bytes(toks), "exts": bytes(exts),
                             "dcodes": bytes(dbytes), "dists": list(dists), "usize": usize,
                             "segment": bytes(src[pos:pos + off_b + 10]), "start": len(out)})
        end = min(len(out) + usize, dst_size)
        li = ei = di = 0
        if not out:
            out.append(lits[0]); li = 1
        for tok in toks:
            def ext(base, mask):
                nonlocal ei
                if base != mask:
                    return base
                v = exts[ei]; ei += 1
                if v == 0xFF:
                    v = le32(exts, ei); ei += 4
                return mask + v
            nl = ext(tok >> 6, 3)
            if tok & 0x20:
                ln = ext(tok & 31, 31) + 2
                dist = dists[di]; di += 1
                cache = [dist] + cache[:3]
            else:
                ln = ext(tok & 7, 7) + 2
                idx = (tok >> 3) & 3
                dist = cache[idx]
                cache = [dist] + cache[:idx] + cache[idx + 1:]
            out += lits[li:li + nl]; li += nl
            if dist > len(out):
                raise MeshError("distance")
            for _ in range(ln):
                out.append(out[-dist])
            if len(out) >= end:
                del out[end:]
                if end == dst_size:
                    return bytes(out)
                break
        else:
            raise MeshError("tokens exhausted")
        if li != nlit or ei != next_ or di != ndist:
            raise MeshError("stream not consumed")
        pos = h + 10
