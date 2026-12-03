/// The platform's incremental raw-DEFLATE decoder (`zlib_stream_process`, decode side), reproduced
/// from libcompression so each call consumes, produces and reports what the platform does. It is
/// not zlib's `inflate`: input is staged in a 64 KiB buffer, output goes into a 128 KiB window
/// (keeping 64 KiB of history) no faster than the caller's buffer takes it, and each round runs a
/// fast decoder that stops 64 bits short of the staged input, then a careful decoder over all of
/// it whose work is discarded when it reads past the input or fails.
final class ZlibStreamDecoder {
    enum Result {
        case ok
        case end
        case error
    }

    private static let inputSize = 0x10000
    private static let windowSize = 0x20000
    private static let history = 0x10000
    private static let done = 0xB
    private static let failed = 0xC

    private static let lengthBases: [Int] = [
        0, 3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227,
        258,
    ]
    private static let distanceBases: [Int] = [
        1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145,
        8193, 12289, 16385, 24577,
    ]
    /// `lengthBases` and `distanceBases` in permanent storage for the symbol loop.
    nonisolated(unsafe) private static let lengthBasePointer = permanentCopy(lengthBases)
    nonisolated(unsafe) private static let distanceBasePointer = permanentCopy(distanceBases)

    private static func permanentCopy(_ values: [Int]) -> UnsafePointer<Int> {
        let pointer = UnsafeMutablePointer<Int>.allocate(capacity: values.count)
        pointer.initialize(from: values, count: values.count)
        return UnsafePointer(pointer)
    }

    private static let codeLengthOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]
    private static let fixedLiteralLengths: [UInt8] = (0..<288).map { $0 < 144 ? 8 : $0 < 256 ? 9 : $0 < 280 ? 7 : 8 }
    private static let fixedDistanceLengths = [UInt8](repeating: 5, count: 32)
    private static let reversedBytes: [UInt16] = (0..<256).map { value in
        var r: UInt16 = 0
        for i in 0..<8 where value & (1 << i) != 0 { r |= 1 << (7 - i) }
        return r
    }

    /// The decoder context the platform snapshots and restores around the careful decoder.
    private struct Context {
        var state = 0
        var lastBlock = false
        var bits = 0
        var position = 0
        var outputRemaining = 0
        var outputPosition = 0
        var literalTableSize = 0x8000
        var distanceTableSize = 0x8000
        var storedRemaining = 0
        var literalMask: Int32 = 0
        var distanceMask: Int32 = 0
        var symbol = 0
        var cache: UInt64 = 0
        var cacheMask: UInt64 = 0
        var matchDistance = 0
        var matchRemaining = 0
        /// Literal/length table entries: (symbol << 4) | (code length - 1); unwritten entries keep
        /// whatever earlier blocks left (`unwritten` at first).
        var literalTable = DecodingTable()
        var distanceTable = DecodingTable()
    }

    /// The 0x8000 entries of a decoding table, shared between context copies until one writes.
    private final class TableStorage {
        let entries: UnsafeMutablePointer<UInt16>

        init() { entries = .allocate(capacity: 0x8000) }

        init(copying other: TableStorage, count: Int) {
            entries = .allocate(capacity: 0x8000)
            entries.update(from: other.entries, count: count)
        }

        deinit { entries.deallocate() }
    }

    /// A decoding table of 0x8000 entries. Entries from `filled` on have never been written and
    /// read as `unwritten`; they are set to it only when a table first grows over them. Copies
    /// share storage until one of them writes (the stream decoder snapshots its context).
    private struct DecodingTable {
        private(set) var storage = TableStorage()
        var filled = 0
        var unwritten: UInt16 = 0

        /// The entries, for reading.
        var entries: UnsafePointer<UInt16> { UnsafePointer(storage.entries) }

        /// The entries, for writing: storage shared with another copy is copied first.
        mutating func writableEntries() -> UnsafeMutablePointer<UInt16> {
            if !isKnownUniquelyReferenced(&storage) { storage = TableStorage(copying: storage, count: filled) }
            return storage.entries
        }

        /// Makes the first `size` entries readable.
        mutating func cover(_ size: Int) {
            guard size > filled else { return }
            writableEntries().advanced(by: filled).update(repeating: unwritten, count: size - filled)
            filled = size
        }
    }

    private var context = Context()
    /// Whether a damaged dynamic header made the decoder read a code-length table entry the
    /// platform leaves as uninitialized stack memory (read here as zero), so the platform's result
    /// is not determined by the input.
    private(set) var readUndefinedTableEntry = false
    private let input: UnsafeMutablePointer<UInt8>
    private let ownsInput: Bool
    private var filled = 0
    /// The output the decoder writes and copies matches within: the stream's own 128 KiB window, or
    /// the caller's destination for a buffer decode.
    private let window: UnsafeMutablePointer<UInt8>
    private let ownsWindow: Bool
    private var windowPosition = 0

    init() {
        input = .allocate(capacity: Self.inputSize + 16)
        input.initialize(repeating: 0, count: Self.inputSize + 16)
        window = .allocate(capacity: Self.windowSize + 32)
        window.initialize(repeating: 0, count: Self.windowSize + 32)
        ownsWindow = true
        ownsInput = true
    }

    /// A decoder reading the `count` bytes at `source` in place and writing straight into
    /// `destination`. Neither decoder reads past the input: the fast one stops 64 bits short of
    /// its end, and the careful one loads only the bytes holding available bits.
    private init(source: UnsafePointer<UInt8>, count: Int, destination: UnsafeMutablePointer<UInt8>) {
        input = UnsafeMutablePointer(mutating: source)
        window = destination
        ownsWindow = false
        ownsInput = false
    }

    deinit {
        if ownsInput { input.deallocate() }
        if ownsWindow { window.deallocate() }
    }

    /// Runs the fast decoder (given 9 or more input bytes, 64 bits short of the end) and then,
    /// unless that finished the stream with output, the careful decoder over all `length` bytes.
    /// Returns the bytes written; `c.state` is `done` when the stream's last block ended.
    private func decodeWhole(_ c: inout Context, length: Int, capacity: Int) -> Int {
        // The platform keeps these tables in a scratch buffer it does not clear.
        c.literalTable.unwritten = Self.unwrittenEntry
        c.distanceTable.unwritten = Self.unwrittenEntry
        c.outputRemaining = capacity
        var size = 0
        var finished = false
        if length >= 9 {
            c.bits = length * 8 - 64
            size = decode(&c, fast: true)
            finished = c.state == Self.done && size != 0
        }
        if !finished {
            c.bits = length * 8
            size = decode(&c, fast: false)
        }
        return size
    }

    /// Decodes a raw DEFLATE stream that is expected to be whole and well formed.
    ///
    /// Returns the bytes written only when the stream's last block ended inside `capacity` and inside
    /// the input, with some output, and every table entry read had been written by a block. Returns nil for
    /// anything else (input that ends early, damaged data, output that does not fit, an empty
    /// result), leaving the caller to classify the failure.
    static func decodeCompleteStream(
        _ source: UnsafePointer<UInt8>, count: Int, into destination: UnsafeMutablePointer<UInt8>, capacity: Int
    ) -> Int? {
        let decoder = ZlibStreamDecoder(source: source, count: count, destination: destination)
        var c = Context()
        let size = decoder.decodeWhole(&c, length: count, capacity: capacity)
        // Bits past the end of the input read as zero; a stream that needed any is not whole.
        guard size != 0, c.state == Self.done, c.position <= count * 8, !decoder.readUndefinedTableEntry else { return nil }
        return size
    }

    /// `zlib_decode_buffer`, the platform's `compression_decode_buffer` for 0x200-0x209 (raw DEFLATE)
    /// and, with `wrapped`, 0x500-0x509 (a zlib stream). Returns the decoded size, or 0, and
    /// whether decoding read a code-length table entry the platform leaves uninitialized (its
    /// result then depends on stack contents, not the input).
    ///
    /// - A wrapped stream's 2-byte header must have compression method 8, no preset dictionary and a
    ///   valid check value; its window size is not checked.
    /// - With 9 or more input bytes the fast decoder runs first, 64 bits short of the end. Unless it
    ///   finishes the stream with some output, the careful decoder carries on over all the input.
    /// - The result is the bytes written when the careful decoder stops at the end of the stream, on
    ///   a full destination, or in a stored block that runs out of input. It is 0 when it stops
    ///   anywhere else (input exhausted, invalid data) or when the stream decodes to nothing.
    /// - A wrapped stream's Adler-32 is compared only when at least 32 bits follow the byte-aligned
    ///   end of the deflate data. A missing or short trailer still succeeds.
    /// - The decoding tables live in scratch memory the platform does not clear, so a damaged stream
    ///   that reads an entry no block wrote is reported as reading undefined memory.
    static func decodeBuffer(
        _ source: UnsafePointer<UInt8>, count: Int, into destination: UnsafeMutablePointer<UInt8>, capacity: Int,
        wrapped: Bool
    ) -> (size: Int, readUndefinedTableEntry: Bool) {
        var start = 0
        if wrapped {
            guard count >= 2 else { return (0, false) }
            let header = Int(source[0]) << 8 | Int(source[1])
            guard source[0] & 0x0F == 8, source[1] & 0x20 == 0, header % 31 == 0 else { return (0, false) }
            start = 2
        }
        let length = count - start
        let decoder = ZlibStreamDecoder(source: source + start, count: length, destination: destination)
        var c = Context()
        let size = decoder.decodeWhole(&c, length: length, capacity: capacity)
        guard size != 0 else { return (0, decoder.readUndefinedTableEntry) }
        let end = (c.position + 7) & ~7
        if wrapped, length * 8 - end >= 32 {
            let offset = start + end / 8
            let stored =
                UInt32(source[offset]) << 24 | UInt32(source[offset + 1]) << 16 | UInt32(source[offset + 2]) << 8
                | UInt32(source[offset + 3])
            guard stored == adler32(destination, count: size) else { return (0, decoder.readUndefinedTableEntry) }
        }
        return (size, decoder.readUndefinedTableEntry)
    }

    private static func adler32(_ bytes: UnsafePointer<UInt8>, count: Int) -> UInt32 {
        Adler32Checksum.checksum(bytes, count: count)
    }

    func process(
        availableIn: inout Int, nextIn: inout UnsafePointer<UInt8>, availableOut: inout Int,
        nextOut: inout UnsafeMutablePointer<UInt8>
    ) -> Result {
        while true {
            let taken = min(Self.inputSize - filled, availableIn)
            (input + filled).update(from: nextIn, count: taken)
            nextIn += taken
            availableIn -= taken
            filled += taken
            context.outputRemaining = min(Self.windowSize - windowPosition, availableOut)
            context.outputPosition = windowPosition
            if filled >= 9 {
                context.bits = filled * 8 - 64
                decode(&context, fast: true)
                if context.state == Self.failed { return .error }
            }
            let snapshot = context
            context.bits = filled * 8
            decode(&context, fast: false)
            if context.position > context.bits || context.state == Self.failed {
                context = snapshot
            }
            if context.outputRemaining == 0 {
                let available = UInt32(truncatingIfNeeded: context.bits) &- UInt32(truncatingIfNeeded: context.position)
                let mask = UInt64(~(UInt32.max << (available & 31)))
                context.cacheMask = min(context.cacheMask, mask)
            }
            if context.position >= 8 {
                if context.position > 0x80007 { return .error }
                let bytes = context.position >> 3
                if bytes > filled { return .error }
                context.position &= 7
                filled -= bytes
                input.update(from: input + bytes, count: min(filled, Self.inputSize - bytes))
            }
            let produced = context.outputPosition - windowPosition
            if produced == 0 {
                if filled == Self.inputSize { return .error }
            } else {
                if produced > availableOut { return .error }
                nextOut.update(from: window + windowPosition, count: produced)
                nextOut += produced
                availableOut -= produced
                windowPosition += produced
                if windowPosition > Self.history {
                    let shift = windowPosition - Self.history
                    window.update(from: window + shift, count: Self.history)
                    windowPosition = Self.history
                }
            }
            if context.state == Self.done { return .end }
            if availableOut == 0 || availableIn == 0 { return .ok }
        }
    }

    // MARK: Decoding

    /// Loads the bits at `position`: the fast decoder reads eight real bytes, the careful one only
    /// the bytes holding available bits, zero beyond them. Returns the bits and their valid mask.
    private func load(_ c: Context, at position: Int, fast: Bool) -> (UInt64, UInt64) {
        let shift = UInt64(position & 7)
        if fast {
            let word = UInt64(littleEndian: UnsafeRawPointer(input + (position >> 3)).loadUnaligned(as: UInt64.self))
            return (word >> shift, UInt64.max >> shift)
        }
        let count = min(8, (c.bits + 7 - position) >> 3)
        var word: UInt64 = 0
        for i in 0..<count { word |= UInt64(input[(position >> 3) + i]) << UInt64(8 * i) }
        let valid = count == 0 ? 0 : UInt64.max >> UInt64(64 - 8 * count)
        return (word >> shift, valid >> shift)
    }

    /// Bits for a header field: the careful decoder (and the table reader) zero-pads like `load`.
    private func peek(_ c: Context, at position: Int, fast: Bool) -> UInt64 {
        load(c, at: position, fast: fast).0
    }

    /// Fills `table` for code `lengths` the way the platform does: canonical codes without any
    /// completeness check, entries only where a code fits, others left as they were.
    private static func buildTable(_ table: inout DecodingTable, lengths: ArraySlice<UInt8>, limit: Int) -> Int? {
        var maxLength: UInt8 = 1
        for length in lengths where length > maxLength { maxLength = length }
        let size = 1 << Int(maxLength)
        if size > limit { return nil }
        table.cover(size)
        return buildTable(table.writableEntries(), size: size, lengths: lengths)
    }

    private static func buildTable(_ table: inout [UInt16], lengths: [UInt8], limit: Int) -> Int? {
        var maxLength: UInt8 = 1
        for length in lengths where length > maxLength { maxLength = length }
        let size = 1 << Int(maxLength)
        if size > limit { return nil }
        return table.withUnsafeMutableBufferPointer { buildTable($0.baseAddress!, size: size, lengths: lengths[...]) }
    }

    /// Writes the canonical code entries of `lengths` into the first `size` entries of `table`.
    private static func buildTable(_ table: UnsafeMutablePointer<UInt16>, size: Int, lengths: ArraySlice<UInt8>) -> Int {
        var counts = [UInt32](repeating: 0, count: 16)
        for length in lengths { counts[Int(length)] &+= 1 }
        var next = [UInt32](repeating: 0, count: 16)
        counts[0] = 0
        var code: UInt32 = 0
        for length in 1..<16 {
            code = (counts[length - 1] &+ code) << 1
            next[length] = code
        }
        for (symbol, length) in lengths.enumerated() {
            let value = next[Int(length)]
            next[Int(length)] &+= 1
            guard length != 0 else { continue }
            let spread = (reversedBytes[Int(value & 0xFF)] << 8) | reversedBytes[Int((value >> 8) & 0xFF)]
            var index = Int(UInt32(spread) >> UInt32(16 - Int(length)))
            guard size > index else { continue }
            let entry = UInt16(truncatingIfNeeded: Int(length) + (symbol << 4) - 1)
            let step = 1 << Int(length)
            repeat {
                table[index] = entry
                index += step
            } while index < size
        }
        return size
    }

    /// What the platform's code-length table holds before it is filled: it is built over the
    /// `next_code` array of the canonical code assignment (sixteen 32-bit words, incremented once
    /// per symbol, zero-length symbols included), so the first 32 entries an incomplete code
    /// leaves unwritten read those words.
    /// Marks code-length table entries that hold uninitialized platform stack memory.
    private static let undefinedEntry: UInt16 = 0xFFFF

    private static func codeLengthTableResidue(_ lengths: [UInt8]) -> [UInt16] {
        var counts = [UInt32](repeating: 0, count: 16)
        for length in lengths { counts[Int(length)] &+= 1 }
        counts[0] = 0
        var next = [UInt32](repeating: 0, count: 16)
        var code: UInt32 = 0
        for length in 1..<16 {
            code = (counts[length - 1] &+ code) << 1
            next[length] = code
        }
        for length in lengths { next[Int(length)] &+= 1 }
        var table = [UInt16](repeating: undefinedEntry, count: 128)
        for k in 0..<16 {
            table[2 * k] = UInt16(truncatingIfNeeded: next[k])
            table[2 * k + 1] = UInt16(truncatingIfNeeded: next[k] >> 16)
        }
        return table
    }

    /// Reads a dynamic block's code descriptions and builds both tables (`readHuffmanTable`):
    /// false when the bits are not all there or a repeat runs past 319 lengths.
    private func readDynamicTables(_ c: inout Context) -> Bool {
        let bits = c.bits
        let start = c.position
        if max(0, bits - start) < 14 { return false }
        let header = peek(c, at: start, fast: false)
        let codeLengthCount = Int((header >> 10) & 0xF) + 4
        var position = start + 14
        c.position = position
        if max(0, bits - position) < 3 * codeLengthCount { return false }
        let literalCount = Int(header & 0x1F) + 257
        let distanceCount = Int((header >> 5) & 0x1F) + 1
        // The platform loads min(8, (bits - start - 7) / 8) bytes for the code-length lengths.
        let byteCount = min(8, max(0, (bits - start - 7) >> 3))
        var word: UInt64 = 0
        for i in 0..<byteCount { word |= UInt64(input[(position >> 3) + i]) << UInt64(8 * i) }
        word >>= UInt64(position & 7)
        position += 3 * codeLengthCount
        c.position = position
        var codeLengthLengths = [UInt8](repeating: 0, count: 19)
        for i in 0..<codeLengthCount {
            codeLengthLengths[Self.codeLengthOrder[i]] = UInt8(word & 7)
            word >>= 3
        }
        var codeLengthTable = Self.codeLengthTableResidue(codeLengthLengths)
        guard let codeLengthSize = Self.buildTable(&codeLengthTable, lengths: codeLengthLengths, limit: 0x80) else {
            return false
        }
        var lengths = [UInt8](repeating: 0, count: 320)
        var count = 0
        var previous: UInt8 = 0
        let total = literalCount + distanceCount
        while count < total {
            var entry = codeLengthTable[Int(peek(c, at: position, fast: false) & UInt64(codeLengthSize - 1))]
            if entry == Self.undefinedEntry {
                readUndefinedTableEntry = true
                entry = 0
            }
            let length = Int(entry & 0xF) + 1
            if max(0, bits - position) < length { return false }
            let symbol = Int(entry >> 4)
            position += length
            c.position = position
            if symbol < 16 {
                lengths[count] = UInt8(symbol)
                count += 1
                previous = UInt8(symbol)
                continue
            }
            let available = max(0, bits - position)
            let repeatCount: Int
            var value: UInt8 = 0
            if symbol == 16 {
                if available < 2 { return false }
                repeatCount = Int(peek(c, at: position, fast: false) & 3) + 3
                position += 2
                value = previous
            } else if symbol == 17 {
                if available < 3 { return false }
                repeatCount = Int(peek(c, at: position, fast: false) & 7) + 3
                position += 3
            } else {
                if available < 7 { return false }
                repeatCount = Int(peek(c, at: position, fast: false) & 0x7F) + 11
                position += 7
            }
            c.position = position
            if count + repeatCount > 319 { return false }
            for i in 0..<repeatCount { lengths[count + i] = value }
            count += repeatCount
        }
        guard let literalSize = Self.buildTable(&c.literalTable, lengths: lengths[0..<literalCount], limit: c.literalTableSize)
        else { return false }
        guard
            let distanceSize = Self.buildTable(
                &c.distanceTable, lengths: lengths[literalCount..<total], limit: c.distanceTableSize)
        else { return false }
        c.literalTableSize = literalSize
        c.distanceTableSize = distanceSize
        return true
    }

    private enum Step { case blockHeader, storedHeader, storedCopy, dynamicHeader, startSymbols, symbols, emit, lengthDistance, copy }

    /// One `zlibDecodeBuffer` (fast) or `zlibDecodeBufferSafe` (careful) call. Returns what the
    /// platform's function does: the output position when it stops at the end of the stream, on a
    /// full destination or inside a stored block, and 0 otherwise.
    @discardableResult
    private func decode(_ c: inout Context, fast: Bool) -> Int {
        if c.state == Self.done { return 0 }
        decodeSteps(&c, fast: fast)
        switch c.state {
        case 2, 6, 10, Self.done: return c.outputPosition
        default: return 0
        }
    }

    /// Value of decoding tables no block has written in a buffer decode, whose platform tables live
    /// in uninitialized scratch memory. No real entry has it (symbols stop at 287).
    private static let unwrittenEntry: UInt16 = 0xFFFF

    private enum SymbolStep { case symbols, emit, lengthDistance, checkedCopy, copy }

    /// Which decoder runs the symbol loop, as a type so each gets its own specialized loop.
    private protocol DecodingMode { static var fast: Bool { get } }
    private enum FastDecoding: DecodingMode { static var fast: Bool { true } }
    private enum CarefulDecoding: DecodingMode { static var fast: Bool { false } }

    /// Loads the bits at `position` the way `load` does, inlined for the symbol loop; returns the
    /// bits and how many of them are valid.
    @inline(__always)
    private static func loadBits(
        _ input: UnsafePointer<UInt8>, at position: Int, bits: Int, fast: Bool
    ) -> (UInt64, Int) {
        let shift = position & 7
        if fast {
            let word = UInt64(littleEndian: UnsafeRawPointer(input + (position >> 3)).loadUnaligned(as: UInt64.self))
            return (word >> UInt64(shift), 64 &- shift)
        }
        let count = min(8, (bits + 7 - position) >> 3)
        guard count > 0 else { return (0, 0) }
        var word: UInt64 = 0
        let base = input + (position >> 3)
        for i in 0..<count { word |= UInt64(base[i]) << UInt64(8 * i) }
        return (word >> UInt64(shift), 8 * count - shift)
    }

    /// Copies `length` bytes from `distance` back. When `room` leaves space for an overhang, it
    /// copies whole 16-, 8- or (for overlapping copies, once the first eight bytes set up a whole
    /// number of periods) 8-byte words; otherwise byte by byte.
    @inline(__always)
    private static func copyMatch(_ target: UnsafeMutablePointer<UInt8>, distance: Int, length: Int, room: Int) {
        let source = target - distance
        guard length &+ 16 <= room else {
            for i in 0..<length { target[i] = source[i] }
            return
        }
        if distance >= 16 {
            var index = 0
            repeat {
                UnsafeMutableRawPointer(target + index).storeBytes(
                    of: UnsafeRawPointer(source + index).loadUnaligned(as: SIMD16<UInt8>.self), as: SIMD16<UInt8>.self)
                index &+= 16
            } while index < length
        } else if distance >= 8 {
            var index = 0
            repeat {
                UnsafeMutableRawPointer(target + index).storeBytes(
                    of: UnsafeRawPointer(source + index).loadUnaligned(as: UInt64.self), as: UInt64.self)
                index &+= 8
            } while index < length
        } else if distance == 1 {
            target.update(repeating: source.pointee, count: length)
        } else {
            // The bytes repeat with period `distance`, so after the first eight a whole number of
            // periods (at least eight bytes) back holds the same bytes.
            for i in 0..<8 { target[i] = source[i] }
            let period = distance * ((8 + distance - 1) / distance)
            var index = 8
            while index < length {
                UnsafeMutableRawPointer(target + index).storeBytes(
                    of: UnsafeRawPointer(target + index - period).loadUnaligned(as: UInt64.self), as: UInt64.self)
                index &+= 8
            }
        }
    }

    /// The literal/length and distance steps of `decodeSteps`, run over local copies of the
    /// context: returns true at the end of a block, false when it stopped with `c.state` set.
    private func decodeSymbols<Mode: DecodingMode>(
        _ c: inout Context, resume: SymbolStep, length startLength: Int, distance startDistance: Int, mode: Mode.Type
    ) -> Bool {
        let fast = Mode.fast
        let bits = c.bits
        let literalMask = UInt64(Int64(c.literalMask))
        let distanceMask = UInt64(Int64(c.distanceMask))
        // The context's cache mask is always 2^n - 1: n valid bits. They are counted here, and may
        // go negative where the mask's shifts would have bottomed out at zero.
        let literalBits = literalMask.nonzeroBitCount
        var cache = c.cache
        var validBits = 64 - c.cacheMask.leadingZeroBitCount
        var position = c.position
        var outputPosition = c.outputPosition
        let outputEnd = c.outputPosition + c.outputRemaining
        var symbol = c.symbol
        var length = startLength
        var distance = startDistance
        var undefined = false
        let window = self.window
        let input = UnsafePointer(self.input)
        defer {
            c.cache = cache
            c.cacheMask = validBits <= 0 ? 0 : UInt64.max >> UInt64(64 - validBits)
            c.position = position
            c.outputPosition = outputPosition
            c.outputRemaining = outputEnd - outputPosition
            c.symbol = symbol
            if undefined { readUndefinedTableEntry = true }
        }
        // The storages are held for the loop, which never writes the tables.
        let literalStorage = c.literalTable.storage
        let distanceStorage = c.distanceTable.storage
        defer { withExtendedLifetime((literalStorage, distanceStorage)) {} }
        let literals = UnsafePointer(literalStorage.entries)
        let distances = UnsafePointer(distanceStorage.entries)
        let lengthBases = Self.lengthBasePointer
        let distanceBases = Self.distanceBasePointer
        var step = resume
        while true {
            switch step {
            case .symbols, .emit:
                // Literals run in this inner loop; a length or end-of-block symbol leaves it.
                if step == .symbols || symbol <= 0xFF {
                    var pending = step == .emit
                    while true {
                        if !pending {
                            if validBits < literalBits {
                                if bits <= position {
                                    c.state = 5
                                    return false
                                }
                                if fast {
                                    let word = UnsafeRawPointer(input + (position &>> 3)).loadUnaligned(as: UInt64.self)
                                    cache = UInt64(littleEndian: word) &>> UInt64(position & 7)
                                    validBits = 64 &- (position & 7)
                                } else {
                                    (cache, validBits) = Self.loadBits(input, at: position, bits: bits, fast: false)
                                }
                            }
                            var entry = literals[Int(cache & literalMask)]
                            if entry == Self.unwrittenEntry {
                                undefined = true
                                entry = 0
                            }
                            let codeLength = UInt64(entry & 0xF) &+ 1
                            symbol = Int(entry >> 4)
                            cache >>= codeLength
                            validBits &-= Int(codeLength)
                            position &+= Int(codeLength)
                            if symbol > 0xFF { break }
                        }
                        pending = false
                        if outputPosition == outputEnd {
                            c.state = 6
                            return false
                        }
                        window[outputPosition] = UInt8(truncatingIfNeeded: symbol)
                        outputPosition &+= 1
                    }
                }
                symbol -= 0x100
                if symbol == 0 { return true }
                step = .lengthDistance
            case .lengthDistance:
                if bits <= position {
                    c.state = 7
                    return false
                }
                if fast {
                    let word = UnsafeRawPointer(input + (position &>> 3)).loadUnaligned(as: UInt64.self)
                    cache = UInt64(littleEndian: word) &>> UInt64(position & 7)
                    validBits = 64 &- (position & 7)
                } else {
                    (cache, validBits) = Self.loadBits(input, at: position, bits: bits, fast: false)
                }
                if symbol >= 30 {
                    c.state = Self.failed
                    return false
                }
                length = lengthBases[symbol]
                if symbol >= 9 && symbol != 29 {
                    let extra = UInt64((symbol - 5) >> 2)
                    length &+= Int(cache & ((1 << extra) &- 1))
                    cache >>= extra
                    validBits &-= Int(extra)
                    position &+= Int(extra)
                }
                var entry = distances[Int(cache & distanceMask)]
                if entry == Self.unwrittenEntry {
                    undefined = true
                    entry = 0
                }
                if entry >= 0x1E0 {
                    c.state = Self.failed
                    return false
                }
                let distanceSymbol = Int(entry >> 4)
                distance = distanceBases[distanceSymbol]
                let codeLength = UInt64(entry & 0xF) &+ 1
                cache >>= codeLength
                validBits &-= Int(codeLength)
                position &+= Int(codeLength)
                if entry >= 0x40 {
                    let extra = UInt64((distanceSymbol - 2) >> 1)
                    distance &+= Int(cache & ((1 << extra) &- 1))
                    cache >>= extra
                    validBits &-= Int(extra)
                    position &+= Int(extra)
                }
                step = .checkedCopy
            case .checkedCopy, .copy:
                if step == .checkedCopy && distance - 1 >= outputPosition {
                    c.state = Self.failed
                    return false
                }
                let room = outputEnd - outputPosition
                if room < length {
                    for i in 0..<room { window[outputPosition + i] = window[outputPosition + i - distance] }
                    outputPosition = outputEnd
                    c.matchDistance = distance
                    c.matchRemaining = length - room
                    c.state = 10
                    return false
                }
                Self.copyMatch(window + outputPosition, distance: distance, length: length, room: room)
                outputPosition &+= length
                step = .symbols
            }
        }
    }

    private func decodeSteps(_ c: inout Context, fast: Bool) {
        if c.state > 10 {
            c.state = Self.failed
            return
        }
        var step: Step
        switch c.state {
        case 0: step = .blockHeader
        case 1: step = .storedHeader
        case 2: step = .storedCopy
        case 3: step = .dynamicHeader
        case 4: step = .startSymbols
        case 5: step = .symbols
        case 6: step = .emit
        case 7: step = .lengthDistance
        case 9, 10: step = .copy
        default:
            c.state = Self.failed
            return
        }
        let length = c.matchRemaining
        let distance = c.matchDistance
        var checkDistance = c.state == 9
        while true {
            switch step {
            case .blockHeader:
                if c.lastBlock {
                    c.state = Self.done
                    return
                }
                if max(0, c.bits - c.position) <= 2 {
                    c.state = 0
                    return
                }
                let header = peek(c, at: c.position, fast: fast)
                c.lastBlock = header & 1 != 0
                let type = (header >> 1) & 3
                c.position += 3
                c.literalTableSize = 0x8000
                c.distanceTableSize = 0x8000
                switch type {
                case 0: step = .storedHeader
                case 1:
                    c.literalTableSize = Self.buildTable(&c.literalTable, lengths: Self.fixedLiteralLengths[...], limit: 0x8000)!
                    c.distanceTableSize = Self.buildTable(&c.distanceTable, lengths: Self.fixedDistanceLengths[...], limit: 0x8000)!
                    step = .startSymbols
                case 2: step = .dynamicHeader
                default:
                    c.state = Self.failed
                    return
                }
            case .storedHeader:
                if max(0, c.bits - c.position) <= 15 {
                    c.state = 1
                    return
                }
                let aligned = (c.position + 7) & ~7
                c.position = aligned
                c.storedRemaining = Int(peek(c, at: aligned, fast: fast) & 0xFFFF)
                c.position = aligned + 32
                step = .storedCopy
            case .storedCopy:
                let available = max(0, c.bits - c.position) >> 3
                let count = min(min(available, c.outputRemaining), c.storedRemaining)
                (window + c.outputPosition).update(from: input + (c.position >> 3), count: count)
                c.position += count * 8
                c.outputRemaining -= count
                c.outputPosition += count
                if c.storedRemaining - count > 0 {
                    c.storedRemaining -= count
                    c.state = 2
                    return
                }
                step = .blockHeader
            case .dynamicHeader:
                let start = c.position
                if readDynamicTables(&c) {
                    step = .startSymbols
                } else {
                    c.position = start
                    c.state = 3
                    return
                }
            case .startSymbols:
                c.cache = 0
                c.cacheMask = 0
                c.literalMask = Int32(c.literalTableSize - 1)
                c.distanceMask = Int32(c.distanceTableSize - 1)
                step = .symbols
            case .symbols, .emit, .lengthDistance, .copy:
                let resume: SymbolStep
                switch step {
                case .symbols: resume = .symbols
                case .emit: resume = .emit
                case .lengthDistance: resume = .lengthDistance
                default: resume = checkDistance ? .checkedCopy : .copy
                }
                let finishedBlock =
                    fast
                    ? decodeSymbols(&c, resume: resume, length: length, distance: distance, mode: FastDecoding.self)
                    : decodeSymbols(&c, resume: resume, length: length, distance: distance, mode: CarefulDecoding.self)
                guard finishedBlock else { return }
                checkDistance = false
                step = .blockHeader
            }
        }
    }
}
