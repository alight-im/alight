enum KCompressionLZFSE {
    private struct DecodeFailure: Error, CustomStringConvertible {
        let stage: String
        let underlying: String?

        var description: String {
            if let underlying { return "\(stage): \(underlying)" }
            return stage
        }
    }

    private static let literalStateCount = 1_024
    private static let lengthStateCount = 64
    private static let distanceStateCount = 256

    private static let literalLengthExtraBits: [UInt8] = [UInt8](repeating: 0, count: 16) + [2, 3, 5, 8]
    private static let literalLengthBaseValues: [Int32] = Array(0...15).map(Int32.init) + [16, 20, 28, 60]
    private static let matchLengthExtraBits: [UInt8] = [UInt8](repeating: 0, count: 16) + [3, 5, 8, 11]
    private static let matchLengthBaseValues: [Int32] = Array(0...15).map(Int32.init) + [16, 24, 56, 312]
    private static let distanceExtraBits: [UInt8] = (0..<64).map { index in
        index < 4 ? 0 : UInt8((index - 4) / 4 + 1)
    }
    private static let distanceBaseValues: [Int32] = [
        0, 1, 2, 3, 4, 6, 8, 10, 12, 16, 20, 24, 28, 36, 44, 52,
        60, 76, 92, 108, 124, 156, 188, 220, 252, 316, 380, 444, 508, 636, 764, 892,
        1_020, 1_276, 1_532, 1_788, 2_044, 2_556, 3_068, 3_580, 4_092, 5_116, 6_140, 7_164,
        8_188, 10_236, 12_284, 14_332, 16_380, 20_476, 24_572, 28_668, 32_764, 40_956,
        49_148, 57_340, 65_532, 81_916, 98_300, 114_684, 131_068, 163_836, 196_604, 229_372,
    ]

    private static let frequencyBitCounts: [UInt8] = [
        2, 3, 2, 5, 2, 3, 2, 8, 2, 3, 2, 5, 2, 3, 2, 14,
        2, 3, 2, 5, 2, 3, 2, 8, 2, 3, 2, 5, 2, 3, 2, 14,
    ]
    private static let frequencyValues: [Int16] = [
        0, 2, 1, 4, 0, 3, 1, -1, 0, 2, 1, 5, 0, 3, 1, -1,
        0, 2, 1, 6, 0, 3, 1, -1, 0, 2, 1, 7, 0, 3, 1, -1,
    ]

    static func encodeStored(_ source: [UInt8]) throws -> [UInt8] {
        guard let size = UInt32(exactly: source.count) else { throw CompressionCodecError.invalid }
        var result: [UInt8] = [0x62, 0x76, 0x78, 0x2D]
        appendUInt32(size, to: &result)
        result.append(contentsOf: source)
        result.append(contentsOf: [0x62, 0x76, 0x78, 0x24])
        return result
    }

    static func decode(_ source: ArraySlice<UInt8>, outputCapacity: Int? = nil) throws -> [UInt8] {
        let bytes = Array(source)
        let capacity = outputCapacity ?? (1 << 30)
        guard 0 <= capacity, capacity <= 1 << 30 else { throw CompressionCodecError.invalid }

        var output: [UInt8] = []
        output.reserveCapacity(min(capacity, bytes.count * 2))
        var offset = 0

        while offset < bytes.count {
            if output.count >= capacity { return Array(output.prefix(capacity)) }
            guard bytes.count - offset >= 4 else { throw CompressionCodecError.truncated }
            let magic = bytes[offset..<(offset + 4)]

            if magic.elementsEqual([0x62, 0x76, 0x78, 0x24]) { return output }

            if magic.elementsEqual([0x62, 0x76, 0x78, 0x2D]) {
                guard bytes.count - offset >= 8 else { throw CompressionCodecError.truncated }
                let size = readUInt32(bytes, at: offset + 4)
                guard let rawSize = Int(exactly: size), rawSize <= bytes.count - offset - 8 else {
                    throw CompressionCodecError.truncated
                }
                offset += 8
                let writable = min(rawSize, capacity - output.count)
                output.append(contentsOf: bytes[offset..<(offset + writable)])
                if writable < rawSize { return output }
                offset += rawSize
                continue
            }

            if magic.elementsEqual([0x62, 0x76, 0x78, 0x6E]) {
                guard bytes.count - offset >= 12 else { throw CompressionCodecError.truncated }
                guard let rawSize = Int(exactly: readUInt32(bytes, at: offset + 4)),
                    let payloadSize = Int(exactly: readUInt32(bytes, at: offset + 8)),
                    rawSize <= 1 << 30
                else { throw CompressionCodecError.invalid }
                offset += 12
                guard payloadSize <= bytes.count - offset else { throw CompressionCodecError.truncated }
                let end = offset + payloadSize
                let decoded = try KCompressionLZVN.decode(
                    bytes[offset..<end], outputCapacity: min(rawSize, capacity - output.count)
                )
                output.append(contentsOf: decoded)
                if decoded.count < rawSize { return output }
                offset = end
                continue
            }

            if magic.elementsEqual([0x62, 0x76, 0x78, 0x32]) {
                let header: V2Header
                do { header = try decodeV2Header(bytes, at: offset) }
                catch { throw DecodeFailure(stage: "V2 header", underlying: String(describing: error)) }
                let payloadStart = offset + header.byteCount
                let payloadCount = header.literalPayloadByteCount + header.lmdPayloadByteCount
                guard payloadCount <= bytes.count - payloadStart else { throw CompressionCodecError.truncated }
                do { try decodeCompressedBlock(header, bytes: bytes, payloadStart: payloadStart, output: &output) }
                catch { throw DecodeFailure(stage: "V2 block", underlying: String(describing: error)) }
                if output.count >= capacity { return Array(output.prefix(capacity)) }
                offset = payloadStart + payloadCount
                continue
            }

            throw CompressionCodecError.unsupportedAlgorithm
        }
        return output
    }

    static func readUInt32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 |
            UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
    }

    private static func readUInt64(_ bytes: [UInt8], at offset: Int) -> UInt64 {
        UInt64(readUInt32(bytes, at: offset)) | UInt64(readUInt32(bytes, at: offset + 4)) << 32
    }

    private static func appendUInt32(_ value: UInt32, to bytes: inout [UInt8]) {
        bytes.append(UInt8(truncatingIfNeeded: value))
        bytes.append(UInt8(truncatingIfNeeded: value >> 8))
        bytes.append(UInt8(truncatingIfNeeded: value >> 16))
        bytes.append(UInt8(truncatingIfNeeded: value >> 24))
    }

    private struct V2Header {
        let decodedByteCount: Int
        let literalCount: Int
        let matchCount: Int
        let literalPayloadByteCount: Int
        let lmdPayloadByteCount: Int
        let literalInitialBitCount: Int
        let literalStates: [UInt16]
        let lmdInitialBitCount: Int
        let lState: UInt16
        let mState: UInt16
        let dState: UInt16
        let literalFrequencies: [UInt16]
        let lFrequencies: [UInt16]
        let mFrequencies: [UInt16]
        let dFrequencies: [UInt16]
        let byteCount: Int
    }

    private static func decodeV2Header(_ bytes: [UInt8], at offset: Int) throws -> V2Header {
        guard bytes.count - offset >= 32 else { throw CompressionCodecError.truncated }
        let rawSize = readUInt32(bytes, at: offset + 4)
        guard let decodedByteCount = Int(exactly: rawSize), decodedByteCount <= 1 << 30 else {
            throw CompressionCodecError.invalid
        }

        let packed0 = readUInt64(bytes, at: offset + 8)
        let packed1 = readUInt64(bytes, at: offset + 16)
        let packed2 = readUInt64(bytes, at: offset + 24)
        let literalCount = Int(packed0 & 0xF_FFFF)
        let literalPayloadByteCount = Int((packed0 >> 20) & 0xF_FFFF)
        let matchCount = Int((packed0 >> 40) & 0xF_FFFF)
        let literalInitialBitCount = Int((packed0 >> 60) & 7) - 7
        let literalStates = (0..<4).map { UInt16((packed1 >> UInt64($0 * 10)) & 0x3FF) }
        let lmdPayloadByteCount = Int((packed1 >> 40) & 0xF_FFFF)
        let lmdInitialBitCount = Int((packed1 >> 60) & 7) - 7
        let headerByteCount = Int(packed2 & 0xFFFF_FFFF)
        let lState = UInt16((packed2 >> 32) & 0x3FF)
        let mState = UInt16((packed2 >> 42) & 0x3FF)
        let dState = UInt16((packed2 >> 52) & 0x3FF)

        guard headerByteCount >= 32, headerByteCount <= bytes.count - offset,
            literalInitialBitCount >= -7, literalInitialBitCount <= 0,
            lmdInitialBitCount >= -7, lmdInitialBitCount <= 0,
            Int(lState) < lengthStateCount, Int(mState) < lengthStateCount, Int(dState) < distanceStateCount,
            literalCount <= 40_000, matchCount <= 10_000, (literalCount & 3) == 0
        else { throw CompressionCodecError.invalid }

        let frequencies: (literal: [UInt16], l: [UInt16], m: [UInt16], d: [UInt16])
        do { frequencies = try decodeFrequencyTables(bytes[(offset + 32)..<(offset + headerByteCount)]) }
        catch { throw DecodeFailure(stage: "frequency tables", underlying: String(describing: error)) }
        guard sum(frequencies.literal) == literalStateCount,
            sum(frequencies.l) == lengthStateCount,
            sum(frequencies.m) == lengthStateCount,
            sum(frequencies.d) == distanceStateCount
        else { throw CompressionCodecError.invalid }

        return V2Header(
            decodedByteCount: decodedByteCount,
            literalCount: literalCount,
            matchCount: matchCount,
            literalPayloadByteCount: literalPayloadByteCount,
            lmdPayloadByteCount: lmdPayloadByteCount,
            literalInitialBitCount: literalInitialBitCount,
            literalStates: literalStates,
            lmdInitialBitCount: lmdInitialBitCount,
            lState: lState,
            mState: mState,
            dState: dState,
            literalFrequencies: frequencies.literal,
            lFrequencies: frequencies.l,
            mFrequencies: frequencies.m,
            dFrequencies: frequencies.d,
            byteCount: headerByteCount
        )
    }

    private static func decodeFrequencyTables(_ encoded: ArraySlice<UInt8>) throws -> (
        literal: [UInt16], l: [UInt16], m: [UInt16], d: [UInt16]
    ) {
        let bytes = Array(encoded)
        var accumulator: UInt64 = 0
        var accumulatorBitCount = 0
        var offset = 0
        var values: [UInt16] = []
        values.reserveCapacity(360)

        func refill() {
            while accumulatorBitCount <= 56, offset < bytes.count {
                accumulator |= UInt64(bytes[offset]) << UInt64(accumulatorBitCount)
                accumulatorBitCount += 8
                offset += 1
            }
        }

        refill()
        for _ in 0..<360 {
            if accumulatorBitCount < 14 { refill() }
            let lowBits = Int(accumulator & 0x1F)
            let bitCount = Int(frequencyBitCounts[lowBits])
            guard bitCount <= accumulatorBitCount else { throw CompressionCodecError.truncated }
            let encodedValue = accumulator & ((1 << UInt64(bitCount)) - 1)
            accumulator >>= UInt64(bitCount)
            accumulatorBitCount -= bitCount

            let frequency: UInt16
            if bitCount == 8 {
                frequency = 8 + UInt16((encodedValue >> 4) & 0xF)
            } else if bitCount == 14 {
                frequency = 24 + UInt16((encodedValue >> 4) & 0x3FF)
            } else {
                let value = frequencyValues[lowBits]
                guard value >= 0 else { throw CompressionCodecError.invalid }
                frequency = UInt16(value)
            }
            values.append(frequency)
        }
        guard accumulatorBitCount < 8, offset == bytes.count else { throw CompressionCodecError.invalid }

        return (
            literal: Array(values[104..<360]),
            l: Array(values[0..<20]),
            m: Array(values[20..<40]),
            d: Array(values[40..<104])
        )
    }

    private static func sum(_ values: [UInt16]) -> Int {
        values.reduce(into: 0) { $0 += Int($1) }
    }

    private struct SymbolEntry {
        let symbol: UInt8
        let bitCount: Int
        let delta: Int
    }

    private struct ValueEntry {
        let totalBitCount: Int
        let valueBitCount: Int
        let delta: Int
        let baseValue: Int
    }

    private static func symbolTable(frequencies: [UInt16], stateCount: Int) throws -> [SymbolEntry] {
        var table = [SymbolEntry](repeating: SymbolEntry(symbol: 0, bitCount: 0, delta: 0), count: stateCount)
        let stateLeadingZeroes = UInt32(stateCount).leadingZeroBitCount
        var stateOffset = 0
        for (symbol, frequency) in frequencies.enumerated() where frequency > 0 {
            let count = Int(frequency)
            guard stateOffset + count <= stateCount else { throw CompressionCodecError.invalid }
            let shift = Int(UInt32(count).leadingZeroBitCount - stateLeadingZeroes)
            let shortStateCount = (2 * stateCount >> shift) - count
            for slot in 0..<count {
                let bitCount: Int
                let delta: Int
                if slot < shortStateCount {
                    bitCount = shift
                    delta = ((count + slot) << shift) - stateCount
                } else {
                    bitCount = shift - 1
                    delta = (slot - shortStateCount) << (shift - 1)
                }
                table[stateOffset + slot] = SymbolEntry(symbol: UInt8(symbol), bitCount: bitCount, delta: delta)
            }
            stateOffset += count
        }
        guard stateOffset == stateCount else { throw CompressionCodecError.invalid }
        return table
    }

    private static func valueTable(
        frequencies: [UInt16], extraBits: [UInt8], baseValues: [Int32], stateCount: Int
    ) throws -> [ValueEntry] {
        var table = [ValueEntry](repeating: ValueEntry(totalBitCount: 0, valueBitCount: 0, delta: 0, baseValue: 0), count: stateCount)
        let stateLeadingZeroes = UInt32(stateCount).leadingZeroBitCount
        var stateOffset = 0
        for (symbol, frequency) in frequencies.enumerated() where frequency > 0 {
            let count = Int(frequency)
            guard symbol < extraBits.count, symbol < baseValues.count, stateOffset + count <= stateCount else {
                throw CompressionCodecError.invalid
            }
            let shift = Int(UInt32(count).leadingZeroBitCount - stateLeadingZeroes)
            let shortStateCount = (2 * stateCount >> shift) - count
            let valueBitCount = Int(extraBits[symbol])
            for slot in 0..<count {
                let stateBitCount: Int
                let delta: Int
                if slot < shortStateCount {
                    stateBitCount = shift
                    delta = ((count + slot) << shift) - stateCount
                } else {
                    stateBitCount = shift - 1
                    delta = (slot - shortStateCount) << (shift - 1)
                }
                table[stateOffset + slot] = ValueEntry(
                    totalBitCount: stateBitCount + valueBitCount,
                    valueBitCount: valueBitCount,
                    delta: delta,
                    baseValue: Int(baseValues[symbol])
                )
            }
            stateOffset += count
        }
        guard stateOffset == stateCount else { throw CompressionCodecError.invalid }
        return table
    }

    private struct FSEBitReader {
        let bytes: [UInt8]
        let lowerBound: Int
        var accumulator: UInt64
        var accumulatorBitCount: Int
        var nextByte: Int

        init(bytes: [UInt8], lowerBound: Int, end: Int, initialBitCount: Int) throws {
            guard lowerBound >= 0, lowerBound <= end, end <= bytes.count,
                (-7...0).contains(initialBitCount)
            else { throw CompressionCodecError.invalid }
            let initialByteCount = initialBitCount == 0 ? 7 : 8
            guard end - lowerBound >= initialByteCount else { throw CompressionCodecError.truncated }
            let start = end - initialByteCount
            var value: UInt64 = 0
            for index in 0..<initialByteCount {
                value |= UInt64(bytes[start + index]) << UInt64(index * 8)
            }
            let bitCount = initialByteCount * 8 + initialBitCount
            guard 56 <= bitCount, bitCount < 64, value >> UInt64(bitCount) == 0 else {
                throw CompressionCodecError.invalid
            }
            self.bytes = bytes
            self.lowerBound = lowerBound
            self.accumulator = value
            self.accumulatorBitCount = bitCount
            self.nextByte = start
        }

        mutating func flush() throws {
            guard accumulatorBitCount <= 63 else { throw CompressionCodecError.invalid }
            let bitCount = (63 - accumulatorBitCount) & ~7
            guard bitCount > 0 else { return }
            let byteCount = bitCount >> 3
            let newOffset = nextByte - byteCount
            if newOffset < lowerBound {
                var loaded = 0
                while loaded < byteCount, nextByte > lowerBound {
                    nextByte -= 1
                    accumulator = (accumulator << 8) | UInt64(bytes[nextByte])
                    accumulatorBitCount += 8
                    loaded += 1
                }
                return
            }

            nextByte = newOffset
            var incoming: UInt64 = 0
            for index in 0..<byteCount {
                incoming |= UInt64(bytes[newOffset + index]) << UInt64(index * 8)
            }
            let mask = (UInt64(1) << UInt64(bitCount)) - 1
            accumulator = (accumulator << UInt64(bitCount)) | (incoming & mask)
            accumulatorBitCount += bitCount
        }

        mutating func pull(_ count: Int) throws -> UInt64 {
            guard count >= 0, count <= accumulatorBitCount else { throw CompressionCodecError.truncated }
            guard count > 0 else { return 0 }
            accumulatorBitCount -= count
            let result = accumulator >> UInt64(accumulatorBitCount)
            accumulator &= (UInt64(1) << UInt64(accumulatorBitCount)) - 1
            return result
        }
    }

    private static func decodeSymbol(
        state: inout UInt16, table: [SymbolEntry], reader: inout FSEBitReader
    ) throws -> UInt8 {
        guard Int(state) < table.count else { throw CompressionCodecError.invalid }
        let entry = table[Int(state)]
        let bits = try reader.pull(entry.bitCount)
        let nextState = entry.delta + Int(bits)
        guard 0 <= nextState, nextState < table.count else { throw CompressionCodecError.invalid }
        state = UInt16(nextState)
        return entry.symbol
    }

    private static func decodeValue(
        state: inout UInt16, table: [ValueEntry], reader: inout FSEBitReader
    ) throws -> Int {
        guard Int(state) < table.count else { throw CompressionCodecError.invalid }
        let entry = table[Int(state)]
        let bits = try reader.pull(entry.totalBitCount)
        let mask = entry.valueBitCount == 0 ? 0 : (UInt64(1) << UInt64(entry.valueBitCount)) - 1
        let nextState = entry.delta + Int(bits >> UInt64(entry.valueBitCount))
        guard 0 <= nextState, nextState < table.count else { throw CompressionCodecError.invalid }
        state = UInt16(nextState)
        return entry.baseValue + Int(bits & mask)
    }


    private static func appendOverlappingMatch(distance: Int, length: Int, output: inout [UInt8]) {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 64) { temporary in
            if distance <= 64 {
                let repetitions = max(1, 64 / distance)
                let patternLength = distance * repetitions
                output.withUnsafeBufferPointer { source in
                    guard let base = source.baseAddress else { return }
                    UnsafeMutableRawPointer(temporary.baseAddress!).copyMemory(
                        from: UnsafeRawPointer(base.advanced(by: output.count - distance)), byteCount: distance
                    )
                }
                var index = distance
                while index < patternLength {
                    temporary[index] = temporary[index - distance]
                    index += 1
                }
                var copied = 0
                while copied < length {
                    let count = min(patternLength, length - copied)
                    output.append(contentsOf: temporary.prefix(count))
                    copied += count
                }
                return
            }

            var copied = 0
            while copied < length {
                let count = min(64, length - copied)
                output.withUnsafeBufferPointer { source in
                    guard let base = source.baseAddress else { return }
                    UnsafeMutableRawPointer(temporary.baseAddress!).copyMemory(
                        from: UnsafeRawPointer(base.advanced(by: output.count - distance)), byteCount: count
                    )
                }
                output.append(contentsOf: temporary.prefix(count))
                copied += count
            }
        }
    }

    private static func decodeCompressedBlock(
        _ header: V2Header, bytes: [UInt8], payloadStart: Int, output: inout [UInt8]
    ) throws {
        let literalTable: [SymbolEntry]
        let literalLengthTable: [ValueEntry]
        let matchLengthTable: [ValueEntry]
        let distanceTable: [ValueEntry]
        do {
            literalTable = try symbolTable(frequencies: header.literalFrequencies, stateCount: literalStateCount)
            literalLengthTable = try valueTable(
                frequencies: header.lFrequencies, extraBits: literalLengthExtraBits,
                baseValues: literalLengthBaseValues, stateCount: lengthStateCount
            )
            matchLengthTable = try valueTable(
                frequencies: header.mFrequencies, extraBits: matchLengthExtraBits,
                baseValues: matchLengthBaseValues, stateCount: lengthStateCount
            )
            distanceTable = try valueTable(
                frequencies: header.dFrequencies, extraBits: distanceExtraBits,
                baseValues: distanceBaseValues, stateCount: distanceStateCount
            )
        } catch { throw DecodeFailure(stage: "FSE decoder tables", underlying: String(describing: error)) }

        let literalEnd = payloadStart + header.literalPayloadByteCount
        var literalReader: FSEBitReader
        do {
            literalReader = try FSEBitReader(
                bytes: bytes, lowerBound: 0, end: literalEnd, initialBitCount: header.literalInitialBitCount
            )
        } catch { throw DecodeFailure(stage: "literal bitstream", underlying: String(describing: error)) }
        var literalStates = header.literalStates
        var literals: [UInt8] = []
        literals.reserveCapacity(header.literalCount)
        do {
            for _ in stride(from: 0, to: header.literalCount, by: 4) {
                try literalReader.flush()
                for index in 0..<4 {
                    literals.append(try decodeSymbol(state: &literalStates[index], table: literalTable, reader: &literalReader))
                }
            }
        } catch { throw DecodeFailure(stage: "literal decode", underlying: String(describing: error)) }

        let lmdEnd = literalEnd + header.lmdPayloadByteCount
        var lmdReader: FSEBitReader
        do {
            lmdReader = try FSEBitReader(
                bytes: bytes, lowerBound: 0, end: lmdEnd, initialBitCount: header.lmdInitialBitCount
            )
        } catch { throw DecodeFailure(stage: "LMD bitstream", underlying: String(describing: error)) }
        var lState = header.lState
        var mState = header.mState
        var dState = header.dState
        var previousDistance = 0
        var literalOffset = 0
        let blockStart = output.count
        output.reserveCapacity(blockStart + header.decodedByteCount)
        var currentMatchIndex = 0

        do {
            for matchIndex in 0..<header.matchCount {
                currentMatchIndex = matchIndex
                try lmdReader.flush()
                let literalLength = try decodeValue(state: &lState, table: literalLengthTable, reader: &lmdReader)
                let matchLength = try decodeValue(state: &mState, table: matchLengthTable, reader: &lmdReader)
                try lmdReader.flush()
                let newDistance = try decodeValue(state: &dState, table: distanceTable, reader: &lmdReader)
                if newDistance != 0 { previousDistance = newDistance }

                let blockOutputCount = output.count - blockStart
                guard literalLength >= 0, literalLength <= literals.count - literalOffset,
                    matchLength >= 0, literalLength <= header.decodedByteCount - blockOutputCount
                else { throw CompressionCodecError.invalid }
                output.append(contentsOf: literals[literalOffset..<(literalOffset + literalLength)])
                literalOffset += literalLength

                guard matchLength <= header.decodedByteCount - (output.count - blockStart) else {
                    throw CompressionCodecError.invalid
                }
                if matchLength > 0 {
                    guard previousDistance > 0, previousDistance <= output.count else { throw CompressionCodecError.invalid }
                    appendOverlappingMatch(distance: previousDistance, length: matchLength, output: &output)
                }
            }
        } catch {
            throw DecodeFailure(
                stage: "LMD token \(currentMatchIndex)",
                underlying: String(describing: error)
            )
        }

        let trailingByteCount = header.decodedByteCount - (output.count - blockStart)
        if trailingByteCount > 0 {
            let unconsumedLiteralCount = literals.count - literalOffset
            guard trailingByteCount <= unconsumedLiteralCount,
                unconsumedLiteralCount - trailingByteCount <= 3
            else {
                throw DecodeFailure(
                    stage: "trailing literals",
                    underlying: "block needs \(trailingByteCount) output bytes with \(unconsumedLiteralCount) literals remaining"
                )
            }
            output.append(contentsOf: literals[literalOffset..<(literalOffset + trailingByteCount)])
            literalOffset += trailingByteCount
        }

        guard output.count - blockStart == header.decodedByteCount else {
            throw DecodeFailure(
                stage: "decoded byte count",
                underlying: "decoded \(output.count - blockStart) of \(header.decodedByteCount) bytes"
            )
        }
    }
}
