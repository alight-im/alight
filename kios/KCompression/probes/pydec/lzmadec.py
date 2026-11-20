"""LZMA2 decoder recording tokens: ('L', pos) / ('M', pos, len, dist0) / ('R', pos, len, rep) / ('S', pos)."""
class RC:
    def __init__(s, b): s.b = b; s.i = 1; s.range = 0xFFFFFFFF; s.code = int.from_bytes(b[1:5], "big"); s.i = 5
    def norm(s):
        if s.range < 1 << 24:
            s.range = (s.range << 8) & 0xFFFFFFFF; s.code = ((s.code << 8) | (s.b[s.i] if s.i < len(s.b) else 0)) & 0xFFFFFFFF; s.i += 1
    def bit(s, p, i):
        bound = (s.range >> 11) * p[i]
        if s.code < bound: s.range = bound; p[i] += (2048 - p[i]) >> 5; r = 0
        else: s.code -= bound; s.range -= bound; p[i] -= p[i] >> 5; r = 1
        s.norm(); return r
    def direct(s, n):
        r = 0
        for _ in range(n):
            s.range >>= 1; t = 1 if s.code >= s.range else 0
            if t: s.code -= s.range
            r = (r << 1) | t; s.norm()
        return r
def tree(rc, p, base, bits):
    m = 1
    for _ in range(bits): m = (m << 1) | rc.bit(p, base + m)
    return m - (1 << bits)
def rtree(rc, p, base, bits):
    m = 1; r = 0
    for i in range(bits):
        b = rc.bit(p, base + m); m = (m << 1) | b; r |= b << i
    return r
class Model:
    def __init__(s):
        P = lambda n: [1024] * n
        s.is_match = P(12 * 16); s.is_rep = P(12); s.r0 = P(12); s.r1 = P(12); s.r2 = P(12); s.r0l = P(12 * 16)
        s.lit = P(0x300 * 8); s.slot = P(4 * 64); s.spec = P(115); s.align = P(16)
        s.ml = [P(1), P(1), P(16 * 8), P(16 * 8), P(256)]; s.rl = [P(1), P(1), P(16 * 8), P(16 * 8), P(256)]
        s.state = 0; s.reps = [0, 0, 0, 0]
def length(rc, L, ps):
    if rc.bit(L[0], 0) == 0: return tree(rc, L[2], ps * 8, 3)
    if rc.bit(L[1], 0) == 0: return 8 + tree(rc, L[3], ps * 8, 3)
    return 16 + tree(rc, L[4], 0, 8)
def decode(stream):
    out = bytearray(); toks = []; m = None; i = 0
    while True:
        c = stream[i]
        if c == 0: return bytes(out), toks
        if c < 0x80:
            n = (stream[i+1] << 8 | stream[i+2]) + 1; out += stream[i+3:i+3+n]; i += 3 + n; toks.append(("U", n)); continue
        usize = ((c & 0x1F) << 16 | stream[i+1] << 8 | stream[i+2]) + 1; csize = (stream[i+3] << 8 | stream[i+4]) + 1
        j = i + 5
        if c >= 0xC0: j += 1
        if c >= 0xA0 or m is None:
            keep = m.reps if m else [0]*4
            m = Model()
        rc = RC(stream[j:j+csize]); end = len(out) + usize
        toks.append(("C", c, usize, csize))
        while len(out) < end:
            pos = len(out); ps = pos & 3; st = m.state
            if rc.bit(m.is_match, st * 16 + ps) == 0:
                prev = out[-1] if out else 0; base = (prev >> 5) * 0x300
                if st < 7: sym = tree(rc, m.lit, base, 8)
                else:
                    mb = out[pos - m.reps[0] - 1]; sym = 1
                    while sym < 0x100:
                        mbit = (mb >> 7) & 1; mb <<= 1
                        b = rc.bit(m.lit, base + 0x100 + (mbit << 8) + sym); sym = (sym << 1) | b
                        if mbit != b:
                            while sym < 0x100: sym = (sym << 1) | rc.bit(m.lit, base + sym)
                            break
                    sym &= 0xFF
                out.append(sym); toks.append(("L", pos)); m.state = 0 if st < 4 else (st - 3 if st < 10 else st - 6); continue
            if rc.bit(m.is_rep, st):
                if rc.bit(m.r0, st) == 0:
                    if rc.bit(m.r0l, st * 16 + ps) == 0:
                        out.append(out[pos - m.reps[0] - 1]); toks.append(("S", pos)); m.state = 9 if st < 7 else 11; continue
                    k = 0
                else:
                    if rc.bit(m.r1, st) == 0: k = 1
                    else: k = 2 + rc.bit(m.r2, st)
                    d = m.reps[k]; del m.reps[k]; m.reps.insert(0, d)
                ln = length(rc, m.rl, ps) + 2; toks.append(("R", pos, ln, k)); m.state = 8 if st < 7 else 11
            else:
                ln = length(rc, m.ml, ps) + 2; ds = min(ln - 2, 3)
                slot = tree(rc, m.slot, ds * 64, 6)
                if slot < 4: d = slot
                else:
                    fb = (slot >> 1) - 1; d = (2 | (slot & 1)) << fb
                    if slot < 14: d += rtree(rc, m.spec, d - slot - 1, fb)
                    else: d += rc.direct(fb - 4) << 4; d += rtree(rc, m.align, 0, 4)
                m.reps = [d] + m.reps[:3]; toks.append(("M", pos, ln, d)); m.state = 7 if st < 7 else 10
            dist = m.reps[0] + 1
            for _ in range(ln): out.append(out[-dist])
        i = j + csize
