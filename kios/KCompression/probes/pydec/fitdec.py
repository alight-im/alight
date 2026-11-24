"""LZBITMAP reference decoder — full model with distance section."""
import json, subprocess, os, sys

# The directory holding the built harness (probes/harness.c) and allvecs.json; stream.hex is
# written there. Given as the first argument, defaulting to the current directory.
WORK_DIRECTORY = sys.argv[1] if len(sys.argv) > 1 else os.getcwd()

def rle_decode_tracked(nibs, cap):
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
                if c != 0x0F: break
            out.extend([out[-1]] * (3 + total))
        else:
            out.append(v); i += 1
    return out[:cap], i

def deinterleave(data):
    out = []
    for b in data:
        out.append(b & 0xF); out.append((b >> 4) & 0xF)
    return out

def getbits(data, bitpos, nbits):
    val = 0
    for i in range(nbits):
        p = bitpos + i
        byte = data[p // 8] if 0 <= p // 8 < len(data) else 0
        val |= ((byte >> (p % 8)) & 1) << i
    return val

def le24(b, o): return b[o] | b[o+1] << 8 | b[o+2] << 16

def decode_compressed_block(blk, usize):
    offA, offB, offC = le24(blk, 6), le24(blk, 9), le24(blk, 12)
    pool = blk[15:offA]           # literal pool: block+15 .. section A
    distsec = blk[offA:offB]      # distance stream: section A..B
    secC = blk[offC:]             # command stream: section C..end
    nibs = deinterleave(secC)
    nrows = max(64, (usize + 7) // 8)
    modes, consumed = rle_decode_tracked(nibs, nrows)
    bitbase = ((consumed + 1) // 2) * 8
    # slots: 10 bits each LSB-first (low8 mask, 2bit distance-size tag);
    # slot0 zero header; mode n >= 4 -> slot index n-3; mode 3 = plain copy
    masks = [0]*nrows
    disttags = [0]*nrows
    for r in range(nrows):
        if r == 0:
            masks[r] = 0xFF
        elif modes[r] >= 4:
            si = modes[r] - 3
            masks[r] = getbits(secC, bitbase + si*10, 8)
            disttags[r] = getbits(secC, bitbase + si*10 + 8, 2)
        if modes[r] in (1, 2):
            disttags[r] = modes[r]
    out = bytearray()
    poolcur = 0
    distcur = 0
    dist = 8
    for r in range(nrows):
        if len(out) >= usize: break
        tag = disttags[r]
        if tag == 1:
            dist = distsec[distcur] if distcur < len(distsec) else 8
            distcur += 1
        elif tag == 2:
            dist = (distsec[distcur] | distsec[distcur+1] << 8) if distcur+1 < len(distsec) else 8
            distcur += 2
        mask = masks[r]
        for p in range(8):
            if len(out) >= usize: break
            if mask & (1 << p):
                out.append(pool[poolcur] if poolcur < len(pool) else 0)
                poolcur += 1
            else:
                srci = len(out) - dist
                out.append(out[srci] if 0 <= srci < len(out) else 0)
    return bytes(out[:usize])

def decode_stream(data):
    pos = 4
    out = bytearray()
    while pos + 6 <= len(data):
        span = data[pos] | data[pos+1] << 8 | data[pos+2] << 16
        usize = data[pos+3] | data[pos+4] << 8 | data[pos+5] << 16
        if span < 6: break
        blk = data[pos:pos+span]
        if span == usize + 6:
            out.extend(blk[6:6+usize])
        else:
            out.extend(decode_compressed_block(blk, usize))
        pos += span
    return bytes(out)

def oracle(stream_hex):
    stream_path = os.path.join(WORK_DIRECTORY, 'stream.hex')
    with open(stream_path, 'w') as stream_file:
        stream_file.write(stream_hex)
    r = subprocess.run([os.path.join(WORK_DIRECTORY, 'harness'), stream_path], capture_output=True, text=True)
    line = r.stdout.strip()
    n, hexs = line.split(':', 1)
    return bytes.fromhex(hexs) if hexs else b''

def main():
    allv = json.load(open(os.path.join(WORK_DIRECTORY, 'allvecs.json')))
    passed, failed = [], []
    for name in sorted(allv):
        exp = oracle(allv[name])
        dec = decode_stream(bytes.fromhex(allv[name]))
        if dec == exp:
            passed.append(name)
        else:
            fm = next((i for i in range(min(len(dec), len(exp))) if dec[i] != exp[i]), min(len(dec), len(exp)))
            failed.append(f"{name}@{fm}")
    print(f"pass {len(passed)}/{len(allv)}")
    if failed: print(f"fail: {failed}")

if __name__ == '__main__':
    main()
