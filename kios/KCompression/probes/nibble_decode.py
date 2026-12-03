"""Nibble-stream deinterleave + RLE decode for LZBITMAP secC streams.

The decode pipeline step 3: secC bytes split into lo/hi nibble streams,
each independently RLE-decoded (0xf nibbles chain run counts in units of 15,
followed by the repeated fill nibble — the same primitive as the byte-level
engine, applied to nibbles).

CONFIRMED: the hi-nibble decoded stream is a PER-ROW MODE ARRAY:
- value 5 marks literal/dense rows at index (row-1) — validated on
  z2L1 (ff@3 -> hi[2]=5), z3L1 (ff@4 -> hi[3]=5), z2L1z2L1 (ff@3,6 ->
  hi[2]=5, hi[5]=5) simultaneously.
- value 6, 3, 0 roles under investigation (0 = zero-row fill or padding,
  3 appears in early positions, 6 in z2L1 hi[1]).

NOTE: the RLE count semantics here are a first-pass approximation —
truncation artifacts appear at stream tails; exact escape chaining
(count includes/excludes first 0xf) is specified in SPEC.md, LZBITMAP section.
"""
def deinterleave(data):
    lo = [b & 0xf for b in data]
    hi = [b >> 4 for b in data]
    return lo, hi

def rle_decode_nibbles(stream):
    out = []
    i = 0
    while i < len(stream):
        v = stream[i]
        if v != 0xf:
            out.append(v)
            i += 1
        else:
            j = i + 1
            total = 0
            while j < len(stream) and stream[j] == 0xf:
                total += 15
                j += 1
            if j >= len(stream):
                out.append(('trunc', total))
                return out, i
            total += stream[j]
            j += 1
            if j >= len(stream):
                out.append(('trunc2', total))
                return out, i
            fill = stream[j]
            j += 1
            out.extend([fill] * total)
            i = j
    return out, i
