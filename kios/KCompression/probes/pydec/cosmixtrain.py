"""Reference trainer for cosmix models: model_update and model_save_codec."""
K = 0x9E3779B1
M32 = 0xFFFFFFFF
QUANT16 = [0, 1, 2, 3, 4, 4, 5, 5, 5, 6, 6, 6, 7, 7, 7, 7, 8, 8, 8, 8, 9, 9, 9, 10, 10, 10, 11, 11,
           12, 13, 14, 15, 0]


class Slot:
    __slots__ = ("ones", "total", "check")

    def __init__(self, ones=1, total=2):
        self.ones, self.total, self.check = ones, total, 0

    def nibble(self):
        return QUANT16[((self.ones << 16) // self.total) >> 11]

    def read_and_update(self, check, bit):
        n = self.nibble() if (self.check ^ check) & 0xF == 0 else 8
        if self.total > 0xFFFF0000:
            self.total -= self.total >> 1
            self.ones >>= 1
        self.ones += 4 * bit
        self.total += 4
        self.check = check & 0xFF
        return n


class Model:
    def __init__(self, level):
        self.level = level
        self.bits = 20 + level
        self.entries = (1 << self.bits) | 0x100
        self.hashed, self.order1 = {}, {}
        self.mixA, self.mixB, self.final = {}, {}, {}

    @staticmethod
    def _get(table, index, ones=1, total=2):
        s = table.get(index)
        if s is None:
            s = table[index] = Slot(ones, total)
        return s

    def update(self, data):
        shift = 32 - self.bits
        prev = 0x20
        o2 = o3 = o4 = o5 = o6 = word = 0
        for c in data:
            hashes = [o2, o3, o4, o5, o6, word]
            bases = [h >> shift for h in hashes]
            partial = 1
            for i in range(7, -1, -1):
                y = (c >> i) & 1
                n0 = self._get(self.order1, (prev << 8) + partial).read_and_update(partial, y)
                n = [self._get(self.hashed, b + partial).read_and_update(h & 0xFF, y) for b, h in zip(bases, hashes)]
                ma = self._get(self.mixA, n[0] << 8 | n[1] << 4 | n[2], 4, 8).read_and_update(0, y)
                mb = self._get(self.mixB, n[3] << 8 | n[4] << 4 | n[5], 4, 8).read_and_update(0, y)
                self._get(self.final, n0 << 8 | ma << 4 | mb, 4, 8).read_and_update(0, y)
                partial = (partial << 1) | y
            word = 0 if c < 0x21 else ((word + c) * K) & M32
            o6 = ((o5 + c) * K) & M32
            o5 = ((o4 + c) * K) & M32
            o4 = ((o3 + c) * K) & M32
            o3 = ((o2 + c) * K) & M32
            o2 = ((c | (prev << 8)) * K) & M32
            prev = c

    def codec(self, codec_id):
        def slots(table, count, ones=1, total=2):
            out = bytearray()
            for i in range(count):
                s = table.get(i) or Slot(ones, total)
                out.append((s.check & 0xF) | s.nibble() << 4)
            return out
        out = bytearray(codec_id.to_bytes(4, "little") + (1).to_bytes(2, "little") + self.level.to_bytes(2, "little"))
        out += slots(self.hashed, self.entries)
        out += slots(self.order1, 0x10000)
        out += slots(self.mixA, 0x1000, 4, 8)
        out += slots(self.mixB, 0x1000, 4, 8)
        for i in range(0x1000):
            s = self.final.get(i) or Slot(4, 8)
            p = ((s.ones << 16) // s.total) >> 8
            out.append(max(p, 1) & 0xFF)
        return bytes(out)
