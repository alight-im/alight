/// Errors raised while inflating a DEFLATE stream.
enum InflateError: Error, Equatable {
    /// The stream ended before the final block completed. `partial` output is still available.
    case truncated
    /// The stream is malformed.
    case invalid
    /// The destination limit was reached and the caller requested a partial result.
    case outputLimitReached
}

/// A canonical Huffman decoding table with a fast primary lookup.
private struct HuffmanTable {
    static let fastBits = 10
    /// `fast[code]` = `symbol << 4 | length` for codes of up to `fastBits` bits (LSB-first order), 0 when longer.
    var fast = [UInt16](repeating: 0, count: 1 << HuffmanTable.fastBits)
    var count = [UInt16](repeating: 0, count: 16)
    var symbol = [UInt16]()

    /// Builds a table from code lengths. Returns `nil` for over-subscribed codes.
    init?(lengths: [UInt8]) {
        symbol = [UInt16](repeating: 0, count: lengths.count)
        for l in lengths { count[Int(l)] += 1 }
        count[0] = 0
        var left = 1
        for len in 1...15 {
            left <<= 1
            left -= Int(count[len])
            if left < 0 { return nil }
        }
        var offs = [UInt16](repeating: 0, count: 16)
        for len in 1..<15 { offs[len + 1] = offs[len] + count[len] }
        for (sym, l) in lengths.enumerated() where l != 0 {
            symbol[Int(offs[Int(l)])] = UInt16(sym)
            offs[Int(l)] += 1
        }
        // Fast table: enumerate canonical codes.
        var code = 0
        var index = 0
        for len in 1...15 {
            let n = Int(count[len])
            if len <= HuffmanTable.fastBits {
                for k in 0..<n {
                    let c = code + k
                    let sym = symbol[index + k]
                    // Reverse `len` bits since the stream is LSB-first.
                    var rev = 0
                    var cc = c
                    for _ in 0..<len { rev = (rev << 1) | (cc & 1); cc >>= 1 }
                    var f = rev
                    let entry = UInt16(truncatingIfNeeded: (Int(sym) << 4) | len)
                    while f < (1 << HuffmanTable.fastBits) { fast[f] = entry; f += 1 << len }
                }
            }
            code = (code + n) << 1
            index += n
        }
    }
}

/// Mutable DEFLATE output storage. A caller with a known decoded size gets one allocation and indexed writes;
/// unknown-size streams grow geometrically.
private final class InflateOutputBuffer {
    private var storage: UnsafeMutablePointer<UInt8>?
    private var capacity = 0
    private(set) var count = 0

    init(initialCapacity: Int) {
        if initialCapacity > 0 {
            storage = .allocate(capacity: initialCapacity)
            capacity = initialCapacity
        }
    }

    deinit { storage?.deallocate() }

    var bytes: [UInt8] {
        guard count > 0, let storage else { return [] }
        return Array(UnsafeBufferPointer(start: storage, count: count))
    }

    @inline(__always)
    func append(_ byte: UInt8) -> Bool {
        guard count < Int.max else { return false }
        let newCount = count + 1
        guard reserve(newCount), let storage else { return false }
        storage[count] = byte
        count = newCount
        return true
    }

    @inline(__always)
    func append(contentsOf source: UnsafeBufferPointer<UInt8>) -> Bool {
        let (newCount, overflow) = count.addingReportingOverflow(source.count)
        guard !overflow, reserve(newCount) else { return false }
        if source.count > 0, let base = source.baseAddress, let storage {
            storage.advanced(by: count).update(from: base, count: source.count)
        }
        count = newCount
        return true
    }

    @inline(__always)
    func appendBackReference(distance: Int, length: Int) -> Bool {
        guard distance > 0, distance <= count else { return false }
        let (newCount, overflow) = count.addingReportingOverflow(length)
        guard !overflow, reserve(newCount), let storage else { return false }
        let target = storage.advanced(by: count)
        let source = target.advanced(by: -distance)
        copyOverlappingBackReference(source: source, target: target, distance: distance, length: length)
        count = newCount
        return true
    }

    @inline(__always)
    private func copyOverlappingBackReference(source: UnsafePointer<UInt8>, target: UnsafeMutablePointer<UInt8>, distance: Int, length: Int) {
        if distance >= length {
            UnsafeMutableRawPointer(target).copyMemory(from: UnsafeRawPointer(source), byteCount: length)
            return
        }
        if distance == 1 {
            target.update(repeating: source[0], count: length)
            return
        }
        if distance >= 8 {
            var copied = 0
            while copied + 16 <= length, distance >= 16 {
                copy16(from: source.advanced(by: copied), to: target.advanced(by: copied))
                copied += 16
            }
            while copied + 8 <= length {
                copy8(from: source.advanced(by: copied), to: target.advanced(by: copied))
                copied += 8
            }
            while copied < length {
                target[copied] = source[copied]
                copied += 1
            }
            return
        }
        var copied = 0
        while copied + 4 <= length {
            target[copied] = source[copied]
            target[copied + 1] = source[copied + 1]
            target[copied + 2] = source[copied + 2]
            target[copied + 3] = source[copied + 3]
            copied += 4
        }
        while copied < length {
            target[copied] = source[copied]
            copied += 1
        }
    }

    @inline(__always)
    private func copy8(from source: UnsafePointer<UInt8>, to destination: UnsafeMutablePointer<UInt8>) {
        let value = UnsafeRawPointer(source).loadUnaligned(as: UInt64.self)
        UnsafeMutableRawPointer(destination).storeBytes(of: value, as: UInt64.self)
    }

    @inline(__always)
    private func copy16(from source: UnsafePointer<UInt8>, to destination: UnsafeMutablePointer<UInt8>) {
        copy8(from: source, to: destination)
        copy8(from: source.advanced(by: 8), to: destination.advanced(by: 8))
    }

    @inline(__always)
    private func reserve(_ required: Int) -> Bool {
        guard required >= 0 else { return false }
        guard required > capacity else { return true }
        let doubled = capacity == 0 ? 64 : (capacity <= Int.max / 2 ? capacity * 2 : required)
        let newCapacity = Swift.max(required, doubled)
        let newStorage = UnsafeMutablePointer<UInt8>.allocate(capacity: newCapacity)
        if count > 0, let storage { newStorage.update(from: storage, count: count) }
        storage?.deallocate()
        storage = newStorage
        capacity = newCapacity
        return true
    }
}

/// A DEFLATE (RFC 1951) / zlib (RFC 1950) decompressor.
struct Inflater {
    private let input: [UInt8]
    private var pos: Int
    private var bitBuf: UInt64 = 0
    private var bitCount = 0
    private let maxOutputCount: Int?
    private let stopAtOutputCount: Bool
    /// Decoded bytes; valid even after a thrown `truncated` error.
    private let decodedOutput: InflateOutputBuffer

    private var output: [UInt8] { decodedOutput.bytes }

    private static let lengthBase: [Int] = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    private static let lengthExtra: [Int] = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    private static let distBase: [Int] = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
    private static let distExtra: [Int] = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
    private static let clOrder: [Int] = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

    private init(input: [UInt8], start: Int, outputCapacity: Int?, maxOutputCount: Int?, stopAtOutputCount: Bool) {
        self.input = input
        pos = start
        self.maxOutputCount = maxOutputCount
        self.stopAtOutputCount = stopAtOutputCount
        decodedOutput = InflateOutputBuffer(initialCapacity: Swift.max(outputCapacity ?? 0, 0))
    }

    /// Inflates a zlib stream (2-byte header, DEFLATE data, Adler-32 trailer ignored if absent).
    ///
    /// When the stream is truncated the thrown error is `.truncated` and `partial` carries what was decoded.
    static func inflateZlib(
        _ data: [UInt8], tolerateTruncation: Bool = false, outputCapacity: Int? = nil,
        maxOutputCount: Int? = nil, stopAtOutputCount: Bool = false
    ) throws -> [UInt8] {
        guard data.count >= 2 else { throw InflateError.truncated }
        let cmf = Int(data[0]), flg = Int(data[1])
        guard cmf & 0x0F == 8, (cmf << 8 | flg) % 31 == 0, flg & 0x20 == 0 else { throw InflateError.invalid }
        var inf = Inflater(
            input: data, start: 2, outputCapacity: outputCapacity,
            maxOutputCount: maxOutputCount, stopAtOutputCount: stopAtOutputCount
        )
        do { try inf.run() } catch InflateError.truncated where tolerateTruncation { return inf.output }
        catch InflateError.outputLimitReached where stopAtOutputCount { return inf.output }
        return inf.output
    }

    /// Inflates raw DEFLATE data.
    static func inflateRaw(
        _ data: [UInt8], tolerateTruncation: Bool = false, outputCapacity: Int? = nil,
        maxOutputCount: Int? = nil, stopAtOutputCount: Bool = false
    ) throws -> [UInt8] {
        var inf = Inflater(
            input: data, start: 0, outputCapacity: outputCapacity,
            maxOutputCount: maxOutputCount, stopAtOutputCount: stopAtOutputCount
        )
        do { try inf.run() } catch InflateError.truncated where tolerateTruncation { return inf.output }
        catch InflateError.outputLimitReached where stopAtOutputCount { return inf.output }
        return inf.output
    }

    private mutating func need(_ n: Int) throws {
        while bitCount < n {
            guard pos < input.count else { throw InflateError.truncated }
            bitBuf |= UInt64(input[pos]) << UInt64(bitCount)
            pos += 1
            bitCount += 8
        }
    }

    private mutating func bits(_ n: Int) throws -> Int {
        if n == 0 { return 0 }
        try need(n)
        let v = Int(bitBuf & ((1 << UInt64(n)) - 1))
        bitBuf >>= UInt64(n)
        bitCount -= n
        return v
    }

    private mutating func decode(_ h: HuffmanTable) throws -> Int {
        // Refill opportunistically for the fast path.
        while bitCount < 15, pos < input.count {
            bitBuf |= UInt64(input[pos]) << UInt64(bitCount)
            pos += 1
            bitCount += 8
        }
        let e = h.fast[Int(bitBuf & UInt64((1 << HuffmanTable.fastBits) - 1))]
        if e != 0 {
            let len = Int(e & 0xF)
            if len <= bitCount {
                bitBuf >>= UInt64(len)
                bitCount -= len
                return Int(e >> 4)
            }
            throw InflateError.truncated
        }
        // Slow canonical path.
        var code = 0, first = 0, index = 0
        var len = 1
        var buf = bitBuf
        while len <= 15 {
            if len > bitCount { throw InflateError.truncated }
            code |= Int(buf & 1)
            buf >>= 1
            let c = Int(h.count[len])
            if code - c < first {
                bitBuf >>= UInt64(len)
                bitCount -= len
                return Int(h.symbol[index + (code - first)])
            }
            index += c
            first += c
            first <<= 1
            code <<= 1
            len += 1
        }
        throw InflateError.invalid
    }

    private mutating func run() throws {
        var last = false
        while !last {
            last = try bits(1) == 1
            let type = try bits(2)
            switch type {
            case 0: try stored()
            case 1: try codes(Inflater.fixedLit, Inflater.fixedDist)
            case 2:
                let (l, d) = try dynamicTables()
                try codes(l, d)
            default: throw InflateError.invalid
            }
        }
    }

    private mutating func stored() throws {
        // Return whole prefetched bytes to the input and drop the partial byte.
        pos -= bitCount / 8
        bitBuf = 0; bitCount = 0
        guard pos + 4 <= input.count else { throw InflateError.truncated }
        let len = Int(input[pos]) | Int(input[pos + 1]) << 8
        let nlen = Int(input[pos + 2]) | Int(input[pos + 3]) << 8
        guard len == (~nlen & 0xFFFF) else { throw InflateError.invalid }
        pos += 4
        let end = Swift.min(pos + len, input.count)
        let available = end - pos
        let appendCount = maxOutputCount.map { Swift.min(available, Swift.max($0 - decodedOutput.count, 0)) } ?? available
        if appendCount > 0 {
            let appended = input.withUnsafeBufferPointer { source in
                guard let base = source.baseAddress else { return false }
                return decodedOutput.append(contentsOf: UnsafeBufferPointer(start: base.advanced(by: pos), count: appendCount))
            }
            guard appended else { throw InflateError.invalid }
        }
        if appendCount < available {
            pos += appendCount
            throw stopAtOutputCount ? InflateError.outputLimitReached : InflateError.invalid
        }
        if end - pos < len { pos = end; throw InflateError.truncated }
        pos = end
    }

    private static let fixedLit: HuffmanTable = {
        var l = [UInt8](repeating: 8, count: 288)
        for i in 144..<256 { l[i] = 9 }
        for i in 256..<280 { l[i] = 7 }
        return HuffmanTable(lengths: l)!
    }()
    private static let fixedDist = HuffmanTable(lengths: [UInt8](repeating: 5, count: 30))!

    private mutating func dynamicTables() throws -> (HuffmanTable, HuffmanTable) {
        let nlen = try bits(5) + 257, ndist = try bits(5) + 1, ncode = try bits(4) + 4
        guard nlen <= 286, ndist <= 30 else { throw InflateError.invalid }
        var lengths = [UInt8](repeating: 0, count: 19)
        for i in 0..<ncode { lengths[Inflater.clOrder[i]] = UInt8(try bits(3)) }
        guard let cl = HuffmanTable(lengths: lengths) else { throw InflateError.invalid }
        var all = [UInt8](repeating: 0, count: nlen + ndist)
        var i = 0
        while i < nlen + ndist {
            let sym = try decode(cl)
            if sym < 16 { all[i] = UInt8(sym); i += 1; continue }
            var prev: UInt8 = 0
            var rep = 0
            switch sym {
            case 16:
                guard i > 0 else { throw InflateError.invalid }
                prev = all[i - 1]; rep = 3 + (try bits(2))
            case 17: rep = 3 + (try bits(3))
            default: rep = 11 + (try bits(7))
            }
            guard i + rep <= nlen + ndist else { throw InflateError.invalid }
            for _ in 0..<rep { all[i] = prev; i += 1 }
        }
        guard all[256] != 0 else { throw InflateError.invalid }
        guard let lit = HuffmanTable(lengths: Array(all[0..<nlen])),
              let dist = HuffmanTable(lengths: Array(all[nlen...])) else { throw InflateError.invalid }
        return (lit, dist)
    }

    private mutating func codes(_ lit: HuffmanTable, _ dist: HuffmanTable) throws {
        while true {
            let sym = try decode(lit)
            if sym < 256 {
                if let maxOutputCount, decodedOutput.count >= maxOutputCount {
                    throw stopAtOutputCount ? InflateError.outputLimitReached : InflateError.invalid
                }
                guard decodedOutput.append(UInt8(sym)) else { throw InflateError.invalid }
                continue
            }
            if sym == 256 { return }
            let ls = sym - 257
            guard ls < 29 else { throw InflateError.invalid }
            let len = Inflater.lengthBase[ls] + (try bits(Inflater.lengthExtra[ls]))
            let ds = try decode(dist)
            guard ds < 30 else { throw InflateError.invalid }
            let d = Inflater.distBase[ds] + (try bits(Inflater.distExtra[ds]))
            guard d <= decodedOutput.count else { throw InflateError.invalid }
            let appendCount: Int
            if let maxOutputCount, len > maxOutputCount - decodedOutput.count {
                guard stopAtOutputCount else { throw InflateError.invalid }
                appendCount = maxOutputCount - decodedOutput.count
            } else {
                appendCount = len
            }
            guard decodedOutput.appendBackReference(distance: d, length: appendCount) else { throw InflateError.invalid }
            if appendCount < len { throw InflateError.outputLimitReached }
        }
    }
}
