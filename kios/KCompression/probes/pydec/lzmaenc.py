"""Model of the LZMA2 encoder at preset 6 (dict 8 MiB, lc3 lp0 pb2, normal mode, nice 64, bt4 depth 48)."""
import sys

DICT = 1 << 23
NICE = 64
DEPTH = 48
OPTS = 1 << 12
INF = 1 << 30
MATCH_LEN_MAX = 273
CHUNK_MAX = 1 << 16
UNCOMP_MAX = 1 << 21
LOOP_INPUT_MAX = OPTS + 1

def crc_table():
    t = []
    for i in range(256):
        c = i
        for _ in range(8): c = (c >> 1) ^ (0xEDB88320 if c & 1 else 0)
        t.append(c)
    return t
CRC = crc_table()

PRICES = [0] * 128
for i in range(8, 2048, 16):
    w = i; bc = 0
    for _ in range(4):
        w = w * w; bc <<= 1
        while w >= 1 << 16: w >>= 1; bc += 1
    PRICES[i >> 4] = (11 << 4) - 15 - bc

def p0(p): return PRICES[p >> 4]
def p1(p): return PRICES[(p ^ 2047) >> 4]
def pb(p, b): return p1(p) if b else p0(p)
def tree_price(probs, base, bits, sym):
    price = 0; sym += 1 << bits
    while sym != 1:
        b = sym & 1; sym >>= 1; price += pb(probs[base + sym], b)
    return price
def rtree_price(probs, base, bits, sym):
    price = 0; m = 1
    for _ in range(bits):
        b = sym & 1; sym >>= 1; price += pb(probs[base + m], b); m = (m << 1) + b
    return price

def dist_slot(d):
    if d < 4: return d
    n = d.bit_length() - 1
    return 2 * n + ((d >> (n - 1)) & 1)

class RC:
    def __init__(s): s.low = 0; s.range = 0xFFFFFFFF; s.cache = 0; s.cache_size = 1; s.out = bytearray()
    def shift_low(s):
        if (s.low & 0xFFFFFFFF) < 0xFF000000 or (s.low >> 32) != 0:
            c = s.cache
            while True:
                s.out.append((c + (s.low >> 32)) & 0xFF); c = 0xFF
                s.cache_size -= 1
                if s.cache_size == 0: break
            s.cache = (s.low >> 24) & 0xFF
        s.cache_size += 1
        s.low = (s.low & 0x00FFFFFF) << 8
    def norm(s):
        # normalization happens before each symbol, so the last symbol's
        # shift is still pending when the chunk limit is checked
        if s.range < 1 << 24: s.range = (s.range << 8) & 0xFFFFFFFF; s.shift_low()
    def bit(s, probs, i, b):
        s.norm()
        p = probs[i]; bound = (s.range >> 11) * p
        if b == 0: s.range = bound; probs[i] = p + ((2048 - p) >> 5)
        else: s.low += bound; s.range -= bound; probs[i] = p - (p >> 5)
    def direct(s, v, n):
        for i in range(n - 1, -1, -1):
            s.norm()
            s.range >>= 1
            if (v >> i) & 1: s.low += s.range
    def tree(s, probs, base, bits, sym):
        m = 1
        for i in range(bits - 1, -1, -1):
            b = (sym >> i) & 1; s.bit(probs, base + m, b); m = (m << 1) | b
    def rtree(s, probs, base, bits, sym):
        m = 1
        for _ in range(bits):
            b = sym & 1; sym >>= 1; s.bit(probs, base + m, b); m = (m << 1) | b
    def flush(s):
        s.norm(); s.range = 0xFFFFFFFF
        for _ in range(5): s.shift_low()
    def pending(s): return len(s.out) + s.cache_size + 4

class LenEnc:
    def __init__(s):
        s.choice = [1024]; s.choice2 = [1024]; s.low = [1024] * 128; s.mid = [1024] * 128; s.high = [1024] * 256
        s.size = NICE + 1 - 2; s.prices = [[0] * s.size for _ in range(4)]; s.counters = [0] * 4
        for ps in range(4): s.update(ps)
    def update(s, ps):
        s.counters[ps] = s.size
        a0 = p0(s.choice[0]); a1 = p1(s.choice[0]); b0 = a1 + p0(s.choice2[0]); b1 = a1 + p1(s.choice2[0])
        pr = s.prices[ps]
        for i in range(s.size):
            if i < 8: pr[i] = a0 + tree_price(s.low, ps * 8, 3, i)
            elif i < 16: pr[i] = b0 + tree_price(s.mid, ps * 8, 3, i - 8)
            else: pr[i] = b1 + tree_price(s.high, 0, 8, i - 16)
    def encode(s, rc, ps, length):
        # the range coder applies probability updates after the symbol, so a
        # refresh triggered by this length sees the probabilities before it
        s.counters[ps] -= 1
        if s.counters[ps] == 0: s.update(ps)
        length -= 2
        if length < 8: rc.bit(s.choice, 0, 0); rc.tree(s.low, ps * 8, 3, length)
        else:
            rc.bit(s.choice, 0, 1)
            if length < 16: rc.bit(s.choice2, 0, 0); rc.tree(s.mid, ps * 8, 3, length - 8)
            else: rc.bit(s.choice2, 0, 1); rc.tree(s.high, 0, 8, length - 16)
    def price(s, length, ps): return s.prices[ps][length - 2]

class MF:
    """bt4 match finder over the whole input; positions are offsets + cyclic_size."""
    def __init__(s, data):
        s.data = data; s.n = len(data)
        s.cyclic = DICT + 1
        hs = DICT - 1
        hs |= hs >> 1; hs |= hs >> 2; hs |= hs >> 4; hs |= hs >> 8; hs >>= 1; hs |= 0xFFFF
        if hs > 1 << 24: hs >>= 1
        s.hmask = hs
        s.h2 = {}; s.h3 = {}; s.h4 = {}; s.son = {}
        s.read = 0; s.cyc = 0; s.ahead = 0
    def avail(s): return s.n - s.read
    def b(s, i): return s.data[i] if i < s.n else 0
    def cmplen(s, a, c, length, limit):
        d = s.data
        while length < limit and d[a + length] == d[c + length]: length += 1
        return length
    def hashes(s, p):
        d = s.data
        t = CRC[d[p]] ^ d[p + 1]
        h2 = t & 1023; h3 = (t ^ (d[p + 2] << 8)) & 0xFFFF
        h4 = (t ^ (d[p + 2] << 8) ^ (CRC[d[p + 3]] << 5)) & s.hmask
        return h2, h3, h4
    def move(s):
        s.cyc += 1
        if s.cyc == s.cyclic: s.cyc = 0
        s.read += 1
    def tree(s, limit, pos, cur, cur_match, best, record, matches):
        son = s.son; cyc = s.cyc; cs = s.cyclic
        ptr0 = (cyc << 1) + 1; ptr1 = cyc << 1
        len0 = len1 = 0; depth = DEPTH
        while True:
            delta = pos - cur_match
            if depth == 0 or delta >= cs:
                son[ptr0] = 0; son[ptr1] = 0; return best
            depth -= 1
            pair = (cyc - delta + (cs if delta > cyc else 0)) << 1
            pbp = cur - delta
            length = min(len0, len1)
            if s.b(pbp + length) == s.b(cur + length):
                length = s.cmplen(pbp, cur, length + 1, limit)
                if record and best < length:
                    best = length; matches.append([length, delta - 1])
                if length == limit:
                    son[ptr1] = son.get(pair, 0); son[ptr0] = son.get(pair + 1, 0); return best
            if s.b(pbp + length) < s.b(cur + length):
                son[ptr1] = cur_match; ptr1 = pair + 1; cur_match = son.get(ptr1, 0); len1 = length
            else:
                son[ptr0] = cur_match; ptr0 = pair; cur_match = son.get(ptr0, 0); len0 = length
    def find(s):
        matches = []
        limit = s.avail()
        if NICE <= limit: limit = NICE
        elif limit < 4:
            s.read += 1; s.ahead += 1; return 0, matches   # pending (end of input)
        cur = s.read; pos = s.read + s.cyclic
        h2, h3, h4 = s.hashes(cur)
        d2 = pos - s.h2.get(h2, 0); d3 = pos - s.h3.get(h3, 0); cm = s.h4.get(h4, 0)
        s.h2[h2] = pos; s.h3[h3] = pos; s.h4[h4] = pos
        best = 1
        if d2 < s.cyclic and s.data[cur - d2] == s.data[cur]:
            best = 2; matches.append([2, d2 - 1])
        if d2 != d3 and d3 < s.cyclic and s.data[cur - d3] == s.data[cur]:
            best = 3; matches.append([0, d3 - 1]); d2 = d3
        if matches:
            best = s.cmplen(cur - d2, cur, best, limit)
            matches[-1][0] = best
            if best == limit:
                s.tree(limit, pos, cur, cm, 0, False, None); s.move(); s.ahead += 1
                return s.finish(matches)
        if best < 3: best = 3
        s.tree(limit, pos, cur, cm, best, True, matches)
        s.move(); s.ahead += 1
        return s.finish(matches)
    def finish(s, matches):
        best = 0
        if matches:
            best = matches[-1][0]
            if best == NICE:
                limit = min(s.avail() + 1, MATCH_LEN_MAX)
                p1_ = s.read - 1; p2 = p1_ - matches[-1][1] - 1
                best = s.cmplen(p2, p1_, best, limit)
        return best, matches
    def skip(s, amount):
        for _ in range(amount):
            limit = s.avail()
            if NICE <= limit: limit = NICE
            elif limit < 4:
                s.read += 1; s.ahead += 1; continue
            cur = s.read; pos = s.read + s.cyclic
            h2, h3, h4 = s.hashes(cur)
            cm = s.h4.get(h4, 0)
            s.h2[h2] = pos; s.h3[h3] = pos; s.h4[h4] = pos
            s.tree(limit, pos, cur, cm, 0, False, None)
            s.move(); s.ahead += 1

class Opt:
    __slots__ = ("state", "prev1lit", "prev2", "pos_prev2", "back_prev2", "price", "pos_prev", "back_prev", "backs")
    def __init__(s):
        s.state = 0; s.prev1lit = False; s.prev2 = False; s.pos_prev2 = 0; s.back_prev2 = 0
        s.price = 0; s.pos_prev = 0; s.back_prev = 0; s.backs = [0, 0, 0, 0]

def up_lit(st): return 0 if st < 4 else (st - 3 if st < 10 else st - 6)
def up_match(st): return 7 if st < 7 else 10
def up_rep(st): return 8 if st < 7 else 11
def up_short(st): return 9 if st < 7 else 11

class Encoder:
    def __init__(s, data):
        s.data = data; s.mf = MF(data)
        s.opts = [Opt() for _ in range(OPTS)]
        s.opts_end = s.opts_cur = 0
        s.longest = 0; s.matches = []
        s.reset()
    def reset(s):
        P = lambda n: [1024] * n
        s.is_match = P(12 * 16); s.is_rep = P(12); s.r0 = P(12); s.r1 = P(12); s.r2 = P(12); s.r0l = P(12 * 16)
        s.lit = P(0x300 * 8); s.slot = P(4 * 64); s.spec = P(115); s.align = P(16)
        s.mlen = LenEnc(); s.rlen = LenEnc()
        s.state = 0; s.reps = [0, 0, 0, 0]
        s.mpc = 1 << 31; s.apc = 1 << 31
        s.slot_prices = [[0] * 64 for _ in range(4)]; s.dist_prices = [[0] * 128 for _ in range(4)]; s.align_prices = [0] * 16
        s.opts_end = s.opts_cur = 0
    # prices
    def lit_price(s, pos, prev, match_mode, mb, sym):
        base = (prev >> 5) * 0x300
        if not match_mode: return tree_price(s.lit, base, 8, sym)
        price = 0; off = 0x100; sym += 0x100
        while sym < 0x10000:
            mb = (mb << 1) & 0xFFFFFFFF
            mbit = mb & off; idx = off + mbit + (sym >> 8); bit = (sym >> 7) & 1
            price += pb(s.lit[base + idx], bit)
            sym <<= 1; off &= ~(mb ^ sym)
        return price
    def short_rep_price(s, st, ps): return p0(s.r0[st]) + p0(s.r0l[st * 16 + ps])
    def pure_rep_price(s, k, st, ps):
        if k == 0: return p0(s.r0[st]) + p1(s.r0l[st * 16 + ps])
        price = p1(s.r0[st])
        if k == 1: return price + p0(s.r1[st])
        return price + p1(s.r1[st]) + pb(s.r2[st], k - 2)
    def rep_price(s, k, length, st, ps): return s.pure_rep_price(k, st, ps) + s.rlen.price(length, ps)
    def dist_len_price(s, dist, length, ps):
        ds = length - 2 if length < 6 else 3
        if dist < 128: price = s.dist_prices[ds][dist]
        else: price = s.slot_prices[ds][dist_slot(dist)] + s.align_prices[dist & 15]
        return price + s.mlen.price(length, ps)
    def fill_dist(s):
        for ds in range(4):
            sp = s.slot_prices[ds]
            for slot in range(46): sp[slot] = tree_price(s.slot, ds * 64, 6, slot)
            for slot in range(14, 46): sp[slot] += (((slot >> 1) - 1) - 4) << 4
            for i in range(4): s.dist_prices[ds][i] = sp[i]
        for i in range(4, 128):
            slot = dist_slot(i); fb = (slot >> 1) - 1; base = (2 | (slot & 1)) << fb
            price = rtree_price(s.spec, base - slot - 1, fb, i - base)
            for ds in range(4): s.dist_prices[ds][i] = price + s.slot_prices[ds][slot]
        s.mpc = 0
    def fill_align(s):
        for i in range(16): s.align_prices[i] = rtree_price(s.align, 0, 4, i)
        s.apc = 0
    # optimum
    def mf_find(s):
        best, matches = s.mf.find()
        s.matches = matches
        return best, matches
    def optimum(s, position):
        o = s.opts
        if s.opts_end != s.opts_cur:
            length = o[s.opts_cur].pos_prev - s.opts_cur
            back = o[s.opts_cur].back_prev
            s.opts_cur = o[s.opts_cur].pos_prev
            return back, length
        mf = s.mf
        if mf.ahead == 0:
            if s.mpc >= 1 << 7: s.fill_dist()
            if s.apc >= 16: s.fill_align()
        r = s.helper1(position)
        if r[0] == "done": return r[1], r[2]
        len_end = r[1]
        reps = list(s.reps)
        cur = 1
        while cur < len_end:
            s.longest, s.matches = s.mf_find()
            if s.longest >= NICE: break
            len_end = s.helper2(reps, mf.read - 1, len_end, position + cur, cur, min(mf.avail() + 1, OPTS - 1 - cur))
            cur += 1
        return s.backward(cur)
    def helper1(s, position):
        mf = s.mf; d = s.data; o = s.opts
        if mf.ahead == 0:
            len_main, matches = s.mf_find()
        else:
            len_main, matches = s.longest, s.matches
        buf_avail = min(mf.avail() + 1, MATCH_LEN_MAX)
        if buf_avail < 2: return ("done", None, 1)
        buf = mf.read - 1
        rep_lens = [0] * 4; rmax = 0
        for i in range(4):
            back = buf - s.reps[i] - 1
            if back < 0 or d[buf] != d[back] or d[buf + 1] != d[back + 1]: rep_lens[i] = 0; continue
            rep_lens[i] = mf.cmplen(back, buf, 2, buf_avail)
            if rep_lens[i] > rep_lens[rmax]: rmax = i
        if rep_lens[rmax] >= NICE:
            length = rep_lens[rmax]; mf.skip(length - 1); return ("done", rmax, length)
        if len_main >= NICE:
            mf.skip(len_main - 1); return ("done", matches[-1][1] + 4, len_main)
        cb = d[buf]; mb = d[buf - s.reps[0] - 1] if buf - s.reps[0] - 1 >= 0 else 0
        if len_main < 2 and cb != mb and rep_lens[rmax] < 2: return ("done", None, 1)
        st = s.state; o[0].state = st
        ps = position & 3
        o[1].price = p0(s.is_match[st * 16 + ps]) + s.lit_price(position, d[buf - 1] if buf > 0 else 0, st >= 7, mb, cb)
        o[1].back_prev = None; o[1].prev1lit = False
        match_price = p1(s.is_match[st * 16 + ps]); rep_match_price = match_price + p1(s.is_rep[st])
        if mb == cb:
            srp = rep_match_price + s.short_rep_price(st, ps)
            if srp < o[1].price: o[1].price = srp; o[1].back_prev = 0; o[1].prev1lit = False
        len_end = max(len_main, rep_lens[rmax])
        if len_end < 2: return ("done", o[1].back_prev, 1)
        o[1].pos_prev = 0
        o[0].backs = list(s.reps)
        for L in range(len_end, 1, -1): o[L].price = INF
        for i in range(4):
            rl = rep_lens[i]
            if rl < 2: continue
            price = rep_match_price + s.pure_rep_price(i, st, ps)
            while rl >= 2:
                c = price + s.rlen.price(rl, ps)
                if c < o[rl].price: o[rl].price = c; o[rl].pos_prev = 0; o[rl].back_prev = i; o[rl].prev1lit = False
                rl -= 1
        nmp = match_price + p0(s.is_rep[st])
        L = rep_lens[0] + 1 if rep_lens[0] >= 2 else 2
        if L <= len_main:
            i = 0
            while L > matches[i][0]: i += 1
            while True:
                dist = matches[i][1]
                c = nmp + s.dist_len_price(dist, L, ps)
                if c < o[L].price: o[L].price = c; o[L].pos_prev = 0; o[L].back_prev = dist + 4; o[L].prev1lit = False
                if L == matches[i][0]:
                    i += 1
                    if i == len(matches): break
                L += 1
        return ("go", len_end)
    def helper2(s, reps, buf, len_end, position, cur, buf_avail_full):
        d = s.data; o = s.opts; mf = s.mf
        matches = s.matches; mcount = len(matches); new_len = s.longest
        pos_prev = o[cur].pos_prev
        if o[cur].prev1lit:
            pos_prev -= 1
            if o[cur].prev2:
                st = o[o[cur].pos_prev2].state
                st = up_rep(st) if o[cur].back_prev2 < 4 else up_match(st)
            else:
                st = o[pos_prev].state
            st = up_lit(st)
        else:
            st = o[pos_prev].state
        if pos_prev == cur - 1:
            st = up_short(st) if o[cur].back_prev == 0 else up_lit(st)
        else:
            if o[cur].prev1lit and o[cur].prev2:
                pos_prev = o[cur].pos_prev2; pos = o[cur].back_prev2; st = up_rep(st)
            else:
                pos = o[cur].back_prev
                st = up_rep(st) if pos < 4 else up_match(st)
            pb_ = o[pos_prev].backs
            if pos < 4:
                reps[0] = pb_[pos]
                for i in range(1, pos + 1): reps[i] = pb_[i - 1]
                for i in range(pos + 1, 4): reps[i] = pb_[i]
            else:
                reps[0] = pos - 4
                for i in range(1, 4): reps[i] = pb_[i - 1]
        o[cur].state = st; o[cur].backs = list(reps)
        cur_price = o[cur].price
        cb = d[buf]; mbi = buf - reps[0] - 1; mb = d[mbi] if mbi >= 0 else 0
        ps = position & 3
        c1 = cur_price + p0(s.is_match[st * 16 + ps]) + s.lit_price(position, d[buf - 1], st >= 7, mb, cb)
        next_is_lit = False
        if c1 < o[cur + 1].price:
            o[cur + 1].price = c1; o[cur + 1].pos_prev = cur; o[cur + 1].back_prev = None; o[cur + 1].prev1lit = False
            next_is_lit = True
        match_price = cur_price + p1(s.is_match[st * 16 + ps]); rep_match_price = match_price + p1(s.is_rep[st])
        if mb == cb and not (o[cur + 1].pos_prev < cur and o[cur + 1].back_prev == 0):
            srp = rep_match_price + s.short_rep_price(st, ps)
            if srp <= o[cur + 1].price:
                o[cur + 1].price = srp; o[cur + 1].pos_prev = cur; o[cur + 1].back_prev = 0; o[cur + 1].prev1lit = False
                next_is_lit = True
        if buf_avail_full < 2: return len_end
        buf_avail = min(buf_avail_full, NICE)
        if not next_is_lit and mb != cb:
            back = buf - reps[0] - 1
            limit = min(buf_avail_full, NICE + 1)
            lt = mf.cmplen(back, buf, 1, limit) - 1
            if lt >= 2:
                st2 = up_lit(st); psn = (position + 1) & 3
                nrmp = c1 + p1(s.is_match[st2 * 16 + psn]) + p1(s.is_rep[st2])
                off = cur + 1 + lt
                while len_end < off: len_end += 1; o[len_end].price = INF
                c = nrmp + s.rep_price(0, lt, st2, psn)
                if c < o[off].price:
                    o[off].price = c; o[off].pos_prev = cur + 1; o[off].back_prev = 0; o[off].prev1lit = True; o[off].prev2 = False
        start_len = 2
        for ri in range(4):
            back = buf - reps[ri] - 1
            if back < 0 or d[buf] != d[back] or d[buf + 1] != d[back + 1]: continue
            lt = mf.cmplen(back, buf, 2, buf_avail)
            while len_end < cur + lt: len_end += 1; o[len_end].price = INF
            lt_tmp = lt
            price = rep_match_price + s.pure_rep_price(ri, st, ps)
            while lt >= 2:
                c = price + s.rlen.price(lt, ps)
                if c < o[cur + lt].price:
                    o[cur + lt].price = c; o[cur + lt].pos_prev = cur; o[cur + lt].back_prev = ri; o[cur + lt].prev1lit = False
                lt -= 1
            lt = lt_tmp
            if ri == 0: start_len = lt + 1
            lt2 = lt + 1
            limit = min(buf_avail_full, lt2 + NICE)
            if lt2 < limit: lt2 = mf.cmplen(back, buf, lt2, limit)
            lt2 -= lt + 1
            if lt2 >= 2:
                st2 = up_rep(st); psn = (position + lt) & 3
                clc = price + s.rlen.price(lt, ps) + p0(s.is_match[st2 * 16 + psn]) + s.lit_price(position + lt, d[buf + lt - 1], True, d[back + lt], d[buf + lt])
                st2 = up_lit(st2); psn = (position + lt + 1) & 3
                nrmp = clc + p1(s.is_match[st2 * 16 + psn]) + p1(s.is_rep[st2])
                off = cur + lt + 1 + lt2
                while len_end < off: len_end += 1; o[len_end].price = INF
                c = nrmp + s.rep_price(0, lt2, st2, psn)
                if c < o[off].price:
                    o[off].price = c; o[off].pos_prev = cur + lt + 1; o[off].back_prev = 0; o[off].prev1lit = True; o[off].prev2 = True
                    o[off].pos_prev2 = cur; o[off].back_prev2 = ri
        if new_len > buf_avail:
            new_len = buf_avail
            mcount = 0
            while new_len > matches[mcount][0]: mcount += 1
            matches[mcount][0] = new_len; mcount += 1
        if new_len >= start_len:
            nmp = match_price + p0(s.is_rep[st])
            while len_end < cur + new_len: len_end += 1; o[len_end].price = INF
            i = 0
            while start_len > matches[i][0]: i += 1
            lt = start_len
            while True:
                cb_ = matches[i][1]
                c = nmp + s.dist_len_price(cb_, lt, ps)
                if c < o[cur + lt].price:
                    o[cur + lt].price = c; o[cur + lt].pos_prev = cur; o[cur + lt].back_prev = cb_ + 4; o[cur + lt].prev1lit = False
                if lt == matches[i][0]:
                    back = buf - cb_ - 1
                    lt2 = lt + 1
                    limit = min(buf_avail_full, lt2 + NICE)
                    if lt2 < limit: lt2 = mf.cmplen(back, buf, lt2, limit)
                    lt2 -= lt + 1
                    if lt2 >= 2:
                        st2 = up_match(st); psn = (position + lt) & 3
                        clc = c + p0(s.is_match[st2 * 16 + psn]) + s.lit_price(position + lt, d[buf + lt - 1], True, d[back + lt], d[buf + lt])
                        st2 = up_lit(st2); psn = (psn + 1) & 3
                        nrmp = clc + p1(s.is_match[st2 * 16 + psn]) + p1(s.is_rep[st2])
                        off = cur + lt + 1 + lt2
                        while len_end < off: len_end += 1; o[len_end].price = INF
                        c2 = nrmp + s.rep_price(0, lt2, st2, psn)
                        if c2 < o[off].price:
                            o[off].price = c2; o[off].pos_prev = cur + lt + 1; o[off].back_prev = 0; o[off].prev1lit = True; o[off].prev2 = True
                            o[off].pos_prev2 = cur; o[off].back_prev2 = cb_ + 4
                    i += 1
                    if i == mcount: break
                lt += 1
        return len_end
    def backward(s, cur):
        o = s.opts
        s.opts_end = cur
        pos_mem = o[cur].pos_prev; back_mem = o[cur].back_prev
        while True:
            if o[cur].prev1lit:
                o[pos_mem].back_prev = None; o[pos_mem].prev1lit = False
                o[pos_mem].pos_prev = pos_mem - 1
                if o[cur].prev2:
                    o[pos_mem - 1].prev1lit = False
                    o[pos_mem - 1].pos_prev = o[cur].pos_prev2
                    o[pos_mem - 1].back_prev = o[cur].back_prev2
            pos_prev = pos_mem; back_cur = back_mem
            back_mem = o[pos_prev].back_prev; pos_mem = o[pos_prev].pos_prev
            o[pos_prev].back_prev = back_cur; o[pos_prev].pos_prev = cur
            cur = pos_prev
            if cur == 0: break
        s.opts_cur = o[0].pos_prev
        return o[0].back_prev, o[0].pos_prev
    # symbol encoding
    def encode_symbol(s, rc, back, length, position):
        d = s.data; mf = s.mf; ps = position & 3; st = s.state
        if back is None:
            rc.bit(s.is_match, st * 16 + ps, 0)
            p = mf.read - mf.ahead
            cb = d[p]; base = (d[p - 1] >> 5) * 0x300
            if st < 7: rc.tree(s.lit, base, 8, cb)
            else:
                mb = d[p - s.reps[0] - 1]; off = 0x100; sym = cb | 0x100
                while sym < 0x10000:
                    mb = (mb << 1) & 0xFFFFFFFF
                    mbit = mb & off; idx = off + mbit + (sym >> 8); bit = (sym >> 7) & 1
                    rc.bit(s.lit, base + idx, bit)
                    sym <<= 1; off &= ~(mb ^ sym)
            s.state = up_lit(st)
        else:
            rc.bit(s.is_match, st * 16 + ps, 1)
            if back < 4:
                rc.bit(s.is_rep, st, 1)
                if back == 0:
                    rc.bit(s.r0, st, 0); rc.bit(s.r0l, st * 16 + ps, 1 if length != 1 else 0)
                else:
                    dist = s.reps[back]; rc.bit(s.r0, st, 1)
                    if back == 1: rc.bit(s.r1, st, 0)
                    else:
                        rc.bit(s.r1, st, 1); rc.bit(s.r2, st, back - 2)
                        if back == 3: s.reps[3] = s.reps[2]
                        s.reps[2] = s.reps[1]
                    s.reps[1] = s.reps[0]; s.reps[0] = dist
                if length == 1: s.state = up_short(st)
                else: s.rlen.encode(rc, ps, length); s.state = up_rep(st)
            else:
                rc.bit(s.is_rep, st, 0)
                dist = back - 4
                s.state = up_match(st)
                s.mlen.encode(rc, ps, length)
                slot = dist_slot(dist); ds = length - 2 if length < 6 else 3
                rc.tree(s.slot, ds * 64, 6, slot)
                if slot >= 4:
                    fb = (slot >> 1) - 1; base = (2 | (slot & 1)) << fb; red = dist - base
                    if slot < 14: rc.rtree(s.spec, base - slot - 1, fb, red)
                    else:
                        rc.direct(red >> 4, fb - 4); rc.rtree(s.align, 0, 4, red & 15); s.apc += 1
                s.reps = [dist] + s.reps[:3]
                s.mpc += 1
        mf.ahead -= length

def encode_lzma2(data):
    out = bytearray()
    if not data: return bytes([0])
    enc = Encoder(data); mf = enc.mf
    need_props = True; need_dict_reset = True; need_state_reset = True
    initialized = False
    while True:
        unencoded = mf.n - (mf.read - mf.ahead)
        if unencoded == 0:
            out.append(0); return bytes(out)
        if need_state_reset: enc.reset()
        rc = RC()
        read_start = mf.read - mf.ahead
        uncompressed = 0
        left = UNCOMP_MAX
        limit = 0 if left < mf.ahead else mf.read - mf.ahead + left
        position = mf.read - mf.ahead
        if not initialized:
            mf.skip(1); mf.ahead = 0
            rc.bit(enc.is_match, 0, 0); rc.tree(enc.lit, 0, 8, data[0])
            initialized = True; position = 1
        while True:
            if mf.read - mf.ahead >= limit or rc.pending() >= CHUNK_MAX - LOOP_INPUT_MAX: break
            if mf.read >= mf.n and mf.ahead == 0: break
            back, length = enc.optimum(position)
            enc.encode_symbol(rc, back, length, position)
            position += length
        rc.flush()
        uncompressed = mf.read - mf.ahead - read_start
        comp = bytes(rc.out)
        if len(comp) >= uncompressed:
            uncompressed += mf.ahead; mf.ahead = 0
            chunk = data[read_start:read_start + uncompressed]
            out.append(1 if need_dict_reset else 2); need_dict_reset = False
            out += (uncompressed - 1).to_bytes(2, "big"); out += chunk
            need_state_reset = True
            # discard pending optimum results
            enc.opts_end = enc.opts_cur = 0
            continue
        if need_props: ctl = 0xE0 if need_dict_reset else 0xC0
        else: ctl = 0xA0 if need_state_reset else 0x80
        u = uncompressed - 1
        out.append(ctl + (u >> 16)); out += (u & 0xFFFF).to_bytes(2, "big"); out += (len(comp) - 1).to_bytes(2, "big")
        if need_props: out.append(0x5D)
        out += comp
        need_props = need_state_reset = need_dict_reset = False

if __name__ == "__main__":
    import lzma, random
    sys.path.insert(0, ".")
    import lzmadec
    random.seed(4)
    txt = open(__file__.rsplit("/", 3)[0] + "/SPEC.md", "rb").read()
    cases = [("txt%d" % k, txt[:k]) for k in (1, 5, 30, 300, 3000, 30000)] + [("zeros", bytes(3000)), ("rand", bytes(random.randrange(256) for _ in range(3000)))]
    if len(sys.argv) > 1: cases = [c for c in cases if c[0] in sys.argv[1:]]
    for name, v in cases:
        ref = lzma.compress(v, format=lzma.FORMAT_RAW, filters=[{"id": lzma.FILTER_LZMA2, "preset": 6}])
        mine = encode_lzma2(v)
        if mine == ref: print(name, "OK", len(ref)); continue
        k = next((i for i, (a, b) in enumerate(zip(ref, mine)) if a != b), min(len(ref), len(mine)))
        print(name, "DIFF at", k, len(ref), len(mine))
        try:
            _, rt = lzmadec.decode(ref); _, mt = lzmadec.decode(mine)
            j = next((i for i, (a, b) in enumerate(zip(rt, mt)) if a != b), None)
            if j is not None: print("  tokens ref", rt[max(0, j-3):j+3]); print("  tokens me ", mt[max(0, j-3):j+3])
        except Exception as e: print("  decode err", e)
