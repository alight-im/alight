/// An LSB-first bit writer used by DEFLATE.
struct BitWriter {
    private(set) var bytes: [UInt8] = []
    private var buf: UInt64 = 0
    private var count = 0

    mutating func write(_ value: Int, bits n: Int) {
        guard n > 0 else { return }
        buf |= UInt64(value) << UInt64(count)
        count += n
        while count >= 8 {
            bytes.append(UInt8(truncatingIfNeeded: buf))
            buf >>= 8
            count -= 8
        }
    }

    mutating func flushToByte() {
        if count > 0 { bytes.append(UInt8(truncatingIfNeeded: buf)); buf = 0; count = 0 }
    }
}

/// A DEFLATE compressor (LZ77 with hash chains, dynamic Huffman blocks).
public enum KCompressionDeflater {
    /// Compresses `data` into a zlib stream.
    public static func zlibCompress(_ data: [UInt8], level: Int = 6) -> [UInt8] {
        var out: [UInt8] = [0x78, level <= 1 ? 0x01 : (level >= 8 ? 0xDA : 0x9C)]
        out.append(contentsOf: deflate(data, level: level))
        let a = KCompressionAdler32.checksum(data)
        out.append(contentsOf: [UInt8(a >> 24), UInt8((a >> 16) & 0xFF), UInt8((a >> 8) & 0xFF), UInt8(a & 0xFF)])
        return out
    }

    /// Compresses `data` as a raw DEFLATE stream.
    public static func deflateRaw(_ data: [UInt8], level: Int = 5) -> [UInt8] {
        deflate(data, level: level)
    }

    // MARK: Tables

    private static let lengthBase: [Int] = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    private static let lengthExtra: [Int] = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    private static let distBase: [Int] = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
    private static let distExtra: [Int] = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
    private static let clOrder: [Int] = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

    private static let lengthSymbol: [UInt8] = {
        var t = [UInt8](repeating: 0, count: 259)
        for s in 0..<29 {
            let lo = lengthBase[s]
            let hi = s == 28 ? 258 : lengthBase[s + 1] - 1
            for l in lo...hi { t[l] = UInt8(s) }
        }
        t[258] = 28
        return t
    }()

    private static func distSymbol(_ d: Int) -> Int {
        if d <= 4 { return d - 1 }
        let v = d - 1
        let l = Int.bitWidth - v.leadingZeroBitCount - 1
        return (l << 1) + ((v >> (l - 1)) & 1)
    }

    // MARK: Huffman

    /// Computes length-limited Huffman code lengths (limit 15, or 7 for the code-length alphabet).
    public static func codeLengths(_ freqs: [Int], limit: Int) -> [UInt8] {
        var f = freqs
        while true {
            let l = buildLengths(f)
            if (l.max() ?? 0) <= limit { return l }
            for i in 0..<f.count where f[i] > 0 { f[i] = (f[i] + 1) / 2 }
        }
    }

    private static func buildLengths(_ freqs: [Int]) -> [UInt8] {
        var lengths = [UInt8](repeating: 0, count: freqs.count)
        let used = freqs.indices.filter { freqs[$0] > 0 }.sorted { freqs[$0] < freqs[$1] || (freqs[$0] == freqs[$1] && $0 > $1) }
        if used.isEmpty { return lengths }
        if used.count == 1 { lengths[used[0]] = 1; return lengths }
        // Two-queue Huffman construction. Nodes: leaves 0..<n, internals after.
        let n = used.count
        var weight = used.map { freqs[$0] }
        weight.reserveCapacity(2 * n)
        var parent = [Int](repeating: -1, count: 2 * n)
        var leaf = 0, internalHead = n
        var next = n
        func pick() -> Int {
            if leaf < n && (internalHead >= next || weight[leaf] <= weight[internalHead]) { leaf += 1; return leaf - 1 }
            internalHead += 1
            return internalHead - 1
        }
        for _ in 0..<(n - 1) {
            let a = pick(), b = pick()
            weight.append(weight[a] + weight[b])
            parent[a] = next; parent[b] = next
            next += 1
        }
        var depth = [Int](repeating: 0, count: 2 * n)
        for i in stride(from: next - 2, through: 0, by: -1) { depth[i] = depth[parent[i]] + 1 }
        for (k, sym) in used.enumerated() { lengths[sym] = UInt8(depth[k]) }
        return lengths
    }

    /// Canonical, bit-reversed codes for `lengths`.
    static func codes(for lengths: [UInt8]) -> [Int] {
        var blCount = [Int](repeating: 0, count: 16)
        for l in lengths { blCount[Int(l)] += 1 }
        blCount[0] = 0
        var next = [Int](repeating: 0, count: 16)
        var code = 0
        for b in 1...15 { code = (code + blCount[b - 1]) << 1; next[b] = code }
        var out = [Int](repeating: 0, count: lengths.count)
        for (i, l) in lengths.enumerated() where l != 0 {
            var c = next[Int(l)]
            next[Int(l)] += 1
            var r = 0
            for _ in 0..<Int(l) { r = (r << 1) | (c & 1); c >>= 1 }
            out[i] = r
        }
        return out
    }

    // MARK: LZ77

    private struct Tokens {
        var lit: [UInt16] = []    // literal byte, or length-3 when dist > 0
        var dist: [UInt16] = []   // 0 for literals
    }

    private static func deflate(_ data: [UInt8], level: Int) -> [UInt8] {
        var w = BitWriter()
        if data.isEmpty {
            w.write(1, bits: 1); w.write(1, bits: 2); w.write(0, bits: 7) // fixed block, end-of-block
            w.flushToByte()
            return w.bytes
        }
        if level <= 0 {
            storedBlocks(data, into: &w)
            return w.bytes
        }
        let maxChain = level >= 9 ? 256 : (level >= 6 ? 64 : (level >= 3 ? 24 : 8))
        let n = data.count
        let hashBits = 15
        var head = [Int32](repeating: -1, count: 1 << hashBits)
        var prev = [Int32](repeating: -1, count: 1 << 15)
        var tokens = Tokens()
        tokens.lit.reserveCapacity(1 << 16); tokens.dist.reserveCapacity(1 << 16)

        data.withUnsafeBufferPointer { d in
            @inline(__always) func hash(_ i: Int) -> Int {
                let v = (UInt32(d[i]) << 16) | (UInt32(d[i + 1]) << 8) | UInt32(d[i + 2])
                return Int((v &* 2_654_435_761) >> UInt32(32 - hashBits))
            }
            @inline(__always) func insert(_ i: Int) {
                guard i + 2 < n else { return }
                let h = hash(i)
                prev[i & 0x7FFF] = head[h]
                head[h] = Int32(i)
            }
            func longest(_ i: Int) -> (len: Int, dist: Int) {
                guard i + 2 < n else { return (0, 0) }
                var cand = Int(head[hash(i)])
                var bestLen = 2, bestDist = 0
                var chain = maxChain
                let maxLen = Swift.min(258, n - i)
                while cand >= 0, chain > 0 {
                    let dist = i - cand
                    if dist > 32768 || dist <= 0 { break }
                    if d[cand + bestLen] == d[i + bestLen] {
                        var l = 0
                        if let base = d.baseAddress {
                            while l + 8 <= maxLen,
                                  UnsafeRawPointer(base.advanced(by: cand + l)).loadUnaligned(as: UInt64.self)
                                    == UnsafeRawPointer(base.advanced(by: i + l)).loadUnaligned(as: UInt64.self)
                            {
                                l += 8
                            }
                        }
                        while l < maxLen && d[cand + l] == d[i + l] { l += 1 }
                        if l > bestLen { bestLen = l; bestDist = dist; if l >= maxLen { break } }
                    }
                    let p = Int(prev[cand & 0x7FFF])
                    if p >= cand { break }
                    cand = p
                    chain -= 1
                }
                return bestLen >= 3 ? (bestLen, bestDist) : (0, 0)
            }

            var i = 0
            while i < n {
                var m = longest(i)
                if m.len >= 3 && m.len < 32 && i + 1 < n && level >= 4 {
                    insert(i)
                    let m2 = longest(i + 1)
                    if m2.len > m.len {
                        tokens.lit.append(UInt16(d[i])); tokens.dist.append(0)
                        i += 1
                        m = m2
                        // fall through to emit m2 below (position i already advanced; i itself is not yet inserted)
                        tokens.lit.append(UInt16(m.len - 3)); tokens.dist.append(UInt16(m.dist))
                        for k in 0..<m.len { insert(i + k) }
                        i += m.len
                        if tokens.lit.count >= 1 << 16 { writeBlock(tokens, &w, final: false); tokens = Tokens() }
                        continue
                    }
                    if m.len >= 3 {
                        tokens.lit.append(UInt16(m.len - 3)); tokens.dist.append(UInt16(m.dist))
                        for k in 1..<m.len { insert(i + k) }
                        i += m.len
                        if tokens.lit.count >= 1 << 16 { writeBlock(tokens, &w, final: false); tokens = Tokens() }
                        continue
                    }
                }
                if m.len >= 3 {
                    tokens.lit.append(UInt16(m.len - 3)); tokens.dist.append(UInt16(m.dist))
                    for k in 0..<m.len { insert(i + k) }
                    i += m.len
                } else {
                    tokens.lit.append(UInt16(d[i])); tokens.dist.append(0)
                    insert(i)
                    i += 1
                }
                if tokens.lit.count >= 1 << 16 { writeBlock(tokens, &w, final: false); tokens = Tokens() }
            }
        }
        writeBlock(tokens, &w, final: true)
        w.flushToByte()
        return w.bytes
    }

    private static func storedBlocks(_ data: [UInt8], into w: inout BitWriter) {
        var i = 0
        while i < data.count {
            let end = Swift.min(i + 65535, data.count)
            let len = end - i
            w.write(end == data.count ? 1 : 0, bits: 1)
            w.write(0, bits: 2)
            w.flushToByte()
            w.write(len, bits: 16); w.write(~len & 0xFFFF, bits: 16)
            for b in data[i..<end] { w.write(Int(b), bits: 8) }
            i = end
        }
    }

    private static func writeBlock(_ t: Tokens, _ w: inout BitWriter, final: Bool) {
        var litFreq = [Int](repeating: 0, count: 286)
        var distFreq = [Int](repeating: 0, count: 30)
        for k in 0..<t.lit.count {
            if t.dist[k] == 0 { litFreq[Int(t.lit[k])] += 1 } else {
                litFreq[257 + Int(lengthSymbol[Int(t.lit[k]) + 3])] += 1
                distFreq[distSymbol(Int(t.dist[k]))] += 1
            }
        }
        litFreq[256] = 1
        if distFreq.allSatisfy({ $0 == 0 }) { distFreq[0] = 1 }
        let litLen = codeLengths(litFreq, limit: 15)
        let distLen = codeLengths(distFreq, limit: 15)
        let litCode = codes(for: litLen), distCode = codes(for: distLen)

        var nlit = 286; while nlit > 257 && litLen[nlit - 1] == 0 { nlit -= 1 }
        var ndist = 30; while ndist > 1 && distLen[ndist - 1] == 0 { ndist -= 1 }
        // Run-length encode the code lengths.
        let all = Array(litLen[0..<nlit]) + Array(distLen[0..<ndist])
        var rle: [(sym: Int, extra: Int)] = []
        var i = 0
        while i < all.count {
            let v = all[i]
            var run = 1
            while i + run < all.count && all[i + run] == v { run += 1 }
            var remaining = run
            if v == 0 {
                while remaining >= 11 { let r = Swift.min(remaining, 138); rle.append((18, r - 11)); remaining -= r }
                if remaining >= 3 { rle.append((17, remaining - 3)); remaining = 0 }
                while remaining > 0 { rle.append((0, 0)); remaining -= 1 }
            } else {
                rle.append((Int(v), 0)); remaining -= 1
                while remaining >= 3 { let r = Swift.min(remaining, 6); rle.append((16, r - 3)); remaining -= r }
                while remaining > 0 { rle.append((Int(v), 0)); remaining -= 1 }
            }
            i += run
        }
        var clFreq = [Int](repeating: 0, count: 19)
        for r in rle { clFreq[r.sym] += 1 }
        let clLen = codeLengths(clFreq, limit: 7)
        let clCode = codes(for: clLen)
        var ncl = 19; while ncl > 4 && clLen[clOrder[ncl - 1]] == 0 { ncl -= 1 }

        w.write(final ? 1 : 0, bits: 1)
        w.write(2, bits: 2)
        w.write(nlit - 257, bits: 5); w.write(ndist - 1, bits: 5); w.write(ncl - 4, bits: 4)
        for k in 0..<ncl { w.write(Int(clLen[clOrder[k]]), bits: 3) }
        for r in rle {
            w.write(clCode[r.sym], bits: Int(clLen[r.sym]))
            if r.sym == 16 { w.write(r.extra, bits: 2) } else if r.sym == 17 { w.write(r.extra, bits: 3) } else if r.sym == 18 { w.write(r.extra, bits: 7) }
        }
        for k in 0..<t.lit.count {
            if t.dist[k] == 0 {
                let s = Int(t.lit[k])
                w.write(litCode[s], bits: Int(litLen[s]))
            } else {
                let len = Int(t.lit[k]) + 3
                let ls = Int(lengthSymbol[len])
                w.write(litCode[257 + ls], bits: Int(litLen[257 + ls]))
                w.write(len - lengthBase[ls], bits: lengthExtra[ls])
                let d = Int(t.dist[k])
                let ds = distSymbol(d)
                w.write(distCode[ds], bits: Int(distLen[ds]))
                w.write(d - distBase[ds], bits: distExtra[ds])
            }
        }
        w.write(litCode[256], bits: Int(litLen[256]))
    }
}

public enum KCompressionAdler32 {
    public static func checksum(_ bytes: [UInt8]) -> UInt32 {
        bytes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return 1 }
            return Adler32Checksum.checksum(base, count: buffer.count)
        }
    }
}

/// The Adler-32 checksum used by zlib streams.
public typealias Adler32 = KCompressionAdler32
