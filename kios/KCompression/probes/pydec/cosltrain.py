"""Reference trainer for cosl models: model_update and model_save_codec."""
K = 0x9E3779B1
M32 = 0xFFFFFFFF
QUANTIZER = [0, 1, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 5, 5] + [6] * 6 + [7] * 8 + [8] * 8 + \
            [9] * 6 + [10] * 6 + [11] * 4 + [12] * 4 + [13, 13, 14, 15, 15]
assert len(QUANTIZER) == 65


class Counter:
    __slots__ = ("ones", "total")

    def __init__(self):
        self.ones, self.total = 1, 2

    def update(self, bit):
        if self.total >= 0xFFFF0000:
            o, t = self.ones - (self.ones >> 1), self.total - (self.total >> 1)
            self.ones, self.total = (o - 1 if o == t else o), t
        self.ones += bit
        self.total += 1

    def nibble(self):
        return QUANTIZER[(((self.ones << 16) + (self.total >> 1)) // self.total) >> 10]

    def probability(self):
        p = ((self.ones << 8) + (self.total >> 1)) // self.total
        return min(max(p, 1), 255)


class Model:
    def __init__(self, level):
        self.level = level
        self.bits = 18 + level
        self.entries = (0x40000 << level) | 0x100
        self.hashed = {}          # sparse: index -> Counter
        self.order1 = {}
        self.mixer = {}

    @staticmethod
    def _get(table, index):
        c = table.get(index)
        if c is None:
            c = table[index] = Counter()
        return c

    def update(self, data):
        shift = 32 - self.bits
        for training in (True, False):
            prev, h2, h3, h4, word = 0x20, 0, 0, 0, 0
            for c in data:
                b2, b4, bw = h2 >> shift, h4 >> shift, word >> shift
                partial = 1
                for i in range(7, -1, -1):
                    y = (c >> i) & 1
                    counters = [self._get(self.order1, (prev << 8) + partial),
                                self._get(self.hashed, b2 + partial),
                                self._get(self.hashed, b4 + partial),
                                self._get(self.hashed, bw + partial)]
                    if training:
                        for counter in counters:
                            counter.update(y)
                    else:
                        q = [counter.nibble() for counter in counters]
                        self._get(self.mixer, q[0] << 12 | q[1] << 8 | q[2] << 4 | q[3]).update(y)
                    partial = (partial << 1) | y
                new_h2 = ((c | (prev << 8)) * K) & M32
                new_h3 = ((h2 + c) * K) & M32
                h4 = ((h3 + c) * K) & M32
                h2, h3 = new_h2, new_h3
                low = c + 0x20 if 0x41 <= c <= 0x5A else c
                word = ((word + low) * K) & M32 if 0x41 <= (low & 0xDF) <= 0x5A or low >= 0x80 else 0
                prev = c

    def codec(self, codec_id):
        fresh = Counter()
        def nib(table, i):
            return (table.get(i) or fresh).nibble()
        out = bytearray(codec_id.to_bytes(4, "little") + (0x1000).to_bytes(2, "little") + self.level.to_bytes(2, "little"))
        for i in range(0, self.entries, 2):
            out.append(nib(self.hashed, i) | nib(self.hashed, i + 1) << 4)
        for i in range(0, 0x10000, 2):
            out.append(nib(self.order1, i) | nib(self.order1, i + 1) << 4)
        for i in range(0x10000):
            out.append((self.mixer.get(i) or fresh).probability())
        return bytes(out)
