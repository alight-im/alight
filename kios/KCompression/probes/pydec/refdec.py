"""LZBITMAP reference decoder — full pipeline."""
import json, subprocess, os, sys

# The directory holding the built harness (probes/harness.c) and allvecs.json; stream.hex is
# written there. Given as the first argument, defaulting to the current directory.
WORK_DIRECTORY = sys.argv[1] if len(sys.argv) > 1 else os.getcwd()

def rle_decode_tracked(nibs, cap):
    """returns (output, nibbles_consumed)"""
    out = []
    i = 0
    while i < len(nibs) and len(out) < cap:
        v = nibs[i]
        if v == 0x0F and out:
            total = 0
            i += 1
            while i < len(nibs):
                c = nibs[i]
                total += c
                i += 1
                if c != 0x0F:
                    break
            run = 3 + total
            out.extend([out[-1]] * run)
        else:
            out.append(v)
            i += 1
    return out[:cap], i

def deinterleave(data):
    out = []
    for b in data:
        out.append(b & 0xF)
        out.append((b >> 4) & 0xF)
    return out

def parse_stream(data):
    assert data[:3] == b'ZBM'
    flags = data[3]
    blocks = []
    pos = 4
    while pos + 6 <= len(data):
        span = data[pos] | data[pos+1] << 8 | data[pos+2] << 16
        usize = data[pos+3] | data[pos+4] << 8 | data[pos+5] << 16
        if span == 0 or span < 6:
            break
        blocks.append((pos, span, usize))
        pos += span
    return flags, blocks

def getbits(data, bitpos, nbits):
    val = 0
    for i in range(nbits):
        p = bitpos + i
        byte = data[p // 8] if 0 <= p // 8 < len(data) else 0
        val |= ((byte >> (p % 8)) & 1) << i
    return val

def decode_compressed_block(blk, usize):
    def le24(o):
        return blk[o] | blk[o+1] << 8 | blk[o+2] << 16
    offA, offB, offC = le24(6), le24(9), le24(12)
    pool = blk[15:]
    secC = blk[offC:]
    nibs = deinterleave(secC)
    modes, consumed = rle_decode_tracked(nibs, 64)
    # slot bitstream starts after consumed nibbles — nibble i is bit i*4 of secC
    bitbase = consumed * 4
    # conversion: disttag from modes; masks from slots
    disttags = [m if m < 3 else 0 for m in modes]
    masks = [0]*64
    slotpos = 0
    # FIT hypothesis: rows with mode in (4,5,6?) consume slots; slot low8 = mask
    # row order: slots assigned to consuming rows in order
    # the 0xff terminator slot ends the list
    slots = []
    pos = bitbase
    while True:
        low8 = getbits(secC, pos, 8)
        two = getbits(secC, pos+8, 2)
        slots.append((low8, two))
        pos += 10
        if len(slots) > 40:
            break
    # assign slots to rows: FIT — rows with mode==4 (or the cmhi pass set)
    # terminator 0xff ends assignment
    si = 0
    for r in range(64):
        if r == 0:
            masks[r] = 0xFF
            continue
        if modes[r] == 4:
            if si < len(slots):
                masks[r] = slots[si][0]
                si += 1
        elif modes[r] == 3:
            masks[r] = 0
    # row reconstruction
    out = bytearray()
    poolcur = 0
    distcur = pos  # distance bytes after slots — FIT
    # hmm — distance stream location unknown yet; sparse vectors have none
    for r in range(64):
        if len(out) >= usize:
            break
        tag = disttags[r]
        if tag == 1:
            dist = getbits(secC, distcur, 8); distcur += 8
        elif tag == 2:
            dist = getbits(secC, distcur, 16); distcur += 16
        else:
            dist = 0
        mask = masks[r]
        for p in range(8):
            if len(out) >= usize:
                break
            if mask & (1 << p):
                out.append(pool[poolcur] if poolcur < len(pool) else 0)
                poolcur += 1
            else:
                src = len(out) - dist
                out.append(out[src] if 0 <= src < len(out) else 0)
    return bytes(out[:usize]), {'modes': modes, 'consumed': consumed, 'slots': slots[:8], 'bitbase': bitbase}

def decode_stream(data):
    flags, blocks = parse_stream(data)
    out = bytearray()
    dbg = []
    for bpos, span, usize in blocks:
        blk = data[bpos:bpos+span]
        if span == usize + 6:
            out.extend(blk[6:6+usize])
        else:
            dec, info = decode_compressed_block(blk, usize)
            out.extend(dec)
            dbg.append(info)
    return bytes(out), dbg

def oracle(stream_hex):
    """decode with apple's implementation via the harness binary"""
    stream_path = os.path.join(WORK_DIRECTORY, 'stream.hex')
    with open(stream_path, 'w') as stream_file:
        stream_file.write(stream_hex)
    r = subprocess.run([os.path.join(WORK_DIRECTORY, 'harness'), stream_path], capture_output=True, text=True)
    return r.stdout.strip()

def main():
    allv = json.load(open(os.path.join(WORK_DIRECTORY, 'allvecs.json')))
    # oracle outputs: use compression_decode_buffer through a swift helper — for now
    # compare structural expectations: decode and check nonzero positions
    for name in ('pos3', 'pos0', 'allzero', 'lit2pos3'):
        stream = bytes.fromhex(allv[name])
        dec, dbg = decode_stream(stream)
        nz = [(i, v) for i, v in enumerate(dec) if v]
        print(f"{name}: decoded {len(dec)} nz={nz[:6]} dbg={dbg[0] if dbg else None}")

if __name__ == '__main__':
    main()
