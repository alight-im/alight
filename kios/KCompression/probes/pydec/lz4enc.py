"""Reference model of the platform LZ4 sequence encoder (raw 0x101 output); run with an
LZ4-raw oracle binary to compare."""
import sys
MARGIN, LOOP = 128, 8

def h(w): return ((w * 2654435761) & 0xffffffff) >> 20
def ld(b, p): return int.from_bytes(b[p:p+4].ljust(4, b"\0"), "little")

def store_length(out, L):
    while L >= 255:
        out.append(255); L -= 255
    out.append(L)

def encode_2gb(src, cap):
    """Returns (bytes, consumed) per the hash-probe encoder; None on failure."""
    n = len(src)
    out = bytearray()
    end = cap - MARGIN
    s = 0
    src_end = n - MARGIN
    table = [(0x80000000, 0)] * 4096
    while len(out) < end:
        mb = s
        found = None
        while mb < src_end:
            pos = mb
            ws = [ld(src, pos + k) for k in range(5)]
            hs = [h(w) for w in ws]
            ents = [None] * 5
            def probe(k):
                ents[k] = table[hs[k]]
                table[hs[k]] = (pos + k, ws[k])
            def hit(k):
                c_off, m = ents[k]
                dist = ((pos + k) - c_off) & 0xffffffff
                return ws[k] == m and 0 < dist < 0x10000, dist
            probe(0)
            for k in range(5):
                if k < 4: probe(k + 1)
                ok, dist = hit(k)
                if ok:
                    found = (pos + k, dist); break
            if found: break
            mb += 5
        if not found:
            rem = n - s
            if rem < 15:
                out.append(rem << 4)
            else:
                out.append(0xf0); store_length(out, rem - 15)
                if len(out) + rem >= end: return None
            out += src[s:]
            return bytes(out)
        mbeg, dist = found
        mend = mbeg + 4
        ref = mend - dist
        while True:
            k = 0
            while k < LOOP and mend + k < n and src[ref + k] == src[mend + k]: k += 1
            if k < LOOP:
                mend += k; break
            mend += LOOP; ref += LOOP
            if mend >= src_end: break
        lo = max(dist, s)
        rb = mbeg - dist
        while mbeg > lo and src[rb - 1] == src[mbeg - 1]:
            mbeg -= 1; rb -= 1
        L, M = mbeg - s, mend - mbeg - 4
        out.append(min(L, 15) << 4 | min(M, 15))
        if L >= 15:
            store_length(out, L - 15)
            if len(out) + L >= end: return None
        out += src[s:mbeg]
        out += dist.to_bytes(2, "little")
        if M >= 15: store_length(out, M - 15)
        s = mend
    return None

if __name__ == "__main__":
    sys.path.insert(0, __file__.rsplit("/", 2)[0])
    from meshlab import Oracle
    import random
    o = Oracle(sys.argv[1]); random.seed(3)
    txt = open(__file__.rsplit("/", 3)[0] + "/SPEC.md", "rb").read()
    cases = [("txt%d" % k, txt[:k]) for k in (1, 17, 100, 200, 4096, 65536, 200000)]
    cases += [("zeros%d" % k, bytes(k)) for k in (17, 100, 4096, 70000)]
    cases += [("rand", bytes(random.randrange(256) for _ in range(5000))), ("ls", open("/bin/ls", "rb").read()[:100000])]
    for name, v in cases:
        a = o.encode(v)
        m = encode_2gb(v, len(v) * 2 + 65536)
        print(name, len(a), len(m) if m else None, "OK" if m == a else "DIFF at %s" % next((i for i, (x, y) in enumerate(zip(a, m or b"")) if x != y), None))
