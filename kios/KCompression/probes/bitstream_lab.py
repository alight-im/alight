"""LZBITMAP compressed-row bitstream analysis lab.

Loads all probe vectors, parses container structure, exposes sections
as bit/nibble streams for hypothesis testing. Usage:
    python3 bitstream_lab.py            # prints corpus summary table
Hypothesis tests go in test_* functions at bottom.
"""
import os, sys

PROBE_DIR = os.path.dirname(os.path.abspath(__file__))

def load_vectors():
    vecs = {}
    for fname in os.listdir(PROBE_DIR):
        if not fname.endswith('.txt'):
            continue
        path = os.path.join(PROBE_DIR, fname)
        for line in open(path):
            line = line.strip()
            if ': ' not in line:
                continue
            name, rest = line.split(': ', 1)
            hexs = rest.split()[0] if ' ' in rest else rest
            if len(hexs) < 40 or not all(c in '0123456789abcdef' for c in hexs):
                continue
            try:
                vecs[f"{fname}:{name}"] = bytes.fromhex(hexs)
            except ValueError:
                pass
    return vecs

def parse_stream(b):
    """Parse a full LZBITMAP stream. Returns dict of first-block fields."""
    if len(b) < 19 or b[:3] != b'ZBM':
        return None
    span = b[4] | b[5] << 8 | b[6] << 16
    unc = b[7] | b[8] << 8 | b[9] << 16
    A = b[10] | b[11] << 8 | b[12] << 16
    B = b[13] | b[14] << 8 | b[15] << 16
    C = b[16] | b[17] << 8 | b[18] << 16
    return {
        'span': span, 'unc': unc, 'A': A, 'B': B, 'C': C,
        'lit': b[19:A+4],
        'secA': b[A+4:B+4],
        'secB': b[B+4:C+4],
        'secC': b[C+4:4+span],
    }

def bits_lsb(data):
    return [1 if byte & (1 << bit) else 0 for byte in data for bit in range(8)]

def bits_msb(data):
    return [1 if byte & (0x80 >> bit) else 0 for byte in data for bit in range(8)]

def nibbles_lo_first(data):
    out = []
    for byte in data:
        out.extend([byte & 0xf, byte >> 4])
    return out

def nibbles_hi_first(data):
    out = []
    for byte in data:
        out.extend([byte >> 4, byte & 0xf])
    return out

def field(bits, start, width):
    """LSB-first binary field value."""
    return sum(bits[start + i] << i for i in range(width) if start + i < len(bits))

if __name__ == '__main__':
    vecs = load_vectors()
    rows = []
    for name, b in sorted(vecs.items()):
        p = parse_stream(b)
        if p and p['unc'] == 512:
            rows.append(f"{name}: lit={p['lit'][:24].hex()} secA={p['secA'].hex()} secB={p['secB'].hex()} secC={p['secC'][:12].hex()}")
    print(f"{len(rows)} parsed vectors")
    print("\n".join(rows[:8]))
