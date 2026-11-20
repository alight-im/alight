"""Reference model of the platform LZVN buffer encoder (0x900 bits 14, 0x901 bits 11); run with an
LZVN oracle binary and the hash width to compare."""
import sys

def ld(b, p): return int.from_bytes(b[p:p+4].ljust(4, b"\0"), "little")
def tzb(x): return 4 if x == 0 else ((x & -x).bit_length() - 1) // 8

def encode(src, cap, bits=14):
    n = len(src)
    if cap < 8 or n <= 7: return b""
    end_true = cap
    st = dict(lit=0, dst=bytearray(), dprev=0, pending=None)
    src_end = min(n, 0xffffffff); cur_end = src_end - 8
    dst_end = cap - 8
    v0 = ld(src, 0)
    table = [[[0]*4, [v0]*4] for _ in range(1 << bits)]

    def emit(m):
        b, e, M, D = m["b"], m["e"], m["M"], m["D"]
        out = st["dst"]; o = bytearray(out)
        L = b - st["lit"]; p = st["lit"]
        while L >= 16:
            c = min(L, 271)
            if len(o) + c + 10 >= dst_end: return False
            o += bytes([0xE0, c - 16]); o += src[p:p+c]; p += c; L -= c
        if L >= 4:
            if len(o) + L + 10 >= dst_end: return False
            o.append(0xE0 | L); o += src[p:p+L]; p += L; L = 0
        Mp = min(M, 10 - 2 * L)
        if len(o) + 8 >= dst_end: return False
        rest = M - Mp
        lits = src[p:p+L]
        if D == st["dprev"]:
            o.append(0xF0 | Mp if L == 0 else (L << 6) | ((Mp - 3) << 3) | 6)
            o += lits
        elif D <= 0x5ff:
            o += bytes([(L << 6) | (D >> 8) | ((Mp - 3) << 3), D & 0xff]); o += lits
        elif M <= 0x22 and D < 0x4000 and rest != 0:
            o.append(0xA0 + (L << 3) + ((M - 3) >> 2)); w = ((M - 3) & 3) | (D << 2); o += bytes([w & 0xff, (w >> 8) & 0xff]); o += lits
            rest = 0
            if len(o) >= dst_end: return False
            st["dst"] = o; st["dprev"] = D; st["lit"] = e; return True
        else:
            o.append((L << 6) | ((Mp - 3) << 3) | 7); o += bytes([D & 0xff, D >> 8]); o += lits
        while rest >= 16:
            if len(o) + 2 >= dst_end: return False
            c = min(rest, 271); o += bytes([0xF0, c - 16]); rest -= c
        if rest:
            if len(o) + 1 >= dst_end: return False
            o.append(0xF0 | rest)
        if len(o) >= dst_end: return False
        st["dst"] = o; st["dprev"] = D; st["lit"] = e; return True

    def better(c, best):
        if best is None: return c["K"] > 0 or (c["K"] == 0 and c["e"] > 1)
        return c["K"] > best["K"] or (c["K"] == best["K"] and c["e"] > best["e"] + 1)

    def candidate(cur, D, nk, kcost):
        e = cur + nk
        while nk == 4 and e + 4 < src_end:
            x = ld(src, e) ^ ld(src, e - D); nk = tzb(x); e += nk
        b = cur
        if cur > st["lit"]:
            ref = cur - D
            while b > st["lit"] and ref > 0 and src[b-1] == src[ref-1]:
                b -= 1; ref -= 1
        M = e - b
        return dict(b=b, e=e, M=M, D=D, K=M - kcost(D))

    cur = 0
    stopped = False
    while cur < cur_end:
        vi = ld(src, cur)
        h = ((vi & 0xffffff) * 0x9E3779B1 & 0xffffffff) >> (32 - bits)
        idx, vals = table[h]
        if cur >= st["lit"]:
            best = None
            for k in range(4):
                nk = tzb(vals[k] ^ vi)
                D = cur - idx[k]
                if nk >= 3 and 1 <= D <= 0xffff:
                    c = candidate(cur, D, nk, lambda d: 2 if d < 0x600 else 3)
                    if better(c, best): best = c
            D = st["dprev"]
            if D:
                nk = tzb(ld(src, cur - D) ^ vi)
                if 1 <= D <= 0xffff and nk >= 3:
                    c = candidate(cur, D, nk, lambda d: 1)
                    if better(c, best): best = c
            inc = best if best and best["M"] else None
            pend = st["pending"]
            if inc:
                if pend is None:
                    st["pending"] = inc
                elif pend["e"] > inc["b"]:
                    if inc["K"] > pend["K"]: pend = inc
                    if not emit(pend): stopped = True; break
                    st["pending"] = None
                else:
                    if not emit(pend): stopped = True; break
                    st["pending"] = inc
            elif cur - st["lit"] >= 400:
                if pend is not None:
                    if not emit(pend): stopped = True; break
                    st["pending"] = None
                else:
                    if len(st["dst"]) + 281 >= dst_end: stopped = True; break
                    st["dst"] += bytes([0xE0, 0xFF]) + src[st["lit"]:st["lit"]+271]
                    st["lit"] += 271
                    if len(st["dst"]) >= dst_end: stopped = True; break
        table[h] = [[cur] + idx[:3], [vi] + vals[:3]]
        cur += 1
    # final literals
    o = bytearray(st["dst"]); p = st["lit"]; L = src_end - p; ok = True
    while L >= 16:
        c = min(L, 271)
        if len(o) + c + 10 >= dst_end: ok = False; break
        o += bytes([0xE0, c - 16]) + src[p:p+c]; p += c; L -= c
    if ok and L:
        if len(o) + L + 10 >= dst_end: ok = False
        else: o.append(0xE0 | L); o += src[p:p+L]
    if not ok or len(o) >= dst_end: return b""
    if len(o) + 8 <= end_true: o += bytes([6, 0, 0, 0, 0, 0, 0, 0])
    return bytes(o)

if __name__ == "__main__":
    sys.path.insert(0, __file__.rsplit("/", 2)[0])
    from meshlab import Oracle
    import random
    o = Oracle(sys.argv[1]); bits = int(sys.argv[2]); random.seed(3)
    txt = open(__file__.rsplit("/", 3)[0] + "/SPEC.md", "rb").read()
    cases = [("txt%d" % k, txt[:k]) for k in (7, 8, 17, 100, 200, 4096, 65536, 200000)]
    cases += [("zeros%d" % k, bytes(k)) for k in (17, 100, 4096, 70000)]
    cases += [("rand", bytes(random.randrange(256) for _ in range(5000))), ("ls", open("/bin/ls", "rb").read()[:100000])]
    for name, v in cases:
        a = o.encode(v)
        m = encode(v, len(v) * 2 + 65536, bits)
        print(name, len(a), len(m), "OK" if m == a else "DIFF at %s" % next((i for i, (x, y) in enumerate(zip(a, m)) if x != y), None))
