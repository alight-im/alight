/// A stream decoder that follows brotli 1.0.9, the version the platform uses
/// (`BrotliDecoderDecompressStream` with `BROTLI_DECODER_PARAM_LARGE_WINDOW`), state for
/// state, so that every call consumes, produces and reports exactly what the platform does: input
/// that cannot complete a read is parked in an internal buffer, unused whole bytes are returned to
/// the caller, and decoded bytes leave the ring buffer only at the points brotli flushes it.
///
/// Only the decoder's "safe" paths exist here; brotli's fast paths reach the same states.
///
/// The state is a value mutated in place by its owner, `BrotliStreamDecoder`, which reaches it
/// once per call; it is never copied, and the owner frees its buffers with `deallocate()`.
struct BrotliDecoderState {
    enum Result {
        case success
        case needsMoreInput
        case needsMoreOutput
        case error
    }

    /// Internal outcome of a decoding step (`BrotliDecoderErrorCode`).
    private enum Code: Equatable {
        case success
        case needsMoreInput
        case needsMoreOutput
        case failure
    }

    private enum State {
        case uninited, largeWindowBits, initialize, metablockBegin, metablockHeader
        case beforeCompressedMetablockHeader, huffmanCode0, huffmanCode1, huffmanCode2, huffmanCode3
        case uncompressed, metadata, metablockHeader2, contextModes, contextMap1, contextMap2, treeGroup
        case beforeCompressedMetablockBody, commandBegin, commandInner, commandPostDecodeLiterals
        case commandPostWrapCopy, commandInnerWrite, commandPostWrite1, commandPostWrite2, metablockDone, done
    }

    private enum HeaderSubstate { case none, empty, nibbles, size, uncompressed, reserved, bytes, metadata }
    private enum Uint8Substate { case none, short, long }
    private enum HuffmanSubstate { case none, simpleSize, simpleRead, simpleBuild, complex, lengthSymbols }
    private enum ContextMapSubstate { case none, readPrefix, huffman, decode, transform }

    private static let huffmanTableBits = 8
    private static let huffmanTableMask = 0xFF
    private static let maxCodeLength = 15
    private static let maxCodeLengthCodeLength = 5
    private static let codeLengthCodes = 18
    private static let ringBufferWriteAheadSlack = 42
    private static let maxAllowedDistance = 0x7FFF_FFFC
    private static let codeLengthCodeOrder = [1, 2, 3, 4, 0, 5, 17, 6, 16, 7, 8, 9, 10, 11, 12, 13, 14, 15]
    private static let codeLengthPrefixLength = [2, 2, 2, 3, 2, 2, 2, 4, 2, 2, 2, 3, 2, 2, 2, 4]
    private static let codeLengthPrefixValue = [0, 4, 3, 2, 0, 4, 3, 1, 0, 4, 3, 2, 0, 4, 3, 5]

    // MARK: Bit reader

    private var value: UInt64 = 0
    private var bitPosition = 64
    private var readerNext: UnsafePointer<UInt8>
    private var readerAvailable = 0
    /// Input parked between calls when a read could not complete (`s->buffer`).
    private let parked: UnsafeMutablePointer<UInt8>
    private var parkedLength = 0

    private struct ReaderState {
        let value: UInt64
        let bitPosition: Int
        let next: UnsafePointer<UInt8>
        let available: Int
    }

    private var availableBits: Int { 64 - bitPosition }

    private func saveReader() -> ReaderState {
        ReaderState(value: value, bitPosition: bitPosition, next: readerNext, available: readerAvailable)
    }

    private mutating func restoreReader(_ state: ReaderState) {
        value = state.value
        bitPosition = state.bitPosition
        readerNext = state.next
        readerAvailable = state.available
    }

    private mutating func pullByte() -> Bool {
        guard readerAvailable != 0 else { return false }
        value = (value >> 8) | UInt64(readerNext.pointee) << 56
        bitPosition -= 8
        readerAvailable -= 1
        readerNext += 1
        return true
    }

    private var bitsUnmasked: UInt64 { bitPosition >= 64 ? 0 : value >> UInt64(bitPosition) }

    private static func mask(_ n: Int) -> UInt32 { n >= 32 ? .max : (1 << UInt32(n)) - 1 }

    /// The input a call must still hold for whole words to be read ahead (`BROTLI_FAST_INPUT_SLACK`).
    /// With less, and always while reading parked input, bytes are pulled one at a time.
    private static let fastInputSlack = 28

    /// Pulls every byte the accumulator has room for in one step, when the input is long enough.
    /// The bytes read ahead are the ones single pulls would bring in next, and whole unused bytes
    /// go back to the input when a call ends, so what a call consumes does not change.
    @inline(__always)
    private mutating func refill() {
        guard readerAvailable >= Self.fastInputSlack else { return }
        let bytes = bitPosition >> 3
        let word = UInt64(littleEndian: UnsafeRawPointer(readerNext).loadUnaligned(as: UInt64.self))
        value = bytes >= 8 ? word : (value >> UInt64(8 * bytes)) | (word << UInt64(64 - 8 * bytes))
        bitPosition -= 8 * bytes
        readerNext += bytes
        readerAvailable -= bytes
    }

    @inline(__always)
    private mutating func safeGetBits(_ n: Int) -> UInt32? {
        if availableBits < n { refill() }
        while availableBits < n {
            if !pullByte() { return nil }
        }
        return UInt32(truncatingIfNeeded: bitsUnmasked) & Self.mask(n)
    }

    @inline(__always)
    private mutating func dropBits(_ n: Int) { bitPosition += n }

    @inline(__always)
    private mutating func takeBits(_ n: Int) -> UInt32 {
        let bits = UInt32(truncatingIfNeeded: bitsUnmasked) & Self.mask(n)
        dropBits(n)
        return bits
    }

    @inline(__always)
    private mutating func safeReadBits(_ n: Int) -> UInt32? {
        if availableBits < n { refill() }
        while availableBits < n {
            if !pullByte() { return nil }
        }
        return takeBits(n)
    }

    /// `SafeReadBits`/`SafeReadBits32`: zero bits always succeed.
    private mutating func safeReadBitsAllowingZero(_ n: Int) -> UInt32? {
        n == 0 ? 0 : safeReadBits(n)
    }

    private mutating func warmup() -> Bool {
        if availableBits == 0 { return pullByte() }
        return true
    }

    /// Returns whole unread bytes of the accumulator to the input (`BrotliBitReaderUnload`).
    private mutating func unload() {
        let unusedBytes = availableBits >> 3
        let unusedBits = unusedBytes << 3
        readerAvailable += unusedBytes
        readerNext -= unusedBytes
        value = unusedBits == 64 ? 0 : value << UInt64(unusedBits)
        bitPosition += unusedBits
    }

    private mutating func jumpToByteBoundary() -> Bool {
        let padCount = availableBits & 7
        var pad: UInt32 = 0
        if padCount != 0 { pad = takeBits(padCount) }
        return pad == 0
    }

    private var remainingBytes: Int {
        let cap = 1 << 30
        if readerAvailable > cap { return cap }
        return readerAvailable + (availableBits >> 3)
    }

    private mutating func copyBytes(to destination: UnsafeMutablePointer<UInt8>, count initial: Int) {
        var dest = destination
        var num = initial
        while availableBits >= 8 && num > 0 {
            dest.pointee = UInt8(truncatingIfNeeded: bitsUnmasked)
            dropBits(8)
            dest += 1
            num -= 1
        }
        dest.update(from: readerNext, count: num)
        readerAvailable -= num
        readerNext += num
    }

    // MARK: Huffman tables

    /// A table entry: code length (or second-level table bits) and symbol (or table offset).
    private struct HuffmanCode {
        var bits: UInt8
        var value: UInt16
    }

    private static func reverseBits8(_ v: Int) -> Int {
        var r = 0
        for i in 0..<8 where v & (1 << i) != 0 { r |= 1 << (7 - i) }
        return r
    }

    private static let reverseBitsTable: [Int] = (0..<256).map(reverseBits8)

    private static func replicate(_ table: UnsafeMutablePointer<HuffmanCode>, step: Int, end initialEnd: Int, _ code: HuffmanCode) {
        var end = initialEnd
        repeat {
            end -= step
            table[end] = code
        } while end > 0
    }

    private static func nextTableBitSize(_ count: UnsafePointer<UInt16>, _ initialLength: Int, rootBits: Int) -> Int {
        var length = initialLength
        var left = 1 << (length - rootBits)
        while length < maxCodeLength {
            left -= Int(count[length])
            if left <= 0 { break }
            length += 1
            left <<= 1
        }
        return length - rootBits
    }

    private static func buildCodeLengthsTable(
        _ table: UnsafeMutablePointer<HuffmanCode>, codeLengths: [UInt8], count: [UInt16]
    ) {
        var sorted = [Int](repeating: 0, count: codeLengthCodes)
        var offset = [Int](repeating: 0, count: maxCodeLengthCodeLength + 1)
        var symbol = -1
        for bits in 1...maxCodeLengthCodeLength {
            symbol += Int(count[bits])
            offset[bits] = symbol
        }
        offset[0] = codeLengthCodes - 1
        symbol = codeLengthCodes
        repeat {
            symbol -= 1
            let length = Int(codeLengths[symbol])
            sorted[offset[length]] = symbol
            offset[length] -= 1
        } while symbol != 0
        let tableSize = 1 << maxCodeLengthCodeLength
        if offset[0] == 0 {
            let code = HuffmanCode(bits: 0, value: UInt16(sorted[0]))
            for key in 0..<tableSize { table[key] = code }
            return
        }
        var key = 0
        var keyStep = 1 << 7
        symbol = 0
        var step = 2
        for bits in 1...maxCodeLengthCodeLength {
            var bitsCount = Int(count[bits])
            while bitsCount != 0 {
                let code = HuffmanCode(bits: UInt8(bits), value: UInt16(sorted[symbol]))
                symbol += 1
                replicate(table + reverseBitsTable[key], step: step, end: tableSize, code)
                key += keyStep
                bitsCount -= 1
            }
            step <<= 1
            keyStep >>= 1
        }
    }

    /// `BrotliBuildHuffmanTable`; `symbolLists` is offset so index -16...-1 are the list heads.
    private static func buildHuffmanTable(
        _ rootTable: UnsafeMutablePointer<HuffmanCode>, rootBits: Int, symbolLists: UnsafePointer<UInt16>,
        count: UnsafeMutablePointer<UInt16>
    ) -> Int {
        var maxLength = -1
        while symbolLists[maxLength] == 0xFFFF { maxLength -= 1 }
        maxLength += maxCodeLength + 1
        var table = rootTable
        var tableBits = rootBits
        var tableSize = 1 << tableBits
        var totalSize = tableSize
        if tableBits > maxLength {
            tableBits = maxLength
            tableSize = 1 << tableBits
        }
        var key = 0
        var keyStep = 1 << 7
        var step = 2
        var bits = 1
        repeat {
            var symbol = bits - (maxCodeLength + 1)
            var bitsCount = Int(count[bits])
            while bitsCount != 0 {
                symbol = Int(symbolLists[symbol])
                replicate(
                    table + reverseBitsTable[key], step: step, end: tableSize,
                    HuffmanCode(bits: UInt8(bits), value: UInt16(symbol)))
                key += keyStep
                bitsCount -= 1
            }
            step <<= 1
            keyStep >>= 1
            bits += 1
        } while bits <= tableBits
        while totalSize != tableSize {
            (table + tableSize).update(from: table, count: tableSize)
            tableSize <<= 1
        }
        keyStep = (1 << 7) >> (rootBits - 1)
        var subKey = 1 << 8
        var subKeyStep = 1 << 7
        step = 2
        var length = rootBits + 1
        while length <= maxLength {
            var symbol = length - (maxCodeLength + 1)
            while count[length] != 0 {
                if subKey == 1 << 8 {
                    table += tableSize
                    tableBits = nextTableBitSize(count, length, rootBits: rootBits)
                    tableSize = 1 << tableBits
                    totalSize += tableSize
                    subKey = reverseBitsTable[key]
                    key += keyStep
                    rootTable[subKey] = HuffmanCode(
                        bits: UInt8(tableBits + rootBits), value: UInt16(truncatingIfNeeded: (table - rootTable) - subKey))
                    subKey = 0
                }
                symbol = Int(symbolLists[symbol])
                replicate(
                    table + reverseBitsTable[subKey], step: step, end: tableSize,
                    HuffmanCode(bits: UInt8(length - rootBits), value: UInt16(symbol)))
                subKey += subKeyStep
                count[length] -= 1
            }
            step <<= 1
            subKeyStep >>= 1
            length += 1
        }
        return totalSize
    }

    private static func buildSimpleHuffmanTable(
        _ table: UnsafeMutablePointer<HuffmanCode>, rootBits: Int, values initial: [UInt16], numSymbols: Int
    ) -> Int {
        var val = initial
        var tableSize = 1
        let goalSize = 1 << rootBits
        func code(_ bits: UInt8, _ v: UInt16) -> HuffmanCode { HuffmanCode(bits: bits, value: v) }
        switch numSymbols {
        case 0:
            table[0] = code(0, val[0])
        case 1:
            if val[1] > val[0] {
                table[0] = code(1, val[0])
                table[1] = code(1, val[1])
            } else {
                table[0] = code(1, val[1])
                table[1] = code(1, val[0])
            }
            tableSize = 2
        case 2:
            table[0] = code(1, val[0])
            table[2] = code(1, val[0])
            if val[2] > val[1] {
                table[1] = code(2, val[1])
                table[3] = code(2, val[2])
            } else {
                table[1] = code(2, val[2])
                table[3] = code(2, val[1])
            }
            tableSize = 4
        case 3:
            for i in 0..<3 {
                for k in (i + 1)..<4 where val[k] < val[i] { val.swapAt(k, i) }
            }
            table[0] = code(2, val[0])
            table[2] = code(2, val[1])
            table[1] = code(2, val[2])
            table[3] = code(2, val[3])
            tableSize = 4
        default:
            if val[3] < val[2] { val.swapAt(3, 2) }
            table[0] = code(1, val[0])
            table[1] = code(2, val[1])
            table[2] = code(1, val[0])
            table[3] = code(3, val[2])
            table[4] = code(1, val[0])
            table[5] = code(2, val[1])
            table[6] = code(1, val[0])
            table[7] = code(3, val[3])
            tableSize = 8
        }
        while tableSize != goalSize {
            (table + tableSize).update(from: table, count: tableSize)
            tableSize <<= 1
        }
        return goalSize
    }

    /// Decodes a symbol with whatever bits are buffered (`SafeReadSymbol`/`SafeDecodeSymbol`).
    @inline(__always)
    private mutating func safeReadSymbol(_ table: UnsafePointer<HuffmanCode>) -> Int? {
        if let bits = safeGetBits(15) {
            var entry = table + Int(bits) & Self.huffmanTableMask
            if Int(entry.pointee.bits) > Self.huffmanTableBits {
                let nbits = Int(entry.pointee.bits) - Self.huffmanTableBits
                dropBits(Self.huffmanTableBits)
                entry += Int(entry.pointee.value) + Int((bits >> 8) & Self.mask(nbits))
            }
            dropBits(Int(entry.pointee.bits))
            return Int(entry.pointee.value)
        }
        var available = availableBits
        if available == 0 {
            return table.pointee.bits == 0 ? Int(table.pointee.value) : nil
        }
        var val = UInt32(truncatingIfNeeded: bitsUnmasked)
        var entry = table + Int(val) & Self.huffmanTableMask
        if Int(entry.pointee.bits) <= Self.huffmanTableBits {
            guard Int(entry.pointee.bits) <= available else { return nil }
            dropBits(Int(entry.pointee.bits))
            return Int(entry.pointee.value)
        }
        if available <= Self.huffmanTableBits { return nil }
        val = (val & Self.mask(Int(entry.pointee.bits))) >> 8
        available -= Self.huffmanTableBits
        entry += Int(entry.pointee.value) + Int(val)
        if available < Int(entry.pointee.bits) { return nil }
        dropBits(Self.huffmanTableBits + Int(entry.pointee.bits))
        return Int(entry.pointee.value)
    }

    // MARK: Bit cursor

    /// The bit reader held in local variables while commands are decoded, so the accumulator stays
    /// in registers across the bytes stored to the ring buffer.
    ///
    /// Every method needs at least `fastInputSlack` bytes of input left when a step starts; a step
    /// fills at most twice. With that much input a read cannot run short, and it takes exactly the
    /// bits the checked readers take.
    private struct BitCursor {
        var value: UInt64
        var bitPosition: Int
        var next: UnsafePointer<UInt8>
        var available: Int

        /// Whether a step may use the unchecked reads.
        @inline(__always)
        var hasSlack: Bool { available >= BrotliDecoderState.fastInputSlack }

        /// Pulls every byte the accumulator has room for, leaving at least 57 bits.
        @inline(__always)
        mutating func fill() {
            let bytes = bitPosition >> 3
            if bytes == 0 { return }
            let word = UInt64(littleEndian: UnsafeRawPointer(next).loadUnaligned(as: UInt64.self))
            if bytes >= 8 {
                value = word
            } else {
                let shift = UInt64(truncatingIfNeeded: 8 &* bytes)
                value = (value &>> shift) | (word &<< (64 &- shift))
            }
            bitPosition &-= 8 &* bytes
            next += bytes
            available &-= bytes
        }

        /// Fills when fewer than 32 bits are left.
        @inline(__always)
        mutating func fillIfLow() {
            if bitPosition > 32 { fill() }
        }

        /// Reads `n` bits, at most 32; at least `n` must be in the accumulator.
        @inline(__always)
        mutating func bits(_ n: Int) -> UInt32 {
            let bits = UInt32(truncatingIfNeeded: value &>> UInt64(truncatingIfNeeded: bitPosition)) & BrotliDecoderState.mask(n)
            bitPosition &+= n
            return bits
        }

        /// Reads one symbol; at least 15 bits must be in the accumulator.
        @inline(__always)
        mutating func symbol(_ table: UnsafePointer<HuffmanCode>) -> Int {
            let bits = UInt32(truncatingIfNeeded: value &>> UInt64(truncatingIfNeeded: bitPosition))
            var entry = table + Int(bits & 0xFF)
            var length = Int(entry.pointee.bits)
            if length > BrotliDecoderState.huffmanTableBits {
                let extra = length &- BrotliDecoderState.huffmanTableBits
                bitPosition &+= BrotliDecoderState.huffmanTableBits
                entry += Int(entry.pointee.value) + Int((bits &>> 8) & BrotliDecoderState.mask(extra))
                length = Int(entry.pointee.bits)
            }
            bitPosition &+= length
            return Int(entry.pointee.value)
        }
    }

    private func loadCursor() -> BitCursor {
        BitCursor(value: value, bitPosition: bitPosition, next: readerNext, available: readerAvailable)
    }

    private mutating func storeCursor(_ cursor: BitCursor) {
        value = cursor.value
        bitPosition = cursor.bitPosition
        readerNext = cursor.next
        readerAvailable = cursor.available
    }

    // MARK: Decoder state

    private var state = State.uninited
    private var failed = false
    private var largeWindow = true
    private var windowBits = 0
    private var pos = 0
    private var maxBackwardDistance = 0
    private var maxDistance = 0
    private var ringBufferSize = 0
    private var newRingBufferSize = 0
    private var ringBufferMask = 0
    private var ringBuffer: UnsafeMutablePointer<UInt8>?
    private var rbRoundtrips = 0
    private var partialPosOut = 0
    /// The number of decoded bytes after which the decoder stops at the next command or
    /// meta-block boundary and reports `needsMoreOutput`, instead of decoding on until the ring
    /// buffer is full. Not part of the stream API: only `decodeLeadingBytes` sets it.
    private var outputLimit = Int.max
    private var shouldWrapRingBuffer = false
    private var loopCounter = 0
    private var metaBlockRemainingLength = 0
    private var isLastMetablock = false
    private var isUncompressed = false
    private var isMetadata = false
    private var sizeNibbles = 0
    private var headerSubstate = HeaderSubstate.none
    private var uint8Substate = Uint8Substate.none
    private var uncompressedWriting = false
    private var readBlockLengthSuffix = false
    private var blockLengthIndex = 0
    /// The last four distances, stored inline.
    private var distanceRing = SIMD4<Int>(16, 15, 11, 4)
    private var distanceRingIndex = 0
    private var distanceCode = 0
    private var distanceContext = 0
    private var copyLength = 0

    private var numBlockTypes = [1, 1, 1]
    /// The symbols left in the current literal, command and distance block, stored inline; the
    /// fourth lane is unused.
    private var blockLength = SIMD4<Int>(1 << 24, 1 << 24, 1 << 24, 0)
    private var blockTypeRing = [1, 0, 1, 0, 1, 0]
    private var blockTypeTrees: [UnsafeMutablePointer<HuffmanCode>] = []
    private var blockLengthTrees: [UnsafeMutablePointer<HuffmanCode>] = []
    private var contextModes: [UInt8] = []
    private var contextMap: [UInt8] = []
    private var distanceContextMap: [UInt8] = []
    private var numLiteralTrees = 0
    private var numDistanceTrees = 0
    private var distancePostfixBits = 0
    private var numDirectDistanceCodes = 0
    private var trivialLiteralContexts = [UInt32](repeating: 0, count: 8)
    private var contextMapSliceOffset = 0
    private var distanceContextMapSliceOffset = 0
    private var trivialLiteralContext = false
    private var literalTree = 0
    private var contextLookupOffset = 0
    private var commandTree = 0
    private var distanceTreeIndex = 0
    private var distanceExtraBits: [UInt8] = []
    private var distanceOffset: [UInt32] = []

    /// A group of prefix codes sharing one allocation (`HuffmanTreeGroup`).
    private struct TreeGroup {
        var trees: [UnsafeMutablePointer<HuffmanCode>] = []
        var codes: UnsafeMutablePointer<HuffmanCode>?
        var alphabetSizeMax = 0
        var alphabetSizeLimit = 0
        var count = 0
    }

    private var literalGroup = TreeGroup()
    private var commandGroup = TreeGroup()
    private var distanceGroup = TreeGroup()

    // Header arena (`BrotliMetablockHeaderArena`).
    private var huffmanSubstate = HuffmanSubstate.none
    private var treeGroupLooping = false
    private var contextMapSubstate = ContextMapSubstate.none
    private var subLoopCounter = 0
    private var symbol = 0
    private var repeatCount = 0
    /// Remaining Kraft space; `uint32_t` in brotli, so an over-full code wraps instead of ending.
    private var space: UInt32 = 0
    private var previousCodeLength = 0
    private var repeatCodeLength = 0
    private var codeLengthHistogram = [UInt16](repeating: 0, count: 16)
    private var codeLengthCodeLengths = [UInt8](repeating: 0, count: 18)
    private var nextSymbol = [Int](repeating: 0, count: 16)
    /// `symbols_lists_array`: 16 list heads followed by the symbol lists.
    private let symbolListsArray: UnsafeMutablePointer<UInt16>
    private var codeLengthTable: UnsafeMutablePointer<HuffmanCode>
    private var treeIndex = 0
    private var nextTree: UnsafeMutablePointer<HuffmanCode>?
    private var contextIndex = 0
    private var maxRunLengthPrefix = 0
    private var contextMapCode = 0xFFFF
    private var contextMapTable: UnsafeMutablePointer<HuffmanCode>
    private var allocations: [UnsafeMutableRawPointer] = []

    init(largeWindow: Bool, outputLimit: Int = .max) {
        self.largeWindow = largeWindow
        self.outputLimit = outputLimit
        parked = .allocate(capacity: 8)
        parked.initialize(repeating: 0, count: 8)
        readerNext = UnsafePointer(parked)
        symbolListsArray = .allocate(capacity: 16 + 704)
        symbolListsArray.initialize(repeating: 0, count: 16 + 704)
        codeLengthTable = .allocate(capacity: 32)
        codeLengthTable.initialize(repeating: HuffmanCode(bits: 0, value: 0), count: 32)
        contextMapTable = .allocate(capacity: 646)
        contextMapTable.initialize(repeating: HuffmanCode(bits: 0, value: 0), count: 646)
    }

    /// Frees every buffer the state owns. Called once, by the owner, when it goes away.
    func deallocate() {
        parked.deallocate()
        symbolListsArray.deallocate()
        codeLengthTable.deallocate()
        contextMapTable.deallocate()
        ringBuffer?.deallocate()
        for allocation in allocations { allocation.deallocate() }
        literalGroup.codes?.deallocate()
        commandGroup.codes?.deallocate()
        distanceGroup.codes?.deallocate()
    }

    private func allocateCodes(_ count: Int) -> UnsafeMutablePointer<HuffmanCode> {
        let p = UnsafeMutablePointer<HuffmanCode>.allocate(capacity: count)
        p.initialize(repeating: HuffmanCode(bits: 0, value: 0), count: count)
        return p
    }

    private mutating func freeTreeGroups() {
        literalGroup.codes?.deallocate()
        commandGroup.codes?.deallocate()
        distanceGroup.codes?.deallocate()
        literalGroup = TreeGroup()
        commandGroup = TreeGroup()
        distanceGroup = TreeGroup()
    }

    private var symbolLists: UnsafeMutablePointer<UInt16> { symbolListsArray + 16 }

    // MARK: Header decoding

    private mutating func decodeWindowBits() -> Code {
        let large = largeWindow
        largeWindow = false
        var n = takeBits(1)
        if n == 0 {
            windowBits = 16
            return .success
        }
        n = takeBits(3)
        if n != 0 {
            windowBits = 17 + Int(n)
            return .success
        }
        n = takeBits(3)
        if n == 1 {
            if large {
                if takeBits(1) == 1 { return .failure }
                largeWindow = true
                return .success
            }
            return .failure
        }
        if n != 0 {
            windowBits = 8 + Int(n)
            return .success
        }
        windowBits = 17
        return .success
    }

    private mutating func decodeVarLenUint8(_ value: inout Int) -> Code {
        if uint8Substate == .none {
            guard let bits = safeReadBits(1) else { return .needsMoreInput }
            if bits == 0 {
                value = 0
                return .success
            }
            uint8Substate = .short
        }
        if uint8Substate == .short {
            guard let bits = safeReadBits(3) else { return .needsMoreInput }
            if bits == 0 {
                value = 1
                uint8Substate = .none
                return .success
            }
            value = Int(bits)
            uint8Substate = .long
        }
        guard let bits = safeReadBits(value) else { return .needsMoreInput }
        value = (1 << value) + Int(bits)
        uint8Substate = .none
        return .success
    }

    private mutating func decodeMetaBlockLength() -> Code {
        while true {
            switch headerSubstate {
            case .none:
                guard let bits = safeReadBits(1) else { return .needsMoreInput }
                isLastMetablock = bits != 0
                metaBlockRemainingLength = 0
                isUncompressed = false
                isMetadata = false
                if !isLastMetablock {
                    headerSubstate = .nibbles
                    continue
                }
                headerSubstate = .empty
            case .empty:
                guard let bits = safeReadBits(1) else { return .needsMoreInput }
                if bits != 0 {
                    headerSubstate = .none
                    return .success
                }
                headerSubstate = .nibbles
            case .nibbles:
                guard let bits = safeReadBits(2) else { return .needsMoreInput }
                sizeNibbles = Int(bits) + 4
                loopCounter = 0
                if bits == 3 {
                    isMetadata = true
                    headerSubstate = .reserved
                    continue
                }
                headerSubstate = .size
            case .size:
                var i = loopCounter
                while i < sizeNibbles {
                    guard let bits = safeReadBits(4) else {
                        loopCounter = i
                        return .needsMoreInput
                    }
                    if i + 1 == sizeNibbles && sizeNibbles > 4 && bits == 0 { return .failure }
                    metaBlockRemainingLength |= Int(bits) << (i * 4)
                    i += 1
                }
                headerSubstate = .uncompressed
            case .uncompressed:
                if !isLastMetablock {
                    guard let bits = safeReadBits(1) else { return .needsMoreInput }
                    isUncompressed = bits != 0
                }
                metaBlockRemainingLength += 1
                headerSubstate = .none
                return .success
            case .reserved:
                guard let bits = safeReadBits(1) else { return .needsMoreInput }
                if bits != 0 { return .failure }
                headerSubstate = .bytes
            case .bytes:
                guard let bits = safeReadBits(2) else { return .needsMoreInput }
                if bits == 0 {
                    headerSubstate = .none
                    return .success
                }
                sizeNibbles = Int(bits)
                headerSubstate = .metadata
            case .metadata:
                var i = loopCounter
                while i < sizeNibbles {
                    guard let bits = safeReadBits(8) else {
                        loopCounter = i
                        return .needsMoreInput
                    }
                    if i + 1 == sizeNibbles && sizeNibbles > 1 && bits == 0 { return .failure }
                    metaBlockRemainingLength |= Int(bits) << (i * 8)
                    i += 1
                }
                metaBlockRemainingLength += 1
                headerSubstate = .none
                return .success
            }
        }
    }

    private mutating func readSimpleHuffmanSymbols(alphabetSizeMax: Int, alphabetSizeLimit: Int) -> Code {
        var maxBits = 0
        var x = alphabetSizeMax - 1
        while x != 0 {
            x >>= 1
            maxBits += 1
        }
        var i = subLoopCounter
        let numSymbols = symbol
        while i <= numSymbols {
            guard let v = safeReadBits(maxBits) else {
                subLoopCounter = i
                huffmanSubstate = .simpleRead
                return .needsMoreInput
            }
            if Int(v) >= alphabetSizeLimit { return .failure }
            symbolListsArray[i] = UInt16(v)
            i += 1
        }
        for i in 0..<numSymbols {
            for k in (i + 1)...numSymbols where symbolListsArray[i] == symbolListsArray[k] { return .failure }
        }
        return .success
    }

    private mutating func processSingleCodeLength(_ codeLength: Int) {
        repeatCount = 0
        if codeLength != 0 {
            symbolLists[nextSymbol[codeLength]] = UInt16(symbol)
            nextSymbol[codeLength] = symbol
            previousCodeLength = codeLength
            space &-= 32768 >> UInt32(codeLength)
            codeLengthHistogram[codeLength] &+= 1
        }
        symbol += 1
    }

    private mutating func processRepeatedCodeLength(_ codeLength: Int, repeatDelta initialDelta: Int, alphabetSize: Int) {
        var extraBits = 3
        var newLength = 0
        if codeLength == 16 {
            newLength = previousCodeLength
            extraBits = 2
        }
        if repeatCodeLength != newLength {
            repeatCount = 0
            repeatCodeLength = newLength
        }
        let oldRepeat = repeatCount
        if repeatCount > 0 {
            repeatCount -= 2
            repeatCount <<= extraBits
        }
        repeatCount += initialDelta + 3
        let repeatDelta = repeatCount - oldRepeat
        if symbol + repeatDelta > alphabetSize {
            symbol = alphabetSize
            space = 0xFFFFF
            return
        }
        if repeatCodeLength != 0 {
            let last = symbol + repeatDelta
            var next = nextSymbol[repeatCodeLength]
            repeat {
                symbolLists[next] = UInt16(symbol)
                next = symbol
                symbol += 1
            } while symbol != last
            nextSymbol[repeatCodeLength] = next
            space &-= UInt32(truncatingIfNeeded: repeatDelta << (15 - repeatCodeLength))
            codeLengthHistogram[repeatCodeLength] = UInt16(
                truncatingIfNeeded: Int(codeLengthHistogram[repeatCodeLength]) + repeatDelta)
        } else {
            symbol += repeatDelta
        }
    }

    private mutating func safeReadSymbolCodeLengths(alphabetSize: Int) -> Code {
        var getByte = false
        while symbol < alphabetSize && space > 0 {
            if getByte && !pullByte() { return .needsMoreInput }
            getByte = false
            let available = availableBits
            let bits = available != 0 ? UInt32(truncatingIfNeeded: bitsUnmasked) : 0
            let entry = codeLengthTable[Int(bits & Self.mask(Self.maxCodeLengthCodeLength))]
            if Int(entry.bits) > available {
                getByte = true
                continue
            }
            let codeLength = Int(entry.value)
            if codeLength < 16 {
                dropBits(Int(entry.bits))
                processSingleCodeLength(codeLength)
            } else {
                let extraBits = codeLength - 14
                let repeatDelta = Int((bits >> UInt32(entry.bits)) & Self.mask(extraBits))
                if available < Int(entry.bits) + extraBits {
                    getByte = true
                    continue
                }
                dropBits(Int(entry.bits) + extraBits)
                processRepeatedCodeLength(codeLength, repeatDelta: repeatDelta, alphabetSize: alphabetSize)
            }
        }
        return .success
    }

    private mutating func readCodeLengthCodeLengths() -> Code {
        var numCodes = repeatCount
        var space = self.space
        var i = subLoopCounter
        while i < Self.codeLengthCodes {
            let index = Self.codeLengthCodeOrder[i]
            var ix: Int
            if let bits = safeGetBits(4) {
                ix = Int(bits)
            } else {
                let available = availableBits
                ix = available != 0 ? Int(bitsUnmasked & 0xF) : 0
                if Self.codeLengthPrefixLength[ix] > available {
                    subLoopCounter = i
                    repeatCount = numCodes
                    self.space = space
                    huffmanSubstate = .complex
                    return .needsMoreInput
                }
            }
            let v = Self.codeLengthPrefixValue[ix]
            dropBits(Self.codeLengthPrefixLength[ix])
            codeLengthCodeLengths[index] = UInt8(v)
            if v != 0 {
                space = space &- (32 >> UInt32(v))
                numCodes += 1
                codeLengthHistogram[v] &+= 1
                if space &- 1 >= 32 { break }
            }
            i += 1
        }
        if !(numCodes == 1 || space == 0) { return .failure }
        return .success
    }

    /// Reads one prefix code into `table`, returning its size (`ReadHuffmanCode`).
    private mutating func readHuffmanCode(
        alphabetSizeMax: Int, alphabetSizeLimit: Int, table: UnsafeMutablePointer<HuffmanCode>, tableSize: inout Int
    ) -> Code {
        while true {
            switch huffmanSubstate {
            case .none:
                guard let kind = safeReadBits(2) else { return .needsMoreInput }
                subLoopCounter = Int(kind)
                if kind != 1 {
                    space = 32
                    repeatCount = 0
                    for i in 0...Self.maxCodeLengthCodeLength { codeLengthHistogram[i] = 0 }
                    for i in 0..<Self.codeLengthCodes { codeLengthCodeLengths[i] = 0 }
                    huffmanSubstate = .complex
                    continue
                }
                huffmanSubstate = .simpleSize
            case .simpleSize:
                guard let count = safeReadBits(2) else {
                    huffmanSubstate = .simpleSize
                    return .needsMoreInput
                }
                symbol = Int(count)
                subLoopCounter = 0
                huffmanSubstate = .simpleRead
            case .simpleRead:
                let result = readSimpleHuffmanSymbols(alphabetSizeMax: alphabetSizeMax, alphabetSizeLimit: alphabetSizeLimit)
                if result != .success { return result }
                huffmanSubstate = .simpleBuild
            case .simpleBuild:
                if symbol == 3 {
                    guard let bits = safeReadBits(1) else {
                        huffmanSubstate = .simpleBuild
                        return .needsMoreInput
                    }
                    symbol += Int(bits)
                }
                let values = (0..<4).map { symbolListsArray[$0] }
                tableSize = Self.buildSimpleHuffmanTable(
                    table, rootBits: Self.huffmanTableBits, values: values, numSymbols: symbol)
                huffmanSubstate = .none
                return .success
            case .complex:
                let result = readCodeLengthCodeLengths()
                if result != .success { return result }
                Self.buildCodeLengthsTable(codeLengthTable, codeLengths: codeLengthCodeLengths, count: codeLengthHistogram)
                for i in 0..<16 { codeLengthHistogram[i] = 0 }
                for i in 0...Self.maxCodeLength {
                    nextSymbol[i] = i - (Self.maxCodeLength + 1)
                    symbolLists[nextSymbol[i]] = 0xFFFF
                }
                symbol = 0
                previousCodeLength = 8
                repeatCount = 0
                repeatCodeLength = 0
                space = 32768
                huffmanSubstate = .lengthSymbols
            case .lengthSymbols:
                _ = warmup()
                let result = safeReadSymbolCodeLengths(alphabetSize: alphabetSizeLimit)
                if result != .success { return result }
                if space != 0 { return .failure }
                let lists = UnsafePointer(symbolLists)
                tableSize = codeLengthHistogram.withUnsafeMutableBufferPointer {
                    Self.buildHuffmanTable(
                        table, rootBits: Self.huffmanTableBits, symbolLists: lists,
                        count: $0.baseAddress!)
                }
                huffmanSubstate = .none
                return .success
            }
        }
    }

    private mutating func safeReadBlockLength(_ result: inout Int, tree: UnsafePointer<HuffmanCode>) -> Bool {
        let index: Int
        if !readBlockLengthSuffix {
            guard let symbol = safeReadSymbol(tree) else { return false }
            index = symbol
        } else {
            index = blockLengthIndex
        }
        let range = BrotliEncoderConstants.blockLengthPrefixRanges[index]
        guard let bits = safeReadBits(Int(range.bits)) else {
            blockLengthIndex = index
            readBlockLengthSuffix = true
            return false
        }
        result = Int(range.offset) + Int(bits)
        readBlockLengthSuffix = false
        return true
    }

    /// Inverse move-to-front over a context map (`InverseMoveToFrontTransform`). brotli only
    /// re-initializes the prefix it disturbed last time, which leaves the whole table identity.
    private static func inverseMoveToFront(_ v: inout [UInt8]) {
        // Index 0 is the slot before position 0 (`mtf_u8[-1]`).
        var mtf = [UInt8](repeating: 0, count: 257)
        for i in 0..<256 { mtf[1 + i] = UInt8(i) }
        for i in 0..<v.count {
            var index = Int(v[i])
            let value = mtf[1 + index]
            v[i] = value
            mtf[0] = value
            repeat {
                index -= 1
                mtf[1 + index + 1] = mtf[1 + index]
            } while index >= 0
        }
    }

    private mutating func decodeContextMap(size: Int, numTrees: inout Int, map: inout [UInt8]) -> Code {
        switch contextMapSubstate {
        case .none:
            let result = decodeVarLenUint8(&numTrees)
            if result != .success { return result }
            numTrees += 1
            contextIndex = 0
            map = [UInt8](repeating: 0, count: size)
            if numTrees <= 1 { return .success }
            contextMapSubstate = .readPrefix
            fallthrough
        case .readPrefix:
            guard let bits = safeGetBits(5) else { return .needsMoreInput }
            if bits & 1 != 0 {
                maxRunLengthPrefix = Int(bits >> 1) + 1
                dropBits(5)
            } else {
                maxRunLengthPrefix = 0
                dropBits(1)
            }
            contextMapSubstate = .huffman
            fallthrough
        case .huffman:
            let alphabetSize = numTrees + maxRunLengthPrefix
            var unused = 0
            let result = readHuffmanCode(
                alphabetSizeMax: alphabetSize, alphabetSizeLimit: alphabetSize, table: contextMapTable,
                tableSize: &unused)
            if result != .success { return result }
            contextMapCode = 0xFFFF
            contextMapSubstate = .decode
            fallthrough
        case .decode:
            var index = contextIndex
            var code = contextMapCode
            var skipPreamble = code != 0xFFFF
            while index < size || skipPreamble {
                if !skipPreamble {
                    guard let symbol = safeReadSymbol(contextMapTable) else {
                        contextMapCode = 0xFFFF
                        contextIndex = index
                        return .needsMoreInput
                    }
                    code = symbol
                    if code == 0 {
                        map[index] = 0
                        index += 1
                        continue
                    }
                    if code > maxRunLengthPrefix {
                        map[index] = UInt8(truncatingIfNeeded: code - maxRunLengthPrefix)
                        index += 1
                        continue
                    }
                } else {
                    skipPreamble = false
                }
                guard var reps = safeReadBits(code).map(Int.init) else {
                    contextMapCode = code
                    contextIndex = index
                    return .needsMoreInput
                }
                reps += 1 << code
                if index + reps > size { return .failure }
                repeat {
                    map[index] = 0
                    index += 1
                    reps -= 1
                } while reps != 0
            }
            fallthrough
        case .transform:
            guard let bits = safeReadBits(1) else {
                contextMapSubstate = .transform
                return .needsMoreInput
            }
            if bits != 0 { Self.inverseMoveToFront(&map) }
            contextMapSubstate = .none
            return .success
        }
    }

    private mutating func decodeBlockTypeAndLength(_ treeType: Int) -> Bool {
        let maxBlockType = numBlockTypes[treeType]
        if maxBlockType <= 1 { return false }
        let memento = saveReader()
        guard var blockType = safeReadSymbol(blockTypeTrees[treeType]) else { return false }
        var length = blockLength[treeType]
        let lengthRead = safeReadBlockLength(&length, tree: blockLengthTrees[treeType])
        blockLength[treeType] = length
        if !lengthRead {
            readBlockLengthSuffix = false
            restoreReader(memento)
            return false
        }
        let ring = treeType * 2
        if blockType == 1 {
            blockType = blockTypeRing[ring + 1] + 1
        } else if blockType == 0 {
            blockType = blockTypeRing[ring]
        } else {
            blockType -= 2
        }
        if blockType >= maxBlockType { blockType -= maxBlockType }
        blockTypeRing[ring] = blockTypeRing[ring + 1]
        blockTypeRing[ring + 1] = blockType
        return true
    }

    private mutating func detectTrivialLiteralBlockTypes() {
        for i in 0..<8 { trivialLiteralContexts[i] = 0 }
        for i in 0..<numBlockTypes[0] {
            let offset = i << 6
            let sample = contextMap[offset]
            var error: UInt8 = 0
            for j in 0..<64 { error |= contextMap[offset + j] ^ sample }
            if error == 0 { trivialLiteralContexts[i >> 5] |= 1 << UInt32(i & 31) }
        }
    }

    private mutating func prepareLiteralDecoding() {
        let blockType = blockTypeRing[1]
        contextMapSliceOffset = blockType << 6
        let trivial = trivialLiteralContexts[blockType >> 5]
        trivialLiteralContext = (trivial >> UInt32(blockType & 31)) & 1 != 0
        literalTree = Int(contextMap[contextMapSliceOffset])
        contextLookupOffset = Int(contextModes[blockType] & 3) << 9
    }

    private mutating func decodeLiteralBlockSwitch() -> Bool {
        guard decodeBlockTypeAndLength(0) else { return false }
        prepareLiteralDecoding()
        return true
    }

    private mutating func decodeCommandBlockSwitch() -> Bool {
        guard decodeBlockTypeAndLength(1) else { return false }
        commandTree = blockTypeRing[3]
        return true
    }

    private mutating func decodeDistanceBlockSwitch() -> Bool {
        guard decodeBlockTypeAndLength(2) else { return false }
        distanceContextMapSliceOffset = blockTypeRing[5] << 2
        distanceTreeIndex = Int(distanceContextMap[distanceContextMapSliceOffset + distanceContext])
        return true
    }

    // MARK: Ring buffer and output

    private mutating func unwrittenBytes(wrap: Bool) -> Int {
        let position = wrap && pos > ringBufferSize ? ringBufferSize : pos
        return rbRoundtrips * ringBufferSize + position - partialPosOut
    }

    private mutating func writeRingBuffer(
        _ availableOut: inout Int, _ nextOut: inout UnsafeMutablePointer<UInt8>, force: Bool
    ) -> Code {
        let toWrite = unwrittenBytes(wrap: true)
        let written = min(availableOut, toWrite)
        if metaBlockRemainingLength < 0 { return .failure }
        if written > 0, let ringBuffer {
            nextOut.update(from: ringBuffer + (partialPosOut & ringBufferMask), count: written)
            nextOut += written
        }
        availableOut -= written
        partialPosOut += written
        if written < toWrite {
            if ringBufferSize == 1 << windowBits || force { return .needsMoreOutput }
            return .success
        }
        if ringBufferSize == 1 << windowBits && pos >= ringBufferSize {
            pos -= ringBufferSize
            rbRoundtrips += 1
            shouldWrapRingBuffer = pos != 0
        }
        return .success
    }

    /// Writes what the ring buffer holds once `outputLimit` bytes are decoded and asks for more
    /// room, leaving the state where decoding stopped.
    private mutating func handOverAtOutputLimit(
        _ availableOut: inout Int, _ nextOut: inout UnsafeMutablePointer<UInt8>
    ) -> Code {
        writeRingBuffer(&availableOut, &nextOut, force: true) == .failure ? .failure : .needsMoreOutput
    }

    private mutating func wrapRingBuffer() {
        if shouldWrapRingBuffer, let ringBuffer {
            ringBuffer.update(from: ringBuffer + ringBufferSize, count: pos)
            shouldWrapRingBuffer = false
        }
    }

    private mutating func ensureRingBuffer() {
        if ringBufferSize == newRingBufferSize { return }
        let old = ringBuffer
        let fresh = UnsafeMutablePointer<UInt8>.allocate(capacity: newRingBufferSize + Self.ringBufferWriteAheadSlack)
        fresh.initialize(repeating: 0, count: newRingBufferSize + Self.ringBufferWriteAheadSlack)
        if let old {
            fresh.update(from: old, count: pos)
            old.deallocate()
        }
        ringBuffer = fresh
        ringBufferSize = newRingBufferSize
        ringBufferMask = newRingBufferSize - 1
    }

    private mutating func copyUncompressedBlock(_ availableOut: inout Int, _ nextOut: inout UnsafeMutablePointer<UInt8>) -> Code {
        ensureRingBuffer()
        while true {
            if !uncompressedWriting {
                var nbytes = remainingBytes
                if nbytes > metaBlockRemainingLength { nbytes = metaBlockRemainingLength }
                if pos + nbytes > ringBufferSize { nbytes = ringBufferSize - pos }
                copyBytes(to: ringBuffer! + pos, count: nbytes)
                pos += nbytes
                metaBlockRemainingLength -= nbytes
                if pos < 1 << windowBits {
                    return metaBlockRemainingLength == 0 ? .success : .needsMoreInput
                }
                uncompressedWriting = true
            }
            let result = writeRingBuffer(&availableOut, &nextOut, force: false)
            if result != .success { return result }
            if ringBufferSize == 1 << windowBits { maxDistance = maxBackwardDistance }
            uncompressedWriting = false
        }
    }

    private mutating func calculateRingBufferSize() {
        let windowSize = 1 << windowBits
        var newSize = windowSize
        var minSize = ringBufferSize != 0 ? ringBufferSize : 1024
        if ringBufferSize == windowSize { return }
        if isMetadata { return }
        var outputSize = ringBuffer == nil ? 0 : pos
        outputSize += metaBlockRemainingLength
        minSize = minSize < outputSize ? outputSize : minSize
        while newSize >> 1 >= minSize { newSize >>= 1 }
        newRingBufferSize = newSize
    }

    private mutating func readContextModes() -> Code {
        var i = loopCounter
        while i < numBlockTypes[0] {
            guard let bits = safeReadBits(2) else {
                loopCounter = i
                return .needsMoreInput
            }
            contextModes[i] = UInt8(bits)
            i += 1
        }
        return .success
    }

    private mutating func takeDistanceFromRing() {
        let offset = distanceCode - 3
        if distanceCode <= 3 {
            distanceContext = 1 >> distanceCode
            distanceCode = distanceRing[(distanceRingIndex - offset) & 3]
            distanceRingIndex -= distanceContext
        } else {
            var indexDelta = 3
            var base = distanceCode - 10
            if distanceCode < 10 {
                base = distanceCode - 4
            } else {
                indexDelta = 2
            }
            let delta = ((0x605142 >> (4 * base)) & 0xF) - 3
            distanceCode = distanceRing[(distanceRingIndex + indexDelta) & 3] + delta
            if distanceCode <= 0 { distanceCode = 0x7FFF_FFFF }
        }
    }

    private mutating func calculateDistanceLut() {
        let npostfix = distancePostfixBits
        let ndirect = numDirectDistanceCodes
        let limit = distanceGroup.alphabetSizeLimit
        distanceExtraBits = [UInt8](repeating: 0, count: max(limit, 16))
        distanceOffset = [UInt32](repeating: 0, count: max(limit, 16))
        let postfix = 1 << npostfix
        var bits = 1
        var half = 0
        var i = 16
        for j in 0..<ndirect {
            distanceExtraBits[i] = 0
            distanceOffset[i] = UInt32(j + 1)
            i += 1
        }
        while i < limit {
            let base = ndirect + ((((2 + half) << bits) - 4) << npostfix) + 1
            for j in 0..<postfix {
                distanceExtraBits[i] = UInt8(bits)
                distanceOffset[i] = UInt32(truncatingIfNeeded: base + j)
                i += 1
            }
            bits = bits + half
            half ^= 1
        }
    }

    private mutating func safeReadDistance() -> Bool {
        let memento = saveReader()
        guard let code = safeReadSymbol(distanceGroup.trees[distanceTreeIndex]) else { return false }
        blockLength[2] -= 1
        distanceContext = 0
        if code & ~0xF == 0 {
            distanceCode = code
            takeDistanceFromRing()
            return true
        }
        guard let bits = safeReadBitsAllowingZero(Int(distanceExtraBits[code])) else {
            blockLength[2] += 1
            restoreReader(memento)
            return false
        }
        distanceCode = Int(Int32(bitPattern: distanceOffset[code] &+ (bits << UInt32(distancePostfixBits))))
        return true
    }

    private mutating func safeReadCommand(_ insertLength: inout Int) -> Bool {
        let memento = saveReader()
        guard let commandCode = safeReadSymbol(commandGroup.trees[commandTree]) else { return false }
        let v = BrotliDecoderTables.commands[commandCode]
        distanceCode = Int(v.distanceCode)
        distanceContext = Int(v.context)
        distanceTreeIndex = Int(distanceContextMap[distanceContextMapSliceOffset + distanceContext])
        insertLength = Int(v.insertOffset)
        guard let insertExtra = safeReadBitsAllowingZero(Int(v.insertExtraBits)),
            let copyExtra = safeReadBitsAllowingZero(Int(v.copyExtraBits))
        else {
            restoreReader(memento)
            return false
        }
        copyLength = Int(copyExtra) + Int(v.copyOffset)
        blockLength[1] -= 1
        insertLength += Int(insertExtra)
        return true
    }

    // MARK: Commands (`ProcessCommandsInternal`, safe variant)

    private enum CommandStep { case begin, inner, postDecodeLiterals, postWrapCopy }

    private mutating func processCommands() -> Code {
        var position = pos
        var i = loopCounter
        var result = Code.success
        let ring = ringBuffer!
        // The ring position at which `outputLimit` bytes have been decoded.
        let limitPosition = outputLimit == .max ? Int.max : outputLimit - rbRoundtrips * ringBufferSize
        var step: CommandStep
        switch state {
        case .commandBegin: step = .begin
        case .commandInner: step = .inner
        case .commandPostDecodeLiterals: step = .postDecodeLiterals
        case .commandPostWrapCopy: step = .postWrapCopy
        default: return .failure
        }
        // The reader lives in `cursor` for the whole call. A step with enough input left reads
        // through it unchecked; any other step hands it back to the state, runs the checked
        // reader and takes it again.
        var cursor = loadCursor()
        defer { storeCursor(cursor) }
        let commandTable = BrotliDecoderTables.commands
        let commandTrees = commandGroup.trees
        let literalTrees = literalGroup.trees
        let distanceTrees = distanceGroup.trees
        let literalContextMap = contextMap
        let distanceMap = distanceContextMap
        let distanceBits = distanceExtraBits
        let distanceBase = distanceOffset
        let ringSize = ringBufferSize
        commands: while true {
            switch step {
            case .begin:
                state = .commandBegin
                if position >= limitPosition {
                    result = .needsMoreOutput
                    break commands
                }
                if blockLength[1] == 0 {
                    storeCursor(cursor)
                    let switched = decodeCommandBlockSwitch()
                    cursor = loadCursor()
                    guard switched else {
                        result = .needsMoreInput
                        break commands
                    }
                    continue commands
                }
                if cursor.hasSlack {
                    cursor.fill()
                    let v = commandTable[cursor.symbol(commandTrees[commandTree])]
                    distanceCode = Int(v.distanceCode)
                    distanceContext = Int(v.context)
                    distanceTreeIndex = Int(distanceMap[distanceContextMapSliceOffset + distanceContext])
                    cursor.fill()
                    let insertExtra = cursor.bits(Int(v.insertExtraBits))
                    let copyExtra = cursor.bits(Int(v.copyExtraBits))
                    copyLength = Int(copyExtra) + Int(v.copyOffset)
                    blockLength[1] -= 1
                    i = Int(v.insertOffset) + Int(insertExtra)
                } else {
                    storeCursor(cursor)
                    let read = safeReadCommand(&i)
                    cursor = loadCursor()
                    guard read else {
                        result = .needsMoreInput
                        break commands
                    }
                }
                if i == 0 {
                    step = .postDecodeLiterals
                    continue commands
                }
                metaBlockRemainingLength -= i
                step = .inner
            case .inner:
                state = .commandInner
                if trivialLiteralContext {
                    repeat {
                        if blockLength[0] == 0 {
                            storeCursor(cursor)
                            let switched = decodeLiteralBlockSwitch()
                            cursor = loadCursor()
                            guard switched else {
                                result = .needsMoreInput
                                break commands
                            }
                            if !trivialLiteralContext { continue commands }
                        }
                        // As many literals as the command, the block and the ring buffer allow,
                        // while the input keeps its slack.
                        let run = min(i, blockLength[0], ringSize - position)
                        if run > 0 && cursor.hasSlack {
                            let tree = UnsafePointer(literalTrees[literalTree])
                            var done = 0
                            repeat {
                                cursor.fillIfLow()
                                ring[position + done] = UInt8(truncatingIfNeeded: cursor.symbol(tree))
                                done += 1
                            } while done < run && cursor.hasSlack
                            position += done
                            blockLength[0] -= done
                            i -= done
                            if position == ringSize {
                                state = .commandInnerWrite
                                break commands
                            }
                            continue
                        }
                        storeCursor(cursor)
                        let symbol = safeReadSymbol(literalTrees[literalTree])
                        cursor = loadCursor()
                        guard let literal = symbol else {
                            result = .needsMoreInput
                            break commands
                        }
                        ring[position] = UInt8(truncatingIfNeeded: literal)
                        blockLength[0] -= 1
                        position += 1
                        if position == ringBufferSize {
                            state = .commandInnerWrite
                            i -= 1
                            break commands
                        }
                        i -= 1
                    } while i != 0
                } else {
                    var p1 = ring[(position - 1) & ringBufferMask]
                    var p2 = ring[(position - 2) & ringBufferMask]
                    let lut = BrotliDecoderTables.contextLookup
                    repeat {
                        if blockLength[0] == 0 {
                            storeCursor(cursor)
                            let switched = decodeLiteralBlockSwitch()
                            cursor = loadCursor()
                            guard switched else {
                                result = .needsMoreInput
                                break commands
                            }
                            if trivialLiteralContext { continue commands }
                        }
                        let run = min(i, blockLength[0], ringSize - position)
                        if run > 0 && cursor.hasSlack {
                            let lookup = contextLookupOffset
                            let slice = contextMapSliceOffset
                            var done = 0
                            repeat {
                                let context = Int(lut[lookup + Int(p1)] | lut[lookup + 256 + Int(p2)])
                                let tree = UnsafePointer(literalTrees[Int(literalContextMap[slice + context])])
                                cursor.fillIfLow()
                                p2 = p1
                                p1 = UInt8(truncatingIfNeeded: cursor.symbol(tree))
                                ring[position + done] = p1
                                done += 1
                            } while done < run && cursor.hasSlack
                            position += done
                            blockLength[0] -= done
                            i -= done
                            if position == ringSize {
                                state = .commandInnerWrite
                                break commands
                            }
                            continue
                        }
                        let context = Int(lut[contextLookupOffset + Int(p1)] | lut[contextLookupOffset + 256 + Int(p2)])
                        let tree = literalTrees[Int(literalContextMap[contextMapSliceOffset + context])]
                        p2 = p1
                        storeCursor(cursor)
                        let symbol = safeReadSymbol(tree)
                        cursor = loadCursor()
                        guard let literal = symbol else {
                            result = .needsMoreInput
                            break commands
                        }
                        p1 = UInt8(truncatingIfNeeded: literal)
                        ring[position] = p1
                        blockLength[0] -= 1
                        position += 1
                        if position == ringBufferSize {
                            state = .commandInnerWrite
                            i -= 1
                            break commands
                        }
                        i -= 1
                    } while i != 0
                }
                if metaBlockRemainingLength <= 0 {
                    state = .metablockDone
                    break commands
                }
                step = .postDecodeLiterals
            case .postDecodeLiterals:
                state = .commandPostDecodeLiterals
                if distanceCode >= 0 {
                    distanceContext = distanceCode != 0 ? 0 : 1
                    distanceRingIndex -= 1
                    distanceCode = distanceRing[distanceRingIndex & 3]
                } else {
                    if blockLength[2] == 0 {
                        storeCursor(cursor)
                        let switched = decodeDistanceBlockSwitch()
                        cursor = loadCursor()
                        guard switched else {
                            result = .needsMoreInput
                            break commands
                        }
                    }
                    var unchecked = cursor.hasSlack
                    if unchecked {
                        let before = cursor
                        cursor.fill()
                        let code = cursor.symbol(distanceTrees[distanceTreeIndex])
                        let extraBits = code & ~0xF == 0 ? 0 : Int(distanceBits[code])
                        if extraBits > 32 {
                            // More extra bits than one unchecked read holds: the checked reader
                            // takes the whole distance.
                            cursor = before
                            unchecked = false
                        } else {
                            blockLength[2] -= 1
                            distanceContext = 0
                            if code & ~0xF == 0 {
                                distanceCode = code
                                takeDistanceFromRing()
                            } else {
                                cursor.fill()
                                let bits = cursor.bits(extraBits)
                                distanceCode = Int(Int32(bitPattern: distanceBase[code] &+ (bits << UInt32(distancePostfixBits))))
                            }
                        }
                    }
                    if !unchecked {
                        storeCursor(cursor)
                        let read = safeReadDistance()
                        cursor = loadCursor()
                        guard read else {
                            result = .needsMoreInput
                            break commands
                        }
                    }
                }
                if maxDistance != maxBackwardDistance {
                    maxDistance = position < maxBackwardDistance ? position : maxBackwardDistance
                }
                i = copyLength
                if distanceCode > maxDistance {
                    if distanceCode > Self.maxAllowedDistance {
                        pos = position
                        loopCounter = i
                        return .failure
                    }
                    guard i >= 4 && i <= 24 else {
                        pos = position
                        loopCounter = i
                        return .failure
                    }
                    let address = distanceCode - maxDistance - 1
                    let shift = BrotliStaticDictionarySearch.sizeBitsByLength[i]
                    let wordIndex = address & ((1 << shift) - 1)
                    let transformIndex = address >> shift
                    distanceRingIndex += distanceContext
                    let offset = BrotliStaticDictionarySearch.offsetsByLength[i] + wordIndex * i
                    guard transformIndex < 121 else {
                        pos = position
                        loopCounter = i
                        return .failure
                    }
                    // The transformed word goes straight into the ring buffer, whose slack past
                    // `ringBufferSize` holds the longest prefix, word and suffix.
                    let wordLength = i
                    let target = ring + position
                    let length = BrotliDictionaryData.bytes.withUnsafeBufferPointer { dictionary in
                        BrotliTransforms.all[transformIndex].write(
                            dictionary.baseAddress! + offset, count: wordLength, to: target)
                    }
                    position += length
                    metaBlockRemainingLength -= length
                    if position >= ringBufferSize {
                        state = .commandPostWrite1
                        break commands
                    }
                } else {
                    let srcStart = (position - distanceCode) & ringBufferMask
                    let dstEnd = position + i
                    let srcEnd = srcStart + i
                    distanceRing[distanceRingIndex & 3] = distanceCode
                    distanceRingIndex += 1
                    metaBlockRemainingLength -= i
                    if (srcEnd > position && dstEnd > srcStart) || dstEnd >= ringBufferSize || srcEnd >= ringBufferSize {
                        step = .postWrapCopy
                        continue commands
                    }
                    // Neither range reaches the end of the ring and they do not overlap, so short
                    // copies move whole 16-byte pieces: what they write past the copy lies
                    // within 16 bytes ahead of the new position, which no distance can reach,
                    // and inside the slack past `ringBufferSize`.
                    let destination = UnsafeMutableRawPointer(ring + position)
                    let source = UnsafeRawPointer(ring + srcStart)
                    if i <= 32 {
                        destination.storeBytes(of: source.loadUnaligned(as: SIMD16<UInt8>.self), as: SIMD16<UInt8>.self)
                        if i > 16 {
                            (destination + 16).storeBytes(
                                of: (source + 16).loadUnaligned(as: SIMD16<UInt8>.self), as: SIMD16<UInt8>.self)
                        }
                    } else {
                        destination.copyMemory(from: source, byteCount: i)
                    }
                    position += i
                }
                if metaBlockRemainingLength <= 0 {
                    state = .metablockDone
                    break commands
                }
                step = .begin
            case .postWrapCopy:
                var wrapGuard = ringBufferSize - position
                let distance = distanceCode
                let mask = ringBufferMask
                if distance <= position && position + i < ringBufferSize {
                    // Source and destination overlap without either reaching the end of the ring:
                    // the output repeats its last `distance` bytes, so each pass copies the
                    // bytes already written and doubles what the next pass can take.
                    let source = ring + (position - distance)
                    var written = 0
                    var period = distance
                    while written < i {
                        let count = min(period, i - written)
                        (ring + position + written).update(from: source, count: count)
                        written += count
                        period += count
                    }
                    position += i
                    i = 0
                }
                i -= 1
                while i >= 0 {
                    ring[position] = ring[(position - distance) & mask]
                    position += 1
                    wrapGuard -= 1
                    if wrapGuard == 0 {
                        state = .commandPostWrite2
                        break commands
                    }
                    i -= 1
                }
                if metaBlockRemainingLength <= 0 {
                    state = .metablockDone
                    break commands
                }
                step = .begin
            }
        }
        pos = position
        loopCounter = i
        return result
    }

    // MARK: Stream driver (`BrotliDecoderDecompressStream`)

    private mutating func cleanupAfterMetablock() {
        contextModes = []
        contextMap = []
        distanceContextMap = []
        freeTreeGroups()
    }

    private mutating func metablockBegin() {
        metaBlockRemainingLength = 0
        blockLength = SIMD4<Int>(1 << 24, 1 << 24, 1 << 24, 0)
        numBlockTypes = [1, 1, 1]
        blockTypeRing = [1, 0, 1, 0, 1, 0]
        contextMapSliceOffset = 0
        literalTree = 0
        distanceContextMapSliceOffset = 0
        distanceTreeIndex = 0
        contextLookupOffset = 0
    }

    /// A tree group with room for `count` trees. Any group it replaces must already have been freed.
    private func makeTreeGroup(alphabetSizeMax: Int, alphabetSizeLimit: Int, count: Int) -> TreeGroup {
        var group = TreeGroup()
        let maxTableSize = alphabetSizeLimit + 376
        group.codes = allocateCodes(max(1, count * maxTableSize))
        group.alphabetSizeMax = alphabetSizeMax
        group.alphabetSizeLimit = alphabetSizeLimit
        group.count = count
        return group
    }

    private mutating func decodeTreeGroup(_ group: inout TreeGroup) -> Code {
        if !treeGroupLooping {
            nextTree = group.codes
            treeIndex = 0
            treeGroupLooping = true
        }
        while treeIndex < group.count {
            var tableSize = 0
            let result = readHuffmanCode(
                alphabetSizeMax: group.alphabetSizeMax, alphabetSizeLimit: group.alphabetSizeLimit, table: nextTree!,
                tableSize: &tableSize)
            if result != .success { return result }
            group.trees.append(nextTree!)
            nextTree! += tableSize
            treeIndex += 1
        }
        treeGroupLooping = false
        return .success
    }

    /// The large-window distance alphabet limit (`BrotliCalculateDistanceCodeLimit`).
    private static func distanceCodeLimit(maxDistance: Int, npostfix: Int, ndirect: Int) -> Int {
        if maxDistance <= ndirect { return maxDistance + 16 }
        var offset = maxDistance + 1 - ndirect - 1
        var ndistbits = 0
        let postfix = (1 << npostfix) - 1
        offset = (offset >> npostfix) + 4
        var tmp = offset / 2
        while tmp != 0 {
            ndistbits += 1
            tmp >>= 1
        }
        ndistbits -= 1
        let half = (offset >> ndistbits) & 1
        var group = ((ndistbits - 1) << 1) | half
        if group == 0 { return ndirect + 16 }
        group -= 1
        return ((group << npostfix) | postfix) + ndirect + 16 + 1
    }

    /// One `BrotliDecoderDecompressStream` call.
    mutating func decompressStream(
        availableIn: inout Int, nextIn: inout UnsafePointer<UInt8>, availableOut: inout Int,
        nextOut: inout UnsafeMutablePointer<UInt8>
    ) -> Result {
        if failed { return .error }
        var result = Code.success
        if parkedLength == 0 {
            readerAvailable = availableIn
            readerNext = nextIn
        } else {
            result = .needsMoreInput
            readerNext = UnsafePointer(parked)
        }
        while true {
            if result != .success {
                if result == .needsMoreInput {
                    if ringBuffer != nil {
                        let intermediate = writeRingBuffer(&availableOut, &nextOut, force: true)
                        if intermediate == .failure {
                            result = intermediate
                            break
                        }
                    }
                    if parkedLength != 0 {
                        if readerAvailable == 0 {
                            parkedLength = 0
                            result = .success
                            readerAvailable = availableIn
                            readerNext = nextIn
                            continue
                        } else if availableIn != 0 {
                            result = .success
                            parked[parkedLength] = nextIn.pointee
                            parkedLength += 1
                            readerAvailable = parkedLength
                            nextIn += 1
                            availableIn -= 1
                            continue
                        }
                        break
                    } else {
                        nextIn = readerNext
                        availableIn = readerAvailable
                        while availableIn != 0 {
                            parked[parkedLength] = nextIn.pointee
                            parkedLength += 1
                            nextIn += 1
                            availableIn -= 1
                        }
                        break
                    }
                }
                if parkedLength != 0 {
                    parkedLength = 0
                } else {
                    unload()
                    availableIn = readerAvailable
                    nextIn = readerNext
                }
                break
            }
            switch state {
            case .uninited:
                if !warmup() {
                    result = .needsMoreInput
                    break
                }
                result = decodeWindowBits()
                if result != .success { break }
                state = largeWindow ? .largeWindowBits : .initialize
            case .largeWindowBits:
                guard let bits = safeReadBits(6) else {
                    result = .needsMoreInput
                    break
                }
                windowBits = Int(bits)
                if windowBits < 10 || windowBits > 30 {
                    result = .failure
                    break
                }
                state = .initialize
            case .initialize:
                maxBackwardDistance = (1 << windowBits) - 16
                blockTypeTrees = (0..<3).map { _ in allocateCodes(632) }
                blockLengthTrees = (0..<3).map { _ in allocateCodes(396) }
                for p in blockTypeTrees + blockLengthTrees { allocations.append(UnsafeMutableRawPointer(p)) }
                state = .metablockBegin
            case .metablockBegin:
                if ringBuffer != nil, rbRoundtrips * ringBufferSize + pos >= outputLimit {
                    result = handOverAtOutputLimit(&availableOut, &nextOut)
                    break
                }
                metablockBegin()
                state = .metablockHeader
            case .metablockHeader:
                result = decodeMetaBlockLength()
                if result != .success { break }
                if isMetadata || isUncompressed {
                    if !jumpToByteBoundary() {
                        result = .failure
                        break
                    }
                }
                if isMetadata {
                    state = .metadata
                    break
                }
                if metaBlockRemainingLength == 0 {
                    state = .metablockDone
                    break
                }
                calculateRingBufferSize()
                if isUncompressed {
                    state = .uncompressed
                    break
                }
                state = .beforeCompressedMetablockHeader
            case .beforeCompressedMetablockHeader:
                loopCounter = 0
                subLoopCounter = 0
                huffmanSubstate = .none
                treeGroupLooping = false
                contextMapSubstate = .none
                state = .huffmanCode0
            case .huffmanCode0:
                if loopCounter >= 3 {
                    state = .metablockHeader2
                    break
                }
                var count = numBlockTypes[loopCounter]
                result = decodeVarLenUint8(&count)
                numBlockTypes[loopCounter] = count
                if result != .success { break }
                numBlockTypes[loopCounter] += 1
                if numBlockTypes[loopCounter] < 2 {
                    loopCounter += 1
                    break
                }
                state = .huffmanCode1
            case .huffmanCode1:
                let alphabetSize = numBlockTypes[loopCounter] + 2
                var unused = 0
                result = readHuffmanCode(
                    alphabetSizeMax: alphabetSize, alphabetSizeLimit: alphabetSize,
                    table: blockTypeTrees[loopCounter], tableSize: &unused)
                if result != .success { break }
                state = .huffmanCode2
            case .huffmanCode2:
                var unused = 0
                result = readHuffmanCode(
                    alphabetSizeMax: 26, alphabetSizeLimit: 26, table: blockLengthTrees[loopCounter], tableSize: &unused)
                if result != .success { break }
                state = .huffmanCode3
            case .huffmanCode3:
                var length = blockLength[loopCounter]
                let lengthRead = safeReadBlockLength(&length, tree: blockLengthTrees[loopCounter])
                blockLength[loopCounter] = length
                guard lengthRead else {
                    result = .needsMoreInput
                    break
                }
                loopCounter += 1
                state = .huffmanCode0
            case .uncompressed:
                result = copyUncompressedBlock(&availableOut, &nextOut)
                if result != .success { break }
                state = .metablockDone
            case .metadata:
                while metaBlockRemainingLength > 0 {
                    guard safeReadBits(8) != nil else {
                        result = .needsMoreInput
                        break
                    }
                    metaBlockRemainingLength -= 1
                }
                if result == .success { state = .metablockDone }
            case .metablockHeader2:
                guard let bits = safeReadBits(6) else {
                    result = .needsMoreInput
                    break
                }
                distancePostfixBits = Int(bits & 3)
                numDirectDistanceCodes = Int(bits >> 2) << distancePostfixBits
                contextModes = [UInt8](repeating: 0, count: numBlockTypes[0])
                loopCounter = 0
                state = .contextModes
            case .contextModes:
                result = readContextModes()
                if result != .success { break }
                state = .contextMap1
            case .contextMap1:
                // The map is moved out for the call and back in: the call may suspend half-way.
                var treeCount = numLiteralTrees
                var map = contextMap
                contextMap = []
                result = decodeContextMap(size: numBlockTypes[0] << 6, numTrees: &treeCount, map: &map)
                numLiteralTrees = treeCount
                contextMap = map
                if result != .success { break }
                detectTrivialLiteralBlockTypes()
                state = .contextMap2
            case .contextMap2:
                let npostfix = distancePostfixBits
                let ndirect = numDirectDistanceCodes
                var alphabetSizeMax = 16 + ndirect + (24 << (npostfix + 1))
                var alphabetSizeLimit = alphabetSizeMax
                if largeWindow {
                    alphabetSizeMax = 16 + ndirect + (62 << (npostfix + 1))
                    alphabetSizeLimit = Self.distanceCodeLimit(
                        maxDistance: Self.maxAllowedDistance, npostfix: npostfix, ndirect: ndirect)
                }
                var treeCount = numDistanceTrees
                var map = distanceContextMap
                distanceContextMap = []
                result = decodeContextMap(size: numBlockTypes[2] << 2, numTrees: &treeCount, map: &map)
                numDistanceTrees = treeCount
                distanceContextMap = map
                if result != .success { break }
                literalGroup = makeTreeGroup(alphabetSizeMax: 256, alphabetSizeLimit: 256, count: numLiteralTrees)
                commandGroup = makeTreeGroup(alphabetSizeMax: 704, alphabetSizeLimit: 704, count: numBlockTypes[1])
                distanceGroup = makeTreeGroup(
                    alphabetSizeMax: alphabetSizeMax, alphabetSizeLimit: alphabetSizeLimit, count: numDistanceTrees)
                loopCounter = 0
                state = .treeGroup
            case .treeGroup:
                // The group is moved out for the call and back in: the call may suspend half-way.
                switch loopCounter {
                case 0:
                    var group = literalGroup
                    literalGroup = TreeGroup()
                    result = decodeTreeGroup(&group)
                    literalGroup = group
                case 1:
                    var group = commandGroup
                    commandGroup = TreeGroup()
                    result = decodeTreeGroup(&group)
                    commandGroup = group
                default:
                    var group = distanceGroup
                    distanceGroup = TreeGroup()
                    result = decodeTreeGroup(&group)
                    distanceGroup = group
                }
                if result != .success { break }
                loopCounter += 1
                if loopCounter < 3 { break }
                state = .beforeCompressedMetablockBody
            case .beforeCompressedMetablockBody:
                prepareLiteralDecoding()
                distanceContextMapSliceOffset = 0
                commandTree = 0
                ensureRingBuffer()
                calculateDistanceLut()
                state = .commandBegin
            case .commandBegin, .commandInner, .commandPostDecodeLiterals, .commandPostWrapCopy:
                result = processCommands()
                if result == .needsMoreOutput { result = handOverAtOutputLimit(&availableOut, &nextOut) }
            case .commandInnerWrite, .commandPostWrite1, .commandPostWrite2:
                result = writeRingBuffer(&availableOut, &nextOut, force: false)
                if result != .success { break }
                wrapRingBuffer()
                if ringBufferSize == 1 << windowBits { maxDistance = maxBackwardDistance }
                if state == .commandPostWrite1 {
                    state = metaBlockRemainingLength == 0 ? .metablockDone : .commandBegin
                } else if state == .commandPostWrite2 {
                    state = .commandPostWrapCopy
                } else if loopCounter == 0 {
                    state = metaBlockRemainingLength == 0 ? .metablockDone : .commandPostDecodeLiterals
                } else {
                    state = .commandInner
                }
            case .metablockDone:
                if metaBlockRemainingLength < 0 {
                    result = .failure
                    break
                }
                cleanupAfterMetablock()
                if !isLastMetablock {
                    state = .metablockBegin
                    break
                }
                if !jumpToByteBoundary() {
                    result = .failure
                    break
                }
                if parkedLength == 0 {
                    unload()
                    availableIn = readerAvailable
                    nextIn = readerNext
                }
                state = .done
                fallthrough
            case .done:
                if ringBuffer != nil {
                    result = writeRingBuffer(&availableOut, &nextOut, force: true)
                    if result != .success { break }
                }
                return finish(result)
            }
        }
        return finish(result)
    }

    private mutating func finish(_ code: Code) -> Result {
        switch code {
        case .success: return .success
        case .needsMoreInput: return .needsMoreInput
        case .needsMoreOutput: return .needsMoreOutput
        case .failure:
            failed = true
            return .error
        }
    }
}

/// Owns one brotli decoder state for a stream's lifetime.
final class BrotliStreamDecoder {
    typealias Result = BrotliDecoderState.Result

    private var state: BrotliDecoderState

    /// `largeWindow` is `BROTLI_DECODER_PARAM_LARGE_WINDOW`: libcompression sets it for streams but
    /// not for `BrotliDecoderDecompress`, which leaves the decoder at its defaults.
    ///
    /// With an `outputLimit` the decoder stops at the first command or meta-block boundary at or
    /// after that many decoded bytes and reports `needsMoreOutput`, however much room it has.
    init(largeWindow: Bool = true, outputLimit: Int = .max) {
        state = BrotliDecoderState(largeWindow: largeWindow, outputLimit: outputLimit)
    }

    deinit {
        state.deallocate()
    }

    /// One `BrotliDecoderDecompressStream` call.
    func decompressStream(
        availableIn: inout Int, nextIn: inout UnsafePointer<UInt8>, availableOut: inout Int,
        nextOut: inout UnsafeMutablePointer<UInt8>
    ) -> Result {
        // One access to the state for the whole call; every field the decoder touches is then
        // reached without a per-access exclusivity check.
        state.decompressStream(availableIn: &availableIn, nextIn: &nextIn, availableOut: &availableOut, nextOut: &nextOut)
    }

    /// `BrotliDecoderDecompress`: one `BrotliDecoderDecompressStream` call over the whole input with
    /// default parameters. Returns the decoded size on success and 0 otherwise, including when the
    /// output does not fit in `capacity` (the partial output is then left in `destination`).
    static func decompress(
        _ source: UnsafePointer<UInt8>, count: Int, into destination: UnsafeMutablePointer<UInt8>, capacity: Int
    ) -> Int {
        let decoder = BrotliStreamDecoder(largeWindow: false)
        var availableIn = count
        var nextIn = source
        var availableOut = capacity
        var nextOut = destination
        let result = decoder.decompressStream(
            availableIn: &availableIn, nextIn: &nextIn, availableOut: &availableOut, nextOut: &nextOut)
        return result == .success ? capacity - availableOut : 0
    }

    /// Decodes the first `count` bytes of a stream, or all of it when it is shorter, with default
    /// parameters.
    ///
    /// Returns the whole output when the stream ends within `count` bytes, and the first `count`
    /// bytes when the decoder produced them before it stopped for more room or more input. The
    /// decoder stops at the first command or meta-block boundary at or after `count` decoded
    /// bytes; the rest of the stream is not decoded, and the cost does not grow with the length
    /// of the stream or with its window. Input that ends before `count` bytes are decoded is
    /// `truncated`; damaged data is `invalid`.
    static func decodeLeadingBytes(
        _ source: UnsafeBufferPointer<UInt8>, count: Int
    ) throws(CompressionCodecError) -> [UInt8] {
        guard let sourceBase = source.baseAddress, !source.isEmpty else { throw .truncated }
        var result = Result.success
        var filled = false
        let output = [UInt8](unsafeUninitializedCapacity: count) { destination, written in
            written = 0
            // The decoder needs a valid output pointer even when no byte is wanted.
            var spare: UInt8 = 0
            withUnsafeMutablePointer(to: &spare) { spare in
                let decoder = BrotliStreamDecoder(largeWindow: false, outputLimit: count)
                var availableIn = source.count
                var nextIn = sourceBase
                var availableOut = count
                var nextOut = destination.baseAddress ?? spare
                result = decoder.decompressStream(
                    availableIn: &availableIn, nextIn: &nextIn, availableOut: &availableOut, nextOut: &nextOut)
                filled = availableOut == 0
                if result != .error { written = count - availableOut }
            }
        }
        switch result {
        case .success: return output
        case .error: throw .invalid
        // A decoder that stops for room, or for input after filling the room, has written the
        // stream's first `count` bytes.
        case .needsMoreOutput, .needsMoreInput:
            if filled { return output }
            throw result == .needsMoreInput ? .truncated : .invalid
        }
    }
}
