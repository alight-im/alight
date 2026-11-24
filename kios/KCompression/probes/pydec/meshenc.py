"""Reference encoder pieces for LZMESH: Huffman code lengths, sub-stream
modes, side-bitstream lanes and segment assembly."""


def huffman_lengths(counts, alphabet, max_length, total):
    """Length-limited code lengths: two-queue Huffman over counts sorted
    ascending (stable radix sort on count bytes), flattening small counts and
    retrying until no leaf is deeper than the limit."""
    c = [counts[s] & 0xFFFFFFFF for s in range(alphabet)] + [0] * (512 - alphabet)
    order = [s for s in range(alphabet) if c[s]]
    n = len(order)
    if n != 1 and n:
        merged = 0
        for s in order:
            merged |= c[s]
        shifts = [0] + [8 * i for i in (1, 2, 3) if merged >> (8 * i)]
        for shift in shifts:
            buckets = [0] * 257
            for s in order:
                buckets[((c[s] >> shift) & 0xFF) + 1] = (buckets[((c[s] >> shift) & 0xFF) + 1] + 1) & 0xFF
            for b in range(1, 257):
                buckets[b] = (buckets[b] + buckets[b - 1]) & 0xFF
            placed = [0] * max(n, 256)
            for s in list(order):
                b = (c[s] >> shift) & 0xFF
                placed[buckets[b]] = s
                buckets[b] = (buckets[b] + 1) & 0xFF
            order = placed[:n] if n < 256 else placed
    limit = min((n.bit_length() if n else 0) + 2, max_length)
    floor = (total >> limit) + 1
    while True:
        for s in order:
            if c[s] < floor:
                c[s] = floor
            else:
                break
        weights = dict((s, c[s]) for s in range(alphabet))
        weights[511] = 0xFFFFFFFF
        leaves = order + [511]
        children = {}
        leaf, nxt, new = 0, 256, 256
        while leaf < n:
            pair = []
            for _ in range(2):
                weights.setdefault(new, 0xFFFFFFFF)
                weights[new] = 0xFFFFFFFF if nxt == new else weights[new]
                lw = weights[leaves[leaf]]
                iw = weights[nxt]
                if lw > iw:
                    pair.append(nxt); nxt += 1
                else:
                    pair.append(leaves[leaf]); leaf += 1
            weights[new] = (weights[pair[0]] + weights[pair[1]]) & 0xFFFFFFFF
            children[new] = pair
            new += 1
        while nxt + 2 <= new:
            children[new] = [nxt, nxt + 1]
            new += 1
            nxt += 2
        root = nxt
        depth = {root: 0}
        ok = True
        node = root
        while node > 255:
            d = depth[node]
            if d >= limit:
                ok = False
                break
            for child in children[node]:
                depth[child] = d + 1
            node -= 1
        if ok:
            return [depth.get(s, 0) if c[s] or s in depth else 0 for s in range(alphabet)]
        floor <<= 1


def canonical_codes(lengths):
    """Returns per-symbol (reversed code, length) for the LSB-first reader."""
    order = sorted((l, s) for s, l in enumerate(lengths) if l)
    codes = {}
    code = 0
    for l, s in order:
        codes[s] = (int(f"{code >> (16 - l):0{l}b}"[::-1], 2), l)
        code += 1 << (16 - l)
    if code != 1 << 16:
        raise ValueError("incomplete code")
    return codes


class Lanes:
    """Eight lane buffers written the way the platform writes them: each
    write clears every bit at or above its start position (within an 8-byte
    window) and stores the whole value, then advances by the coded length;
    bits a write leaves above the new position survive until the next write."""

    def __init__(self):
        self.buf = [bytearray(64) for _ in range(8)]
        self.pos = [0] * 8

    def write(self, lane, value, advance):
        p = self.pos[lane]
        buf = self.buf[lane]
        byte, shift = p >> 3, p & 7
        if byte + 8 > len(buf):
            buf.extend(bytes(byte + 64 - len(buf)))
        low = int.from_bytes(buf[byte:byte + 4], "little") & ((1 << shift) - 1)
        word = ((value << shift) + low) & ((1 << 64) - 1)
        buf[byte:byte + 8] = word.to_bytes(8, "little")
        self.pos[lane] = p + advance

    def put(self, lane, value, count):
        self.write(lane, value, count)

    def total_bits(self):
        return sum(self.pos)

    def snapshot(self):
        return list(self.pos)

    def restore(self, snap):
        """Rolls back positions only: bytes a rejected attempt wrote above the
        restored positions stay in the buffers (and can surface in padding)."""
        self.pos = list(snap)

    def lane_bytes(self, lane):
        return bytes(self.buf[lane][:(self.pos[lane] + 7) >> 3])


def huffman_symbols(lanes, lengths, data):
    codes = canonical_codes(lengths)
    for i, sym in enumerate(data):
        code, l = codes[sym]
        lanes.write(i & 7, l << 12 | code, l)


def append_stream(lanes, data):
    """Returns (mode, stored bytes). Mode 0 raw, 1 constant, 2 Huffman."""
    count = len(data)
    if count == 0:
        return 0, b""
    counts = [0] * 256
    for b in data:
        counts[b] += 1
    if counts[data[0]] == count:
        return 1, bytes(data[:1])
    if count * 8 <= count + 73:
        return 0, bytes(data)
    snap = lanes.snapshot()
    before = lanes.total_bits()
    lengths = huffman_lengths(counts, 256, 10, count)
    groups = 0
    packed = []
    for g in range(32):
        group = lengths[8 * g:8 * g + 8]
        if any(group):
            groups |= 1 << g
            packed += group
    pcounts = [0] * 11
    for v in packed:
        pcounts[v] += 1
    if pcounts[packed[0]] == len(packed):
        pre = [0] * 11
        pre[packed[0]] = 1
        pre[1 if packed[0] == 0 else 0] = 1
    else:
        pre = huffman_lengths(pcounts, 11, 5, len(packed))
    for v in pre:
        lanes.put(0, v, 3)
    lanes.put(0, groups, 32)
    huffman_symbols(lanes, pre, packed)
    huffman_symbols(lanes, lengths, data)
    if lanes.total_bits() - before >= count * 8:
        lanes.restore(snap)
        return 0, bytes(data)
    return 2, b""


def lane_region(lanes):
    """Concatenated lanes plus the start table: seven k-bit lane lengths
    (k = bit width of the OR of all eight lengths) in max(4, (7k + 12) / 8)
    bytes, the last byte also carrying k << 3."""
    if lanes.total_bits() == 0:
        return b""
    blobs = [lanes.lane_bytes(lane) for lane in range(8)]
    merged = 0
    for b in blobs:
        merged |= len(b)
    k = merged.bit_length()
    size = max(4, (7 * k + 12) >> 3)
    table = 0
    for i in range(7):
        table |= len(blobs[i]) << (i * k)
    table_bytes = bytearray(table.to_bytes(size + 4, "little")[:size])
    table_bytes[-1] |= k << 3
    return b"".join(blobs) + bytes(table_bytes)


def assemble_segment(usize, lits, toks, exts, dcodes, dists):
    lanes = Lanes()
    modes = 0
    stored = b""
    for index, stream in enumerate((lits, toks, exts, dcodes)):
        mode, raw = append_stream(lanes, stream)
        modes |= mode << (3 * index)
        stored += raw
    for j, (code, dist) in enumerate(zip(dcodes, dists)):
        n = code >> 3
        extra = (dist + 7 - ((8 << n) | (code & 7))) >> 3
        lanes.write(j & 7, 1 << n | extra, n)
    region = lane_region(lanes)
    off_a = 9 + len(stored)
    off_b = off_a + len(region)
    header = b"".join(v.to_bytes(2, "little") for v in (modes, len(toks), len(exts), len(lits), len(dcodes)))
    return (bytes([1]) + usize.to_bytes(4, "little") + off_a.to_bytes(2, "little") + off_b.to_bytes(2, "little")
            + stored + region + header)


# ---------------------------------------------------------------------------
# Parser and stream framing

M64 = (1 << 64) - 1
K7 = 0x995D97CB4C1DB100      # 8-byte hash multiplier (low byte zero: 7 bytes)
K5 = 0x97CB4C1DB1000000      # low 3 bytes zero: 5 bytes
K3 = 0x3779B100              # 32-bit, low byte zero: 3 bytes
MAX_DISTANCE = [0, 0, 0, 4096, 65536, 1048576, 1 << 31]


class Encoder:
    def __init__(self, src, level):
        self.src = src
        self.n = len(src)
        self.level = level
        self.out = bytearray()
        self.lits = bytearray([src[0]]) if src else bytearray()
        self.toks = bytearray()
        self.exts = bytearray()
        self.dcodes = bytearray()
        self.dists = []
        self.recent = [1] * 8 + [0]           # X[0..8]; X[4..7] are the recent distances
        self.saved = [1] * 8 + [1]
        self.budget_base = 0x4000
        self.budget = 0x4000
        self.segment_start = 0
        self.flush_at = 0x4000
        self.lit_start = 1
        self.failed = False

    def u32(self, p):
        return int.from_bytes(self.src[p:p + 4].ljust(4, b"\0"), "little")

    def u64(self, p):
        return int.from_bytes(self.src[p:p + 8].ljust(8, b"\0"), "little")

    def extend(self, a, b, start):
        """Match length between positions a and b, comparing from `start`
        (8 bytes at a time while 8 more bytes lie before the end, then byte by byte)."""
        n = self.n
        length = start
        remaining = n - a
        while length + 8 <= remaining:
            x = self.u64(a + length) ^ self.u64(b + length)
            if x:
                return length + ((x & -x).bit_length() - 1) // 8
            length += 8
        while length < remaining and self.src[a + length] == self.src[b + length]:
            length += 1
        return length

    def emit_ext(self, value):
        self.exts.append(min(value, 255))
        self.budget -= 1
        if value >= 255:
            self.exts += value.to_bytes(4, "little")
            self.budget -= 4

    def emit(self, start, length, code):
        """code > 0: new distance; 0, -1, -2: recent distance 0, 1, 2."""
        slot = 4 if code > 0 else -code
        self.recent[8] = code
        chosen = self.recent[slot + 4]
        self.recent[slot + 1:slot + 5] = self.recent[slot:slot + 4]
        self.recent[4] = chosen
        run = start - self.lit_start
        self.lits += self.src[self.lit_start:start]
        self.budget -= run
        self.lit_start = start + length
        if code > 0:
            v = code + 7
            nb = v.bit_length() - 4
            self.dcodes.append((v & 7) | nb << 3)
            self.dists.append(code)
            self.budget -= 5
            mask = 31
        else:
            mask = 7
        if run >= 3:
            self.emit_ext(run - 3)
            run = 3
        field = length - 2
        if field >= mask:
            self.emit_ext(field - mask)
            field = mask
        self.toks.append(run << 6 | slot << 3 | field)
        self.budget -= 1
        cap = self.budget if max(len(self.toks), len(self.exts)) < 0x4000 else 0
        self.flush_at = cap + self.lit_start

    # -- segment framing ---------------------------------------------------

    def flush(self, end):
        if end > self.lit_start:
            run = end - self.lit_start
            self.lits += self.src[self.lit_start:end]
            self.budget -= run
            if run >= 3:
                self.emit_ext(run - 3)
                token = 0xC0
            else:
                token = run << 6
            self.toks.append(token)
            self.budget -= 1
            self.lit_start = end + 2
        usize = end - self.segment_start
        segment = assemble_segment(usize, bytes(self.lits), bytes(self.toks), bytes(self.exts),
                                   bytes(self.dcodes), self.dists)
        off_b = int.from_bytes(segment[7:9], "little")
        if usize <= off_b:
            self.out += bytes([0]) + usize.to_bytes(4, "little") + self.src[self.segment_start:end]
            self.recent = list(self.saved)
        else:
            self.out += segment
            self.saved = list(self.recent)
        nb = min(self.budget_base * 2, 0xF3F0)
        self.budget_base = self.budget = nb
        self.lits, self.toks, self.exts, self.dcodes, self.dists = bytearray(), bytearray(), bytearray(), bytearray(), []
        self.segment_start = end
        self.flush_at = nb + end
        self.lit_start = end

    def finish(self):
        self.flush(self.n)
        if len(self.out) > self.n:
            self.out = bytearray([0]) + self.n.to_bytes(4, "little") + self.src
        self.out.append(0xFF)
        return bytes(self.out)

    def budget_flush_end(self):
        width = max(len(self.toks), len(self.exts))
        extra = self.budget if self.budget > 39 and width < 0x4000 else 0
        return self.lit_start + extra


def encode(src, level):
    src = bytes(src)
    if level not in (0, 1, 5, 9):
        return b""
    if not src:
        return bytes([0xFF])
    e = Encoder(src, level)
    n = len(src)
    bits = min(21 if level >= 9 else 18, (n + 1).bit_length() + 4)
    shift = 64 - bits
    table = [0] * (1 << bits)
    table3 = [0] * 4096
    K6 = 0x5D97CB4C1DB10000
    h7 = lambda x: ((x * K7) & M64) >> shift
    h6 = lambda x: ((x * K6) & M64) >> shift
    h5 = lambda x: ((x * K5) & M64) >> shift
    h3 = lambda x: ((x & 0xFFFFFFFF) * K3 & 0xFFFFFFFF) >> 20
    u16 = lambda p: int.from_bytes(src[p:p + 2], "little")
    cost = lambda d: 0 if d == 0 else (d + 7).bit_length() + 4
    st = {"cur": 1, "ins": 0}

    def insert3(p):
        x = e.u64(p)
        table3[h3(x)] = p
        table[h5(x)] = p
        table[h7(x)] = p

    def candidate3(pos, x, k7, k5, k3, c7, c5, c3):
        """Best of the 7-, 5- and 3-byte candidates: (length, distance)."""
        if (e.u64(c7) ^ x) & 0x00FFFFFFFFFFFFFF == 0:
            return e.extend(pos, c7, 7), pos - c7
        if (e.u64(c5) ^ x) & 0xFFFFFFFFFF == 0:
            length, dist = e.extend(pos, c5, 5), pos - c5
            return (length, dist) if dist < MAX_DISTANCE[min(length, 6)] else (0, dist)
        if (e.u64(c3) ^ x) & 0xFFFFFF == 0:
            length, dist = e.extend(pos, c3, 3), pos - c3
            return (length, dist) if dist < MAX_DISTANCE[min(length, 6)] else (0, dist)
        return 0, 0

    def repeats(cur, r, first_mask):
        a = e.u32(cur)
        if (a ^ e.u32(cur - r[4])) & 0xFFFF == 0:
            return e.extend(cur, cur - r[4], 2), 0
        if first_mask and a == e.u32(cur - r[5]):
            return e.extend(cur, cur - r[5], 4), -1
        if first_mask and a == e.u32(cur - r[6]):
            return e.extend(cur, cur - r[6], 4), -2
        return 0, 0

    def backward(cur, length, dist):
        """Extends a found match backwards over pending literals."""
        if cur >= dist + 8 and cur - e.lit_start >= 1:
            x = e.u64(cur - 8) ^ e.u64(cur - 8 - dist)
            if x >> 56 == 0:
                nb = min((64 - (x | 1).bit_length()) // 8, cur - e.lit_start)
                return cur - nb, length + nb, True
        return cur, length, False

    def miss(cur):
        st["ins"] = cur + ((cur - e.lit_start) >> 8)
        return st["ins"] + 1

    def step5(cur, full_lazy):
        length, code = repeats(cur, e.recent, True)
        if length:
            e.emit(cur, length, code)
            return cur + length
        word_here = e.u64(cur)
        k7, k5, k3 = h7(word_here), h5(word_here), h3(word_here)
        c7, c5, c3 = table[k7], table[k5], table3[k3]
        st["ins"] += 1
        if st["ins"] < cur:
            while st["ins"] < cur:
                insert3(st["ins"]); st["ins"] += 1
            st["ins"] = cur
        table3[k3] = cur; table[k5] = cur; table[k7] = cur
        length, dist = candidate3(cur, word_here, k7, k5, k3, c7, c5, c3)
        if length == 0:
            return miss(cur)
        start, length, moved = backward(cur, length, dist)
        if moved or length > 39:
            e.emit(start, length, dist)
            return start + length
        costd = cost(dist)
        r0 = e.recent[4]
        nxt = cur + 1
        if u16(nxt) == u16(nxt - r0):
            l2 = e.extend(nxt, nxt - r0, 2)
            if l2 and (length - l2) * 4 + 4 < costd:
                e.emit(nxt, l2, 0)
                return nxt + l2
        after = None
        if full_lazy:
            word_next = e.u64(nxt)
            q7, q5, q3 = h7(word_next), h5(word_next), h3(word_next)
            d7, d5, d3 = table[q7], table[q5], table3[q3]
            after = st["ins"] + 1
            if after < nxt:
                for p in range(st["ins"] + 1, cur + 1):
                    insert3(p)
                after = nxt
            table3[q3] = nxt; table[q5] = nxt; table[q7] = nxt
            l2, d2 = candidate3(nxt, word_next, q7, q5, q3, d7, d5, d3)
            if l2 and cost(d2) + (length - l2) * 4 + 4 < costd:
                st["ins"] = after
                e.emit(nxt, l2, d2)
                return nxt + l2
        else:
            word_after = e.u64(nxt)
            c = table[h7(word_after)]
            if (e.u64(c) ^ word_after) & 0x00FFFFFFFFFFFFFF == 0:
                d2 = nxt - c
                l2 = e.extend(nxt, c, 7)
                if l2 and cost(d2) + (length - l2) * 4 + 4 < costd:
                    e.emit(nxt, l2, d2)
                    return nxt + l2
        nxt2 = cur + 2
        if (e.u32(nxt2) ^ e.u32(nxt2 - r0)) & 0xFFFFFF == 0:
            l3 = e.extend(nxt2, nxt2 - r0, 3)
            if l3 and (length - l3) * 4 + 8 < costd:
                if after is not None:
                    st["ins"] = after
                e.emit(nxt2, l3, 0)
                return nxt2 + l3
        if after is not None:
            st["ins"] = after
        e.emit(cur, length, dist)
        return cur + length

    def step1(cur):
        length, code = repeats(cur, e.recent, False)
        if length:
            e.emit(cur, length, code)
            return cur + length
        x = e.u64(cur)
        k = h6(x)
        c = table[k]
        st["ins"] += 1
        if st["ins"] < cur:
            while st["ins"] < cur:
                table[h6(e.u64(st["ins"]))] = st["ins"]; st["ins"] += 1
            st["ins"] = cur
        table[k] = cur
        if (e.u64(c) ^ x) & 0xFFFFFFFFFFFF:
            return miss(cur)
        dist = cur - c
        length = e.extend(cur, c, 6)
        if length == 0:
            return miss(cur)
        start, length, _ = backward(cur, length, dist)
        e.emit(start, length, dist)
        return start + length

    cur = 1
    while True:
        if cur + 9 > n:
            break
        if level == 0:
            cur = e.budget + e.lit_start
        else:
            while True:
                cur = step1(cur) if level == 1 else step5(cur, level == 9)
                if not (cur < e.flush_at and cur + 9 <= n):
                    break
        if cur + 9 > n:
            break
        e.flush(e.budget_flush_end())
    return e.finish()
