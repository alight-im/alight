/// yzip plane coding: a LOCO-I style lossless coder over internal 16-bit rows.
///
/// Each sample is predicted with the median edge detector from its left (a),
/// above (b), above-left (c) and above-right (d) neighbours. The three
/// gradients d-b, b-c and a-c are quantized to 11 levels each into a signed
/// context; its magnitude (0...665) selects a table entry and its sign flips
/// the residual. Context 0 enters run mode: a run of zero residuals is coded
/// with adaptive run lengths (JPEG-LS J table) on a backward bitstream, and
/// the sample ending the run is coded normally with a shifted residual.
/// Residuals are bias-corrected, zigzagged and Golomb-Rice coded with the
/// entry's parameter k on a forward bitstream; quotients above 15 escape to a
/// fixed-length code. Tables are static per plane: the encoder fits bias and k
/// from the plane's residual statistics and ships them ahead of the slices.
enum YZipPlaneCoder {
    static let contextCount = 666

    /// Run-length exponent per run index (JPEG-LS J extended to 48 entries).
    static let runExponents: [Int] = [
        0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7,
        8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26,
        27, 28, 29, 30, 31, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    ]

    /// Gradient quantization: 0, then +-5 for 1, +-4 for 2-4, +-3 for 5-11,
    /// +-2 for 12-34 and +-1 beyond.
    @inline(__always)
    static func quantize(_ difference: Int) -> Int {
        let magnitude = difference.magnitude
        let level: Int
        switch magnitude {
        case 0: return 0
        case 1: level = 5
        case 2...4: level = 4
        case 5...11: level = 3
        case 12...34: level = 2
        default: level = 1
        }
        return difference < 0 ? -level : level
    }

    @inline(__always)
    static func signExtend(_ value: Int32, bits: Int) -> Int32 {
        let shift = Int32(32 - bits)
        return (value << shift) >> shift
    }

    @inline(__always)
    static func zigzag(_ value: Int32) -> UInt32 {
        UInt32(bitPattern: (value << 1) ^ (value >> 31))
    }

    @inline(__always)
    static func unzigzag(_ value: UInt32) -> Int32 {
        Int32(bitPattern: value >> 1) ^ -Int32(bitPattern: value & 1)
    }

    /// One context table entry.
    struct Entry: Equatable {
        var bias: Int16 = 0
        var k: UInt8 = 0
        var escapeBits: UInt8 = 0

        init() {}

        init(bias: Int16, k: UInt8, bits: Int) {
            self.bias = bias
            self.k = k
            var escape = 0
            while ((1 << escape) + (16 << Int(k))) >> bits == 0 { escape += 1 }
            escapeBits = UInt8(escape)
        }
    }

    /// Residual statistics of one context across a plane.
    struct Statistics {
        var absoluteSum: Int64 = 0
        var sum: Int64 = 0
        var count: UInt32 = 0
    }

    /// Fits the table entry for statistics: bias is the mean residual rounded
    /// toward +infinity for positive sums and toward zero otherwise; k is the
    /// least value with count << k covering the absolute sum.
    static func fitEntry(_ statistics: Statistics, bits: Int) -> Entry {
        let count = Int64(statistics.count)
        let sum = statistics.sum
        let bias = sum > 0 ? (sum + count - 1) / count : -((-sum) / count)
        var k = 0
        while (count << Int64(k)) < statistics.absoluteSum { k += 1 }
        return Entry(bias: Int16(truncatingIfNeeded: bias), k: UInt8(truncatingIfNeeded: k), bits: bits)
    }

    // MARK: Run lengths

    static func writeRun(_ value: UInt32, index: inout Int, into writer: inout YZipWordWriter, buffer: inout [UInt8]) {
        var value = value
        var position = index
        while value >> UInt32(runExponents[position & 63]) != 0 {
            writer.put(1, 1, into: &buffer)
            value -= 1 << UInt32(runExponents[position & 63])
            position += 1
        }
        let exponent = runExponents[position & 63]
        writer.put(value << 1, exponent + 1, into: &buffer)
        index = max(position - 1, 0)
    }

    static func readRun(index: inout Int, from reader: inout YZipWordReader) -> UInt32 {
        var total: UInt32 = 0
        var ones = 0
        var position = index
        while reader.read(1) == 1 {
            total &+= 1 << UInt32(runExponents[position & 63])
            position += 1
            ones += 1
        }
        total &+= reader.read(runExponents[position & 63])
        index = max(index - 1 + ones, 0)
        return total
    }

    // MARK: Tables

    /// Writes one plane's table: a presence bit per context, then the bias as a
    /// run-coded zigzag delta and k as an Exp-Golomb zigzag delta, both against
    /// the entry 11 contexts back (one back for the first row of contexts).
    static func writeTable(
        _ table: [Entry], used: [Bool], bits: Int,
        into writer: inout YZipWordWriter, buffer: inout [UInt8]
    ) {
        var runIndex = 0
        let kBits = bits <= 8 ? 3 : 4
        for context in 0..<contextCount {
            writer.put(used[context] ? 1 : 0, 1, into: &buffer)
            guard used[context] else { continue }
            let reference = context > 10 ? context - 11 : context - 1
            let base = reference >= 0 ? table[reference] : Entry()
            let biasDelta = signExtend(Int32(table[context].bias) - Int32(base.bias), bits: bits)
            writeRun(zigzag(biasDelta), index: &runIndex, into: &writer, buffer: &buffer)
            let kDelta = signExtend(Int32(table[context].k) - Int32(base.k), bits: kBits)
            let coded = zigzag(kDelta) + 1
            let width = 31 - coded.leadingZeroBitCount
            writer.put(1 << UInt32(width), width + 1, into: &buffer)
            writer.put(coded - (1 << UInt32(width)), width, into: &buffer)
        }
    }

    static func readTable(bits: Int, from reader: inout YZipWordReader) -> [Entry] {
        var table = [Entry](repeating: Entry(), count: contextCount)
        var runIndex = 0
        let kMask = bits > 8 ? 15 : 7
        for context in 0..<contextCount {
            guard reader.read(1) == 1 else { continue }
            let reference = context > 10 ? context - 11 : context - 1
            let base = reference >= 0 ? table[reference] : Entry()
            let biasDelta = unzigzag(readRun(index: &runIndex, from: &reader))
            let bias = signExtend(biasDelta &+ Int32(base.bias), bits: bits)
            reader.refill()
            let zeros = (reader.low32 | 0x8000_0000).trailingZeroBitCount
            reader.skip(zeros + 1)
            let coded = reader.read(zeros) &+ ((1 << UInt32(zeros)) &- 1)
            let k = (Int(unzigzag(coded)) + Int(base.k)) & kMask
            table[context] = Entry(bias: Int16(truncatingIfNeeded: bias), k: UInt8(k), bits: bits)
        }
        return table
    }

    // MARK: Neighbourhood

    /// Views internal row `r` with the borders the coder sees: sample -1 is
    /// the previous row's sample 0 (zero for the first row), sample n repeats
    /// sample n-1. The first row's "above" row is the row itself shifted right
    /// by two samples, with zeros before it.
    struct Rows {
        let samples: UnsafePointer<UInt16>
        let stride: Int
        let width: Int

        @inline(__always)
        func current(_ row: Int, _ x: Int, leftBorder: Int) -> Int {
            if x < 0 { return leftBorder }
            return Int(samples[row * stride + min(x, width - 1)])
        }
    }

    // MARK: Encoding

    struct EncodedSlice {
        var entries: [UInt32] = []
        var backward: YZipWordWriter
        var buffer: [UInt8]
        let capacity: Int
    }

    /// Phase one: predicts every sample, emits run lengths to the backward
    /// stream and records (residual, context) entries plus per-context
    /// statistics. Returns nil when the slice buffer would overflow.
    static func analyze(
        rows: UnsafePointer<UInt16>, stride: Int, width n: Int, rowCount: Int,
        sliceWidth: Int, sliceHeight: Int, bits: Int, capacity: Int,
        statistics: inout [Statistics]
    ) -> EncodedSlice? {
        let usable = capacity & ~3
        guard usable - 10 >= 5 else { return nil }
        var buffer = [UInt8](repeating: 0, count: usable + 8)
        store32(UInt32(sliceWidth) | UInt32(sliceHeight) << 16, at: usable - 4, in: &buffer)
        var backward = YZipWordWriter(cursor: usable - 8, step: -4, accumulator: UInt64(bits - 1), pending: 4)
        var entries: [UInt32] = []
        entries.reserveCapacity(n * rowCount)
        let shift = Int32(32 - bits)
        var run: UInt32 = 0
        var runIndex = 0
        var d1 = [Int](repeating: 0, count: n + 1)
        var d3 = [Int](repeating: 0, count: n + 1)
        var errors = [Int32](repeating: 0, count: n + 1)
        var previousLeft = 0
        for r in 0..<rowCount {
            guard backward.cursor - backward.pendingWordBytes - 3 >= n else { return nil }
            let row = rows + r * stride
            // Above row accessor and this row's left border.
            let currentLeft: Int
            let above: (Int) -> Int
            if r == 0 {
                currentLeft = 0
                above = { k in k >= 2 ? Int(row[min(k - 2, n - 1)]) : 0 }
            } else {
                let previous = rows + (r - 1) * stride
                let left = previousLeft
                currentLeft = Int(previous[0])
                above = { k in k < 0 ? left : Int(previous[min(k, n - 1)]) }
            }
            func current(_ x: Int) -> Int { x < 0 ? currentLeft : Int(row[min(x, n - 1)]) }
            for x in 0...n {
                let c = above(x - 1), b = above(x), a = current(x - 1), value = current(x)
                if bits < 15 {
                    let c16 = Int16(truncatingIfNeeded: c), b16 = Int16(truncatingIfNeeded: b)
                    let a16 = Int16(truncatingIfNeeded: a), x16 = Int16(truncatingIfNeeded: value)
                    let gradient = b16 &- c16
                    let g = gradient &+ a16
                    let low = min(a16, b16, g), high = max(a16, b16, g)
                    d1[x] = max(-35, min(35, Int(gradient)))
                    d3[x] = max(-35, min(35, Int(a16 &- c16)))
                    errors[x] = Int32(x16 &- (a16 &+ b16 &+ g) &+ (low &+ high))
                } else {
                    let g = b - c + a
                    let clamped = g > 0xFFFF ? 0xFFFF : (g < 0 ? 0 : g)
                    let low = min(a, b, clamped), high = max(a, b, clamped)
                    d1[x] = max(-35, min(35, b - c))
                    d3[x] = max(-35, min(35, a - c))
                    errors[x] = Int32(Int16(truncatingIfNeeded: value - (a + b) + low + high - clamped))
                }
            }
            for x in 0..<n {
                let context = (quantize(d1[x]) * 11 + quantize(d1[x + 1])) * 11 + quantize(d3[x])
                var error = errors[x]
                if context < 0 { error = -error }
                if run != 0 || context == 0 {
                    if error == 0 {
                        run += 1
                        continue
                    }
                    writeRun(run, index: &runIndex, into: &backward, buffer: &buffer)
                    error += Int32((UInt32(bitPattern: error) >> UInt32(bits - 1)) & 1)
                }
                run = 0
                let magnitude = context.magnitude
                let entry = UInt32(bitPattern: error << shift) &+ UInt32(magnitude)
                entries.append(entry)
                let residual = Int32(bitPattern: entry) >> shift
                statistics[Int(magnitude)].absoluteSum += Int64(residual.magnitude)
                statistics[Int(magnitude)].sum += Int64(residual)
                statistics[Int(magnitude)].count &+= 1
            }
            previousLeft = currentLeft
        }
        if run != 0 {
            writeRun(run, index: &runIndex, into: &backward, buffer: &buffer)
        }
        return EncodedSlice(entries: entries, backward: backward, buffer: buffer, capacity: usable)
    }

    /// Phase two: Golomb-Rice codes the recorded entries with the plane table
    /// and assembles the slice: forward bytes, then the backward words ending
    /// in the dimension word. Returns nil when the buffer would overflow.
    static func emit(_ slice: EncodedSlice, table: [Entry], bits: Int) -> [UInt8]? {
        var buffer = slice.buffer
        var forward = YZipWordWriter(cursor: 0, step: 4)
        let backward = slice.backward
        let backwardBytes = backward.pendingWordBytes
        let shift = Int32(32 - bits)
        var done = 0
        let count = slice.entries.count
        while done < count {
            let free = backward.cursor - (backwardBytes + forward.cursor) - forward.pendingWordBytes
            guard free >= 32 else { return nil }
            let batchEnd = min(done + free / 4, count)
            while done < batchEnd {
                let entry = slice.entries[done]
                let item = table[Int(Int16(truncatingIfNeeded: entry))]
                let residual = signExtend((Int32(bitPattern: entry) >> shift) - Int32(item.bias), bits: bits)
                let coded = zigzag(residual)
                let k = Int(item.k)
                let quotient = coded >> UInt32(k)
                if quotient <= 15 {
                    let low = coded & ((1 << UInt32(k)) &- 1)
                    forward.put((1 | low << 1) << quotient, Int(quotient) + k + 1, into: &buffer)
                } else {
                    forward.put((coded &- (16 << UInt32(k))) << 16, 16 + Int(item.escapeBits), into: &buffer)
                }
                done += 1
            }
        }
        store64(forward.accumulator, at: forward.cursor, in: &buffer)
        store32(UInt32(truncatingIfNeeded: backward.accumulator), at: backward.cursor, in: &buffer)
        store32(UInt32(truncatingIfNeeded: backward.accumulator >> 32), at: backward.cursor - 4, in: &buffer)
        let forwardLength = forward.cursor + (forward.pending + 7) / 8
        let backwardLength = (slice.capacity - backward.cursor) + (backwardBytes & ~3) - 4
        var output = Array(buffer[0..<forwardLength])
        output.append(contentsOf: buffer[(slice.capacity - backwardLength)..<slice.capacity])
        return output
    }

    // MARK: Decoding

    /// Decodes one slice into `rowCount` internal rows of `n` samples. Returns
    /// false when the slice header does not match the expected geometry.
    static func decode(
        _ bytes: UnsafeRawBufferPointer, start: Int, size: Int,
        sliceWidth: Int, sliceHeight: Int, bits: Int, table: [Entry],
        rows: UnsafeMutablePointer<UInt16>, stride: Int, width n: Int, rowCount: Int
    ) -> Bool {
        let end = start + size
        let aligned = size & ~3
        var backward = YZipWordReader(bytes, from: end - aligned, to: end, forward: false)
        let dimensions = backward.read(32)
        guard Int(dimensions & 0xFFFF) == sliceWidth, Int(dimensions >> 16) == sliceHeight else { return false }
        backward.refill()
        backward.refill()
        guard Int(backward.accumulator & 0xF) == bits - 1 else { return false }
        backward.skip(4)
        var forward = YZipWordReader(bytes, from: start, to: start + aligned, forward: true)
        let mask = (1 << bits) - 1
        let shift = 32 - bits
        var run = -1
        var runIndex = 0
        var previousLeft = 0
        for r in 0..<rowCount {
            let row = rows + r * stride
            let currentLeft: Int
            let above: (Int) -> Int
            if r == 0 {
                currentLeft = 0
                above = { k in k >= 2 ? Int(row[k - 2]) : 0 }
            } else {
                let previous = UnsafePointer(rows + (r - 1) * stride)
                let left = previousLeft
                currentLeft = Int(previous[0])
                above = { k in k < 0 ? left : Int(previous[min(k, n - 1)]) }
            }
            var c = above(-1)
            var b = above(0)
            var a = currentLeft
            var qc = quantize(b - c)
            for x in 0..<n {
                let d = above(x + 1)
                let q1 = quantize(d - b)
                let context = (qc * 11 + q1) * 11 + quantize(a - c)
                let g = a + b - c
                let predicted = max(min(g, b), min(a, max(g, b)))
                if context == 0 && run < 0 {
                    run = Int(readRun(index: &runIndex, from: &backward))
                }
                let value: Int
                if run > 0 {
                    value = predicted
                } else {
                    let item = table[Int(context.magnitude)]
                    let k = Int(item.k)
                    forward.refill()
                    let zeros = (forward.low32 | 0x10000).trailingZeroBitCount
                    var coded: UInt32
                    if zeros <= 15 {
                        forward.skip(zeros + 1)
                        coded = UInt32(zeros) << UInt32(k) + forward.read(k)
                    } else {
                        forward.skip(16)
                        coded = forward.read(Int(item.escapeBits)) &+ (16 << UInt32(k))
                    }
                    var residual = Int(unzigzag(coded)) + Int(item.bias)
                    residual = Int(Int32(truncatingIfNeeded: residual << shift) >> Int32(shift))
                    if run == 0 && residual < 1 { residual -= 1 }
                    if context < 0 { residual = -residual }
                    value = (predicted + residual) & mask
                }
                run -= 1
                row[x] = UInt16(value)
                a = value
                c = b
                b = d
                qc = q1
            }
            previousLeft = currentLeft
        }
        return true
    }
}
