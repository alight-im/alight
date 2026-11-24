"""Reference LZRAVEN parser: bt4 match finder, cost caches and the optimal
parse, producing the token stream the encoder codes."""
import math
from ravdec import NEXT_STATE, LAM_CONTEXT

M32 = 0xFFFFFFFF
INF = M32
NICE = 64
HK = 0x97654321

LUT = [math.floor(-math.log2((32 * i + 16) / 16384) * 1024) if i < 512 else 0 for i in range(2048)]
# Row (command) based state transitions, rows 0..16 x 14 states.
ROWS = {}
for row in range(17):
    if row <= 6:
        ROWS[row] = [11] * 9 + [13] * 5
    elif row == 7:
        ROWS[row] = [9] * 9 + [12] * 5
    elif row <= 15:
        ROWS[row] = [10] * 9 + [12] * 5
    else:
        ROWS[row] = NEXT_STATE["literal"]


def sym_cost(cdf, s):
    start = cdf[(s - 1) & 15] & 0x3FFF
    return LUT[(((cdf[s & 15] - start) & M32) >> 5) & 0x7FF]


def bin0(p):
    return LUT[(p >> 5) & 0x7FF]


def bin1(p):
    return LUT[((0x4000 - p) >> 5) & 0x7FF]


class MatchFinder:
    def __init__(self, src):
        self.src = src
        self.n = len(src)
        self.limit = max(self.n - 32, 0)
        self.mask = (1 << 23) - 1
        self.tree = [0] * (2 * max(min(1 << 23, self.limit), 1))
        self.h2 = [0] * 8192
        self.h3 = [0] * 65536
        self.h4 = [0] * (1 << 20)
        self.ring = [[0, 0, 0] for _ in range(4)]
        self.next = 1
        self.matches = []

    def u(self, p, k):
        return int.from_bytes(self.src[p:p + k].ljust(k, b"\0"), "little")

    def extend(self, a, b, length, limit):
        """Match length between a (earlier) and b from `length`, capped at limit."""
        while length < limit:
            x = self.u(a + length, 8) ^ self.u(b + length, 8)
            if x:
                return min(length + ((x & -x).bit_length() - 1) // 8, limit)
            length += 8
        return min(length, limit)

    def pipeline(self, p):
        w = self.u(p + 3, 4)
        h4 = (((w & 0xFFFF) * HK & M32) >> 12) ^ (w >> 16)
        t = (w & 0xFF) * HK & M32
        h3 = ((w >> 8) & 0xFFFF) ^ (t >> 16)
        h2 = ((w >> 8) & 0xFF) ^ (t >> 19)
        q = (p + 2) & M32
        e = self.ring[(p & 3) ^ 2]
        i2, i3, i4 = e
        c2 = (q & 0xFFFF0000) | self.h2[i2]
        if c2 >= q:
            c2 = (c2 - 0x10000) & M32
        c3 = (q & 0xFFFF0000) | self.h3[i3]
        if c3 >= q:
            c3 = (c3 - 0x10000) & M32
        c4 = self.h4[i4]
        e[0], e[1], e[2] = c2, c3, c4
        self.h3[i3] = q & 0xFFFF
        self.h2[i2] = q & 0xFFFF
        self.h4[i4] = q
        r = self.ring[(p - 1) & 3]
        r[0], r[1], r[2] = h2, h3, h4

    def walk(self, pos, cur, best, nice, record):
        """Binary-tree insertion of `pos`; with `record`, appends longer matches."""
        tree, mask = self.tree, self.mask
        slot0 = 2 * (pos & mask)          # receives the larger side
        slot1 = slot0 + 1                 # receives the smaller side
        cutoff = pos - mask if pos >= mask else 0
        depth = 48
        if depth == 0 or cur <= cutoff:
            tree[slot0] = 0
            tree[slot1] = 0
            return best
        len0 = len1 = 0
        while True:
            depth -= 1
            pair = 2 * (cur & mask)
            length = self.extend(cur, pos, min(len0, len1), nice)
            if record and best < length:
                self.matches.append((pos - cur, length))
                best = length
            if length >= nice:
                tree[slot0] = tree[pair]
                tree[slot1] = tree[pair + 1]
                return best
            if self.src[pos + length] < self.src[cur + length]:
                tree[slot1] = cur
                slot1 = pair
                len1 = length
                nxt = tree[pair]
            else:
                tree[slot0] = cur
                slot0 = pair + 1
                len0 = length
                nxt = tree[pair + 1]
            if depth == 0:
                break
            cur = nxt
            if cur <= cutoff:
                break
        tree[slot0] = 0
        tree[slot1] = 0
        return best

    def skip(self, pos):
        nice = min(self.limit - pos, NICE)
        self.walk(pos, self.ring[pos & 3][2], 0, nice, False)
        self.pipeline(pos)

    def search_tree(self, pos):
        c2, c3, c4 = self.ring[pos & 3]
        nice = min(self.limit - pos, NICE)
        self.matches = []
        u = self.u
        best = 3
        cand = None
        if c2 != c3 and u(c2, 2) == u(pos, 2):
            self.matches.append((pos - c2, 2))
            if (u(c3, 4) ^ u(pos, 4)) & 0xFFFFFF == 0:
                self.matches.append((pos - c3, 3))
                cand, start = c3, 3
            else:
                cand, start = c2, 2
        elif (u(c3, 4) ^ u(pos, 4)) & 0xFFFFFF == 0:
            self.matches.append((pos - c3, 3))
            cand, start = c3, 3
        if cand is not None:
            length = self.extend(cand, pos, start, nice)
            d, _ = self.matches[-1]
            self.matches[-1] = (d, length)
            if length >= nice:
                self.walk(pos, c4, 0, nice, False)
                self.pipeline(pos)
                return
            best = length
        self.walk(pos, c4, best, nice, True)
        self.pipeline(pos)

    def search(self, pos):
        if pos + 1 == self.next:
            return self.matches[-1][1] if self.matches else 0
        while self.next < pos:
            p = self.next
            self.next += 1
            self.skip(p)
        p = self.next
        self.next += 1
        self.search_tree(p)
        if not self.matches:
            return 0
        d, length = self.matches[-1]
        if length >= NICE:
            limit = min(self.limit - pos, 332)
            length = self.extend(pos - d, pos, length, limit)
            self.matches[-1] = (d, length)
        return length


class Caches:
    """Flat u16 cost caches: 4 recent-length rows then 7 x 4 match-length rows,
    64 entries each; entry 0 of a row counts down to its next rebuild."""

    def __init__(self, model):
        self.m = model
        self.c = [0] * 2048

    def match_cost(self, cls, p4, w):
        m = self.m
        first = m.len_first[cls * 4 + p4]
        if w <= 9:
            return sym_cost(first, w)
        beyond = w - 10
        if beyond <= 63:
            c = sym_cost(first, 10 + (beyond >> 4))
            table = m.len_ext10 if beyond < 16 else m.len_low[p4]
            return c + sym_cost(table, beyond & 15)
        c = sym_cost(first, 14)
        c += LUT[(((0 - (m.len_ext14[10] & 0x3FFF)) & M32) >> 5) & 0x7FF]
        return c + sym_cost(m.len_low[p4], beyond & 15)

    def recent_cost(self, p4, length):
        m = self.m
        if length <= 17:
            return sym_cost(m.rep_short[p4], length - 2)
        x = length - 18
        if x <= 9:
            return sym_cost(m.rep_long[p4], x)
        beyond = x - 10
        c = sym_cost(m.rep_long[p4], 10 + (beyond >> 4))
        table = m.rep_long_ext10 if beyond < 16 else m.rep_long_low[p4]
        return c + sym_cost(table, beyond & 15)

    def refresh_recent(self, p4):
        b = p4 * 64
        self.c[b], self.c[b + 1] = 16, 0
        for length in range(2, 64):
            self.c[b + length] = self.recent_cost(p4, length) & 0xFFFF

    def refresh_match(self, cls, p4):
        b = 256 + cls * 256 + p4 * 64
        self.c[b] = 16
        for w in range(62):
            self.c[b + w + 2] = self.match_cost(cls, p4, w) & 0xFFFF

    def refresh_all(self):
        for p4 in range(4):
            self.refresh_recent(p4)
            for cls in range(7):
                self.refresh_match(cls, p4)

    def after_recent(self, p4, length):
        b = p4 * 64
        self.c[b] = (self.c[b] - 1) & 0xFFFF
        if self.c[b] == 0:
            self.refresh_recent(p4)
        elif length <= 63:
            self.c[b + length] = self.recent_cost(p4, length) & 0xFFFF

    def after_match(self, cls, p4, length):
        b = 256 + cls * 256 + p4 * 64
        self.c[b] = (self.c[b] - 1) & 0xFFFF
        if self.c[b] == 0:
            self.refresh_match(cls, p4)
        elif length <= 63:
            self.c[b + length] = self.match_cost(cls, p4, length - 2) & 0xFFFF

    def recent(self, p4, length):
        return self.c[p4 * 64 + length]

    def match(self, cls, p4, length):
        return self.c[256 + cls * 256 + p4 * 64 + length]


def distance_class(d):
    v = d - 1
    return max(((v | 16).bit_length() - 5) >> 2, 0)


def distance_cost(m, d):
    v = d - 1
    if v > 255:
        b = v.bit_length()
        s1x = (((v >> (b - 3)) & 3) | ((b - 1) << 2)) + 0xF0
        extra = ((b - 1) << 10) - 6144
        cls, s1 = (s1x >> 4) & 15, s1x & 15
    else:
        cls, s1, extra = 0, v >> 4, 0
    return extra + sym_cost(m.dist[cls * 2], s1) + sym_cost(m.dist[cls * 2 + 1], v & 15)


class Node:
    __slots__ = ("cost", "dist", "len", "cmd", "b", "c", "e", "recent", "state")

    def __init__(self):
        self.cost, self.dist, self.len, self.cmd, self.b, self.c, self.e = INF, 0, 0, 0, 0, 0, 0
        self.recent = [1] * 8
        self.state = 0


class Parser:
    def __init__(self, model, src):
        self.m = model
        self.src = src
        self.mf = MatchFinder(src)
        self.caches = Caches(model)
        self.plan = []

    def literal_cost(self, state, p, rep0):
        """Cost of the literal at p in `state` (flag included)."""
        m, src = self.m, self.src
        p4 = p & 3
        c = bin1(m.binary[state][p4])
        prev, byte = src[p - 1], src[p]
        c6 = prev >> 6
        if state <= 2:
            hi_cdf = m.lit_hi[p4 * 4 + c6]
            lo_cdf = m.lit_lo[(p4 * 4 + c6) * 16 + (byte >> 4)]
        else:
            mb = src[p - rep0]
            ctx = LAM_CONTEXT[state]
            hi_cdf = m.lam_hi[(ctx * 4 + c6) * 16 + (mb >> 4)]
            if (mb ^ byte) <= 0xF:
                lo_cdf = m.lam_lo[ctx * 16 + (mb & 15)]
            else:
                lo_cdf = m.lit_lo[(p4 * 4 + c6) * 16 + (byte >> 4)]
        return c + sym_cost(hi_cdf, byte >> 4) + sym_cost(lo_cdf, byte & 15)

    def next_token(self, recent8, state, pos, end):
        """(cmd, length, dist): cmd 16 literal, 7 short repeat, 8/12 recent
        distance `dist` (index), 0 new distance."""
        if self.plan:
            return self.plan.pop(0)
        m, src, mf, caches = self.m, self.src, self.mf, self.caches
        window = min(end, pos + 0x1000)
        nodes = [Node(), Node()]
        n0 = nodes[0]
        n0.cost, n0.recent, n0.state = 0, list(recent8), state
        nodes[1].cmd = 18
        top = 1                      # highest initialised node index

        def ensure(idx):
            nonlocal top
            while len(nodes) <= idx:
                nodes.append(Node())
            if top < idx:
                for i in range(top + 1, idx + 1):
                    nodes[i].cost = INF
                top = idx

        rep_lens = [0, 0, 0, 0]
        i = 0
        while True:
            node = nodes[i]
            cur = pos + i
            if i:
                pred = nodes[i - node.len]
                if node.cmd <= 16:
                    node.state = ROWS[node.cmd][pred.state]
                    first = node.cmd
                else:
                    row = 7 if node.e < 2 else (8 if node.e < 18 else 12)
                    node.state = ROWS[row][0]
                    first = node.b
                node.recent = list(pred.recent)
                if first != 7 and first != 16:
                    r = node.recent
                    if first <= 7:
                        r[4:8] = r[3:7]
                        r[4] = node.dist
                    else:
                        k = node.dist & 0xFF
                        chosen = r[4 + k]
                        r[k + 1:k + 5] = r[k:k + 4]
                        r[4] = chosen
            remaining = window - cur
            cap = min(remaining, 348)
            best_k = 0
            for k in range(4):
                d = node.recent[4 + k]
                length = mf.extend(cur - d, cur, 0, cap)
                if k and length == 1:
                    length = 0
                if length > rep_lens[best_k]:
                    best_k = k
                rep_lens[k] = length
            best_rep = rep_lens[best_k]
            if best_rep >= NICE:
                row = 7 if best_rep < 2 else (8 if best_rep < 18 else 12)
                return self.finish(nodes, i, best_rep, best_k, row)
            longest_raw = mf.search(cur)
            longest = min(longest_raw, remaining)
            if longest >= NICE:
                d = mf.matches[-1][0]
                return self.finish(nodes, i, longest, d, 0)
            if i + best_rep + longest == 0:
                return (16, 1, 0)
            ensure(i + max(best_rep, 1))
            p4 = cur & 3
            st = node.state
            rep0 = node.recent[4]
            lit = self.literal_cost(st, cur, rep0)
            nxt = nodes[i + 1]
            if lit + node.cost < nxt.cost:
                nxt.cost, nxt.dist, nxt.len, nxt.cmd = lit + node.cost, 0, 1, 16
            # literal then recent distance 0
            if rep_lens[0]:
                start_len = 1
            elif nxt.cmd == 16:
                start_len = 2
            else:
                start_len = 2
                q = cur + 1
                rem = window - q
                if rem and src[q] == src[q - rep0]:
                    length = mf.extend(q - rep0, q, 1, min(NICE - 1, rem))
                    st2 = ROWS[16][st]
                    pq = q & 3
                    row = 7 if length < 2 else (8 if length < 18 else 12)
                    cost = bin0(m.binary[st2][pq]) + sym_cost(m.command[st2], row) + caches.recent(pq, length)
                    ensure(i + length + 1)
                    tot = (lit + cost + node.cost) & M32
                    t = nodes[i + length + 1]
                    if tot < t.cost:
                        t.cost, t.dist, t.len, t.cmd, t.b, t.c, t.e = tot, 0, length + 1, 17, 16, 0, length
            # recent distances
            b0 = bin0(m.binary[st][p4])
            cmd_cdf = m.command[st]
            for k in range(4):
                top_len = rep_lens[k]
                if start_len > top_len:
                    continue
                d = node.recent[4 + k]
                cost = 0
                if start_len == 1:
                    cost = b0 + sym_cost(cmd_cdf, 7)
                    tot = cost + node.cost
                    if tot < nxt.cost:
                        nxt.cost, nxt.dist, nxt.len, nxt.cmd = tot, k, 1, 7
                    start_len = 2
                    row = 7
                short_end = min(top_len, 17)
                if start_len <= short_end:
                    base = b0 + sym_cost(cmd_cdf, 8 + k)
                    for length in range(start_len, short_end + 1):
                        cost = base + caches.recent(p4, length)
                        tot = cost + node.cost
                        t = nodes[i + length]
                        if tot < t.cost:
                            t.cost, t.dist, t.len, t.cmd = tot, k, length, 8
                    start_len = short_end + 1
                    row = 8
                else:
                    row = 7
                if start_len <= top_len:
                    base = b0 + sym_cost(cmd_cdf, 12 + k)
                    for length in range(start_len, top_len + 1):
                        cost = (base + caches.c[p4 * 64 + length]) if p4 * 64 + length < 2048 else base
                        tot = cost + node.cost
                        t = nodes[i + length]
                        if tot < t.cost:
                            t.cost, t.dist, t.len, t.cmd = tot, k, length, 12
                    start_len = top_len + 1
                    row = 12
                # recent match, literals, recent distance 0
                if cur >= d + 4 and int.from_bytes(src[cur - 4:cur], "little") != int.from_bytes(src[cur - 4 - d:cur - d], "little") and cur + top_len < window:
                    after = cur + top_len
                    nlit = 0
                    found = False
                    while True:
                        if src[after + nlit] == src[after + nlit - d]:
                            found = True
                            break
                        if after + nlit + 1 < window and nlit <= 2:
                            nlit += 1
                            continue
                        break
                    if found and nlit:
                        q = after + nlit
                        l2 = mf.extend(q - d, q, 1, min(NICE - 1, (window - cur) - top_len - nlit))
                        s = ROWS[row][st]
                        c = cost
                        for j in range(nlit):
                            p = after + j
                            c += self.literal_cost(s, p, d)
                            s = ROWS[16][s]
                        pq = q & 3
                        row2 = 7 if l2 < 2 else (8 if l2 < 18 else 12)
                        c += bin0(m.binary[s][pq]) + sym_cost(m.command[s], row2) + caches.recent(pq, l2)
                        span = top_len + nlit + l2
                        ensure(i + span)
                        tot = (c + node.cost) & M32
                        t = nodes[i + span]
                        if tot < t.cost:
                            t.cost, t.dist, t.len, t.cmd, t.b, t.c, t.e = tot, k, span, 17, row, nlit, l2
            # new distances
            if longest > 1:
                ensure(i + longest)
                start = 2 if best_rep + 1 <= 2 else best_rep + 1
                for d, mlen in list(mf.matches):
                    top_m = min(mlen, longest)
                    if start > top_m:
                        continue
                    cls = distance_class(d)
                    base = b0 + sym_cost(cmd_cdf, cls) + distance_cost(m, d)
                    cost = 0
                    for length in range(start, top_m + 1):
                        cost = base + caches.match(cls, p4, length)
                        tot = cost + node.cost
                        t = nodes[i + length]
                        if tot < t.cost:
                            t.cost, t.dist, t.len, t.cmd = tot, d, length, 0
                    start = top_m + 1
                    if cur + top_m < window:
                        after = cur + top_m
                        nlit = 0
                        found = False
                        while True:
                            if src[after + nlit] == src[after + nlit - d]:
                                found = True
                                break
                            if after + nlit + 1 < window and nlit <= 1:
                                nlit += 1
                                continue
                            break
                        if found and nlit:
                            q = after + nlit
                            l2 = mf.extend(q - d, q, 1, min(NICE - 1, (window - cur) - top_m - nlit))
                            s = ROWS[0][st]
                            c = cost
                            for j in range(nlit):
                                p = after + j
                                c += self.literal_cost(s, p, d)
                                s = ROWS[16][s]
                            pq = q & 3
                            row2 = 7 if l2 < 2 else (8 if l2 < 18 else 12)
                            c += bin0(m.binary[s][pq]) + sym_cost(m.command[s], row2) + caches.recent(pq, l2)
                            span = top_m + nlit + l2
                            ensure(i + span)
                            tot = (c + node.cost) & M32
                            t = nodes[i + span]
                            if tot < t.cost:
                                t.cost, t.dist, t.len, t.cmd, t.b, t.c, t.e = tot, d, span, 17, 0, nlit, l2
            i += 1
            if i >= top:
                return self.finish(nodes, None, None, None, None, last=top)

    def finish(self, nodes, i, length, dist, cmd, last=None):
        if last is None:
            if i == 0:
                return (cmd, length, dist)
            while len(nodes) <= i + length:
                nodes.append(Node())
            t = nodes[i + length]
            t.cost, t.dist, t.len, t.cmd = 0, dist, length, cmd
            last = i + length
        # rebuild the path backwards, then emit forwards
        steps = []
        idx = last
        while idx > 0:
            n = nodes[idx]
            steps.append(n)
            idx -= n.len
        plan = []
        for n in reversed(steps):
            if n.cmd == 17:
                first_len = n.len - (n.c + n.e)
                plan.append((n.b, first_len, n.dist))
                for _ in range(n.c):
                    plan.append((16, 1, 0))
                row = 7 if n.e < 2 else (8 if n.e < 18 else 12)
                plan.append((row, n.e, 0))
            else:
                plan.append((n.cmd, n.len, n.dist))
        first = plan.pop(0)
        self.plan = plan
        return first
