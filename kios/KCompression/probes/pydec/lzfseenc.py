"""Reference model of the platform LZFSE buffer encoder (0x801, 0x802, 0x891); run with an LZFSE
oracle binary and the algorithm value in hex to compare."""
import sys, struct
sys.path.insert(0, __file__.rsplit("/", 1)[0])
import lzvnenc

L_BASE = list(range(16)) + [16, 20, 28, 60]; L_EXTRA = [0]*16 + [2, 3, 5, 8]
M_BASE = list(range(16)) + [16, 24, 56, 312]; M_EXTRA = [0]*16 + [3, 5, 8, 11]
D_EXTRA = [i // 4 for i in range(64)]
D_BASE = [0, 1, 2, 3, 4, 6, 8, 10, 12, 16, 20, 24, 28, 36, 44, 52, 60, 76, 92, 108, 124, 156, 188, 220, 252, 316,
          380, 444, 508, 636, 764, 892, 1020, 1276, 1532, 1788, 2044, 2556, 3068, 3580, 4092, 5116, 6140, 7164, 8188,
          10236, 12284, 14332, 16380, 20476, 24572, 28668, 32764, 40956, 49148, 57340, 65532, 81916, 98300, 114684,
          131068, 163836, 196604, 229372]

def sym(base, v):
    s = 0
    while s + 1 < len(base) and base[s + 1] <= v: s += 1
    return s

def clz32(x): return 32 - x.bit_length()

def normalize(nstates, t):
    s_count = sum(t); remaining = nstates; max_f = 0; max_s = 0
    shift = clz32(nstates) - 1
    step = 0 if s_count == 0 else (1 << 31) // s_count
    freq = []
    for i, c in enumerate(t):
        f = ((((c * step) & 0xffffffff) >> shift) + 1) >> 1
        if f == 0 and c: f = 1
        freq.append(f); remaining -= f
        if f > max_f: max_f, max_s = f, i
    if -remaining < (max_f >> 2):
        freq[max_s] += remaining
    else:
        over = -remaining; sh = 3
        while over:
            for i in range(len(freq)):
                if freq[i] > 1:
                    n = (freq[i] - 1) >> sh
                    n = min(n, over); freq[i] -= n; over -= n
                    if over == 0: break
            sh -= 1
    return freq

def enc_table(nstates, freq):
    t = {}; off = 0; nclz = clz32(nstates)
    for i, f in enumerate(freq):
        if f == 0: continue
        k = clz32(f) - nclz
        t[i] = ((f << k) - nstates, k, off - f + (nstates >> k), off - f + (nstates >> ((k - 1) & 31)))
        off += f
    return t

class Out:
    def __init__(s): s.acc = 0; s.n = 0; s.buf = bytearray()
    def push(s, n, b): s.acc |= (b & ((1 << n) - 1)) << s.n; s.n += n
    def flush(s):
        nb = s.n & ~7
        s.buf += (s.acc & ((1 << 64) - 1)).to_bytes(8, "little")[:nb // 8]; s.acc >>= nb; s.n -= nb
    def finish(s):
        nb = (s.n + 7) & ~7
        s.buf += (s.acc & ((1 << 64) - 1)).to_bytes(8, "little")[:nb // 8]; s.acc = 0; s.n -= nb

def fse_enc(state, table, out, symbol):
    s0, k, d0, d1 = table[symbol]
    hi = state >= s0
    nb = k if hi else k - 1
    out.push(nb, state & ((1 << nb) - 1))
    return (d0 if hi else d1) + (state >> nb)

def freq_code(v):
    if v == 0: return 0, 2
    if v == 1: return 2, 2
    if v == 2: return 1, 3
    if v == 3: return 5, 3
    if 4 <= v <= 7: return [3, 11, 19, 27][v - 4], 5
    if v < 24: return 7 + ((v - 8) << 4), 8
    return ((v - 24) << 4) + 15, 14

def encode_block(st):
    lits = bytearray(st["lits"]); L, M, D = list(st["L"]), list(st["M"]), list(st["D"])
    if not lits and not L: return True
    while len(lits) & 3: lits.append(0)
    prev = 0
    for i in range(len(D)):
        if D[i] == prev: D[i] = 0
        else: prev = D[i]
    l_occ = [0]*20; m_occ = [0]*20; d_occ = [0]*64; c_occ = [0]*256
    for v in L: l_occ[sym(L_BASE, v)] += 1
    for v in M: m_occ[sym(M_BASE, v)] += 1
    for v in D: d_occ[sym(D_BASE, v)] += 1
    for c in lits: c_occ[c] += 1
    lf, mf, df, cf = normalize(64, l_occ), normalize(64, m_occ), normalize(256, d_occ), normalize(1024, c_occ)
    lt, mt, dt, ct = enc_table(64, lf), enc_table(64, mf), enc_table(256, df), enc_table(1024, cf)
    o = Out(); s = [0, 0, 0, 0]
    for i in range(len(lits), 0, -4):
        s[3] = fse_enc(s[3], ct, o, lits[i-1]); s[2] = fse_enc(s[2], ct, o, lits[i-2])
        s[1] = fse_enc(s[1], ct, o, lits[i-3]); s[0] = fse_enc(s[0], ct, o, lits[i-4]); o.flush()
    o.finish(); lit_bits = o.n; lit_payload = bytes(o.buf)
    o2 = Out(); ls, ms, ds = 0, 0, 0
    for i in range(len(L), 0, -1):
        l, m, d = L[i-1], M[i-1], D[i-1]
        x = sym(D_BASE, d); o2.push(D_EXTRA[x], d - D_BASE[x]); ds = fse_enc(ds, dt, o2, x)
        x = sym(M_BASE, m); o2.push(M_EXTRA[x], m - M_BASE[x]); ms = fse_enc(ms, mt, o2, x)
        x = sym(L_BASE, l); o2.push(L_EXTRA[x], l - L_BASE[x]); ls = fse_enc(ls, lt, o2, x)
        o2.flush()
    o2.finish(); lmd_bits = o2.n; lmd_payload = bytes(8) + bytes(o2.buf)
    acc = 0; na = 0; fr = bytearray()
    for v in lf + mf + df + cf:
        c, n = freq_code(v); acc |= c << na; na += n
        while na >= 8: fr.append(acc & 0xff); acc >>= 8; na -= 8
    while na > 0: fr.append(acc & 0xff); acc >>= 8; na -= 8
    hsize = 32 + len(fr)
    raw = sum(L) + sum(M)
    p0 = len(lits) | len(lit_payload) << 20 | len(L) << 40 | (lit_bits + 7) << 60
    p1 = s[0] | s[1] << 10 | s[2] << 20 | s[3] << 30 | len(lmd_payload) << 40 | (lmd_bits + 7) << 60
    p2 = hsize | ls << 32 | ms << 42 | ds << 52
    blk = b"bvx2" + struct.pack("<IQQQ", raw, p0, p1, p2) + fr + lit_payload + lmd_payload
    st["out"] += blk
    st["lits"] = bytearray(); st["L"] = []; st["M"] = []; st["D"] = []
    return True

def encode(src, cap, algo=0x801):
    n = len(src)
    if n < 4096:
        if n >= 8 and cap >= 17:
            v = lzvnenc.encode(src, cap - 16, 11 if algo == 0x802 else 14)
            if v and len(v) < n:
                return b"bvxn" + struct.pack("<II", n, len(v)) + v + b"bvx$"
        return b"bvx-" + struct.pack("<I", n) + src + b"bvx$" if n + 12 <= cap else b""
    bits, maxm, maxl = {0x802: (10, 2000, 8000), 0x891: (14, 3750, 15000)}.get(algo, (14, 10000, 40000))
    st = dict(out=bytearray(), lits=bytearray(), L=[], M=[], D=[], lit=0)
    table = [[[-4 * 262139] * 4, [0] * 4] for _ in range(1 << bits)]
    def push(pos, ref, length):
        Lv = pos - st["lit"]; Mv = length; Dv = pos - ref
        saved = (len(st["L"]), len(st["lits"]), st["lit"])
        def lmd(l, m, d):
            if len(st["L"]) + 9 > maxm or len(st["lits"]) + l + 16 > maxl: return False
            st["L"].append(l); st["M"].append(m); st["D"].append(d)
            st["lits"] += src[st["lit"]:st["lit"] + l]; st["lit"] += l + m; return True
        ok = True
        while Lv > 315:
            if not lmd(315, 0, 1): ok = False; break
            Lv -= 315
        while ok and Mv > 2359:
            if not lmd(Lv, 2359, Dv): ok = False; break
            Lv = 0; Mv -= 2359
        if ok and (Lv or Mv): ok = lmd(Lv, Mv, Dv)
        if not ok:
            k, nl, lit = saved
            del st["L"][k:]; del st["M"][k:]; del st["D"][k:]; del st["lits"][nl:]; st["lit"] = lit
        return ok
    def backend(pos, ref, length):
        if push(pos, ref, length): return True
        encode_block(st)
        return push(pos, ref, length)
    pending = None
    ld = lambda p: int.from_bytes(src[p:p+4], "little")
    ld8 = lambda p: int.from_bytes(src[p:p+8].ljust(8, b"\0"), "little")
    for pos in range(0, n - 8):
        x = ld(pos)
        h = ((x * 0x9E3779B1) & 0xffffffff) >> (32 - bits)
        hp, hv = table[h]
        if pos >= st["lit"]:
            best_len, best_ref = 0, 0
            for k in range(4):
                if hv[k] != x or hp[k] + 262139 < pos: continue
                ref = hp[k]; length = 4; maxl_ = (n - pos) - 8
                if maxl_ >= 5:
                    while True:
                        d = ld8(ref + length) ^ ld8(pos + length)
                        if d: length += ((d & -d).bit_length() - 1) // 8; break
                        length += 8
                        if length >= maxl_: break
                if length > best_len: best_len, best_ref = length, ref
            if best_len == 0:
                if pos - st["lit"] >= 946:
                    if pending:
                        if not backend(*pending): return b""
                        pending = None
                    else:
                        if not backend(st["lit"] + 315, st["lit"] + 314, 0): return b""
            else:
                length = min(best_len, 235900); p, r = pos, best_ref
                while p > st["lit"] and r > 0 and src[r-1] == src[p-1]: p -= 1; r -= 1
                length += pos - p
                inc = (p, r, length)
                if length >= 40:
                    if not backend(*inc): return b""
                    pending = None
                elif pending is None: pending = inc
                elif pending[0] + pending[2] <= p:
                    if not backend(*pending): return b""
                    pending = inc
                else:
                    if not backend(*(inc if length > pending[2] else pending)): return b""
                    pending = None
        table[h] = [[pos] + hp[:3], [x] + hv[:3]]
    if pending:
        if not backend(*pending): return b""
    if n > st["lit"]:
        if not backend(n, n - 1, 0): return b""
    encode_block(st)
    return bytes(st["out"]) + b"bvx$"

if __name__ == "__main__":
    sys.path.insert(0, __file__.rsplit("/", 2)[0])
    from meshlab import Oracle
    import random
    algo = int(sys.argv[2], 16)
    o = Oracle(sys.argv[1]); random.seed(3)
    txt = open(__file__.rsplit("/", 3)[0] + "/SPEC.md", "rb").read()
    cases = [("txt%d" % k, txt[:k]) for k in (7, 100, 4095, 4096, 20000, 65536, 200000)]
    cases += [("zeros%d" % k, bytes(k)) for k in (100, 4096, 70000)]
    cases += [("rand", bytes(random.randrange(256) for _ in range(5000))), ("ls", open("/bin/ls", "rb").read()[:100000])]
    for name, v in cases:
        a = o.encode(v)
        m = encode(v, len(v) * 2 + 65536, algo)
        print(name, len(a), len(m), "OK" if m == a else "DIFF at %s" % next((i for i, (x, y) in enumerate(zip(a, m)) if x != y), None), flush=True)
