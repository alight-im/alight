/// LZ4 raw block and Apple `bv41`/`bv4-`/`bv4$` framed codec.
enum KCompressionLZ4 {
    private static let minMatch = 4

    private enum BlockDecodeResult {
        case finished(Int)
        case outputFull(Int)

        var count: Int {
            switch self {
            case .finished(let count), .outputFull(let count): count
            }
        }

        var filledOutput: Bool {
            switch self {
            case .finished: false
            case .outputFull: true
            }
        }
    }

    static func encodeFrame(_ source: [UInt8]) throws -> [UInt8] {
        let capacity = source.count + (source.count >> 16 + 1) * 12 + 4
        var output = [UInt8](repeating: 0, count: capacity)
        let count = source.withUnsafeBufferPointer { input in
            output.withUnsafeMutableBufferPointer { LZ4Encoder.encodeFrame(input, into: $0) }
        }
        guard count > 0 else { throw CompressionCodecError.invalid }
        return Array(output.prefix(count))
    }

    static func encodeFrame(_ source: UnsafeBufferPointer<UInt8>, into output: UnsafeMutableBufferPointer<UInt8>) -> Int {
        LZ4Encoder.encodeFrame(source, into: output)
    }

    static func decodeFrame(_ source: ArraySlice<UInt8>, outputCapacity: Int? = nil) throws -> [UInt8] {
        let capacity = outputCapacity ?? (1 << 30)
        guard capacity >= 0, capacity <= 1 << 30 else { throw CompressionCodecError.invalid }
        return try source.withUnsafeBufferPointer { input in
            let decodeCapacity: Int
            if let outputCapacity {
                decodeCapacity = outputCapacity
            } else {
                decodeCapacity = try decodedFrameSize(input)
            }
            return try Array<UInt8>(unsafeUninitializedCapacity: decodeCapacity) { output, initializedCount in
                initializedCount = try decodeFrame(input, into: output)
            }
        }
    }

    static func decodeFrame(_ source: UnsafeBufferPointer<UInt8>, into output: UnsafeMutableBufferPointer<UInt8>) throws -> Int {
        guard let inputBase = source.baseAddress else {
            if source.isEmpty { throw CompressionCodecError.truncated }
            throw CompressionCodecError.invalid
        }
        let outputCapacity = output.count
        var inputOffset = 0
        var outputOffset = 0

        while inputOffset < source.count {
            guard source.count - inputOffset >= 4 else { throw CompressionCodecError.truncated }
            guard isFrameMagic(inputBase, offset: inputOffset) else { throw CompressionCodecError.invalid }
            let kind = inputBase[inputOffset + 3]

            if kind == 0x24 { return outputOffset }

            if kind == 0x2D {
                guard source.count - inputOffset >= 8 else { throw CompressionCodecError.truncated }
                guard let rawSize = Int(exactly: readUInt32(inputBase, at: inputOffset + 4)), rawSize <= 1 << 30 else {
                    throw CompressionCodecError.invalid
                }
                inputOffset += 8
                guard rawSize <= source.count - inputOffset else { throw CompressionCodecError.truncated }
                let writable = min(rawSize, outputCapacity - outputOffset)
                if writable > 0, let outputBase = output.baseAddress {
                    copyBytes(from: inputBase.advanced(by: inputOffset), to: outputBase.advanced(by: outputOffset), count: writable)
                    outputOffset += writable
                }
                if writable < rawSize || outputOffset >= outputCapacity { return outputOffset }
                inputOffset += rawSize
                continue
            }

            if kind == 0x31 {
                guard source.count - inputOffset >= 12 else { throw CompressionCodecError.truncated }
                guard let rawSize = Int(exactly: readUInt32(inputBase, at: inputOffset + 4)),
                      let compressedSize = Int(exactly: readUInt32(inputBase, at: inputOffset + 8)),
                      rawSize <= 1 << 30
                else { throw CompressionCodecError.invalid }
                inputOffset += 12
                guard compressedSize <= source.count - inputOffset else { throw CompressionCodecError.truncated }
                let target = min(rawSize, outputCapacity - outputOffset)
                let compressedInput = UnsafeBufferPointer(start: inputBase.advanced(by: inputOffset), count: compressedSize)
                let outputStart = output.baseAddress?.advanced(by: outputOffset)
                let blockOutput = UnsafeMutableBufferPointer(start: outputStart, count: target)
                // A block's matches may reach into the blocks decoded before it.
                let result = try decodeBlockWithStatus(compressedInput, output: blockOutput, history: outputOffset)
                let produced = result.count
                if target == rawSize {
                    guard produced == rawSize else { throw CompressionCodecError.invalid }
                }
                outputOffset += produced
                if target < rawSize || outputOffset >= outputCapacity { return outputOffset }
                inputOffset += compressedSize
                continue
            }

            throw CompressionCodecError.invalid
        }
        throw CompressionCodecError.truncated
    }

    static func encodeBlock(_ source: [UInt8]) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: source.count + source.count / 255 + 256)
        let count = source.withUnsafeBufferPointer { input in
            output.withUnsafeMutableBufferPointer { LZ4Encoder.encodeRaw(input, into: $0) }
        }
        return Array(output.prefix(count))
    }

    static func encodeBlock(_ source: UnsafeBufferPointer<UInt8>, into output: UnsafeMutableBufferPointer<UInt8>) -> Int {
        LZ4Encoder.encodeRaw(source, into: output)
    }

    static func decodeBlock(_ source: ArraySlice<UInt8>, outputCapacity: Int? = nil) throws -> [UInt8] {
        if source.isEmpty { return [] }
        let maximumCapacity = outputCapacity ?? (1 << 30)
        guard maximumCapacity >= 0, maximumCapacity <= 1 << 30 else { throw CompressionCodecError.invalid }

        if let outputCapacity {
            return try source.withUnsafeBufferPointer { input in
                try Array<UInt8>(unsafeUninitializedCapacity: outputCapacity) { output, initializedCount in
                    initializedCount = try decodeBlock(input, into: output)
                }
            }
        }

        var capacity: Int
        if source.count > maximumCapacity / 3 {
            capacity = maximumCapacity
        } else {
            capacity = max(source.count * 3, 256)
        }
        while true {
            var decodeResult = BlockDecodeResult.finished(0)
            let decoded = try source.withUnsafeBufferPointer { input in
                try Array<UInt8>(unsafeUninitializedCapacity: capacity) { output, initializedCount in
                    let result = try decodeBlockWithStatus(input, output: output)
                    decodeResult = result
                    initializedCount = result.count
                }
            }
            if !decodeResult.filledOutput || capacity == maximumCapacity { return decoded }
            capacity = min(maximumCapacity, capacity * 2)
        }
    }

    static func decodeBlock(_ source: UnsafeBufferPointer<UInt8>, into output: UnsafeMutableBufferPointer<UInt8>) throws -> Int {
        try decodeBlockWithStatus(source, output: output).count
    }

    /// Decodes one LZ4 block into `output`. `history` is the count of decoded bytes that lie
    /// directly before `output` in memory and that matches may copy from.
    private static func decodeBlockWithStatus(
        _ input: UnsafeBufferPointer<UInt8>, output: UnsafeMutableBufferPointer<UInt8>, history: Int = 0
    ) throws -> BlockDecodeResult {
        if input.isEmpty { return .finished(0) }
        guard let inputBase = input.baseAddress else { throw CompressionCodecError.invalid }
        let inputCount = input.count
        let outputCapacity = output.count
        guard let outputBase = output.baseAddress else { throw CompressionCodecError.invalid }
        var inputOffset = 0
        var outputOffset = 0
        let fastInputLimit = inputCount &- 18
        let fastOutputLimit = outputCapacity &- 80

        while inputOffset < inputCount {
            let fastToken = inputBase[inputOffset]
            if inputOffset <= fastInputLimit,
               outputOffset <= fastOutputLimit,
               fastToken < 0xF0
            {
                inputOffset = inputOffset &+ 1
                let literalLength = Int(fastToken >> 4)
                copy16(from: inputBase.advanced(by: inputOffset), to: outputBase.advanced(by: outputOffset))
                inputOffset = inputOffset &+ literalLength
                outputOffset = outputOffset &+ literalLength

                let distance = Int(load16(inputBase, at: inputOffset))
                inputOffset = inputOffset &+ 2
                guard distance > 0, distance <= outputOffset &+ history else { throw CompressionCodecError.invalid }

                let matchNibble = Int(fastToken & 0x0F)
                var matchLength = matchNibble + minMatch
                if matchNibble == 15 {
                    let extra = Int(inputBase[inputOffset])
                    inputOffset = inputOffset &+ 1
                    matchLength = matchLength &+ extra
                    if extra == 255 {
                        while true {
                            guard inputOffset < inputCount else { throw CompressionCodecError.truncated }
                            let continued = Int(inputBase[inputOffset])
                            inputOffset = inputOffset &+ 1
                            matchLength = matchLength &+ continued
                            if continued != 255 { break }
                        }
                    }
                }

                if matchLength <= 64, distance >= 32 {
                    let target = outputBase.advanced(by: outputOffset)
                    let source = target.advanced(by: -distance)
                    copy32(from: source, to: target)
                    copy32(from: source.advanced(by: 32), to: target.advanced(by: 32))
                    outputOffset = outputOffset &+ matchLength
                    continue
                }

                let writableMatch = min(matchLength, outputCapacity &- outputOffset)
                if writableMatch > 0 {
                    copyMatch(outputBase: outputBase, outputOffset: outputOffset, outputCapacity: outputCapacity, distance: distance, length: writableMatch)
                    outputOffset = outputOffset &+ writableMatch
                }
                if writableMatch < matchLength { return .outputFull(outputOffset) }
                continue
            }

            let token = inputBase[inputOffset]
            inputOffset = inputOffset &+ 1

            var literalLength = Int(token >> 4)
            if literalLength == 15 {
                literalLength = try readExtendedLength(inputBase: inputBase, inputOffset: &inputOffset, inputCount: inputCount, initialValue: 15)
            }

            guard literalLength <= inputCount &- inputOffset else { throw CompressionCodecError.truncated }
            let writableLiterals = min(literalLength, outputCapacity &- outputOffset)
            if writableLiterals > 0 {
                if writableLiterals <= 16,
                   inputOffset &+ 16 <= inputCount, outputOffset &+ 16 <= outputCapacity
                {
                    copy16(from: inputBase.advanced(by: inputOffset), to: outputBase.advanced(by: outputOffset))
                } else {
                    copyBytes(from: inputBase.advanced(by: inputOffset), to: outputBase.advanced(by: outputOffset), count: writableLiterals)
                }
                outputOffset = outputOffset &+ writableLiterals
            }
            inputOffset = inputOffset &+ literalLength
            if writableLiterals < literalLength { return .outputFull(outputOffset) }
            if inputOffset == inputCount { return .finished(outputOffset) }

            guard inputCount &- inputOffset >= 2 else { throw CompressionCodecError.truncated }
            let distance = Int(load16(inputBase, at: inputOffset))
            inputOffset = inputOffset &+ 2
            guard distance > 0, distance <= outputOffset &+ history else { throw CompressionCodecError.invalid }

            var matchLength = Int(token & 0x0F) + minMatch
            if (token & 0x0F) == 15 {
                matchLength = try readExtendedLength(inputBase: inputBase, inputOffset: &inputOffset, inputCount: inputCount, initialValue: 15 + minMatch)
            }

            let writableMatch = min(matchLength, outputCapacity &- outputOffset)
            if writableMatch > 0 {
                if distance >= 32, writableMatch == matchLength, matchLength <= 64, outputOffset &+ 64 <= outputCapacity {
                    let target = outputBase.advanced(by: outputOffset)
                    let source = target.advanced(by: -distance)
                    copy32(from: source, to: target)
                    copy32(from: source.advanced(by: 32), to: target.advanced(by: 32))
                } else {
                    copyMatch(outputBase: outputBase, outputOffset: outputOffset, outputCapacity: outputCapacity, distance: distance, length: writableMatch)
                }
                outputOffset = outputOffset &+ writableMatch
            }
            if writableMatch < matchLength { return .outputFull(outputOffset) }
        }
        return .finished(outputOffset)
    }

    @inline(__always)
    private static func readExtendedLength(
        inputBase: UnsafePointer<UInt8>, inputOffset: inout Int, inputCount: Int, initialValue: Int
    ) throws -> Int {
        var length = initialValue
        guard inputOffset < inputCount else { throw CompressionCodecError.truncated }
        var extra = Int(inputBase[inputOffset])
        inputOffset = inputOffset &+ 1
        length = length &+ extra
        while extra == 255 {
            guard inputOffset < inputCount else { throw CompressionCodecError.truncated }
            if inputOffset &+ 8 <= inputCount,
               load64(inputBase, at: inputOffset) == UInt64.max
            {
                length = length &+ 2_040
                inputOffset = inputOffset &+ 8
                continue
            }
            extra = Int(inputBase[inputOffset])
            inputOffset = inputOffset &+ 1
            length = length &+ extra
        }
        return length
    }

    private static func decodedFrameSize(_ input: UnsafeBufferPointer<UInt8>) throws -> Int {
        guard let inputBase = input.baseAddress else {
            if input.isEmpty { throw CompressionCodecError.truncated }
            throw CompressionCodecError.invalid
        }
        var inputOffset = 0
        var decodedSize = 0
        while inputOffset < input.count {
            guard input.count - inputOffset >= 4 else { throw CompressionCodecError.truncated }
            guard isFrameMagic(inputBase, offset: inputOffset) else { throw CompressionCodecError.invalid }
            let kind = inputBase[inputOffset + 3]
            if kind == 0x24 { return decodedSize }
            if kind == 0x2D {
                guard input.count - inputOffset >= 8 else { throw CompressionCodecError.truncated }
                guard let rawSize = Int(exactly: readUInt32(inputBase, at: inputOffset + 4)),
                      rawSize <= 1 << 30, rawSize <= (1 << 30) - decodedSize
                else { throw CompressionCodecError.invalid }
                inputOffset += 8
                guard rawSize <= input.count - inputOffset else { throw CompressionCodecError.truncated }
                decodedSize += rawSize
                inputOffset += rawSize
                continue
            }
            if kind == 0x31 {
                guard input.count - inputOffset >= 12 else { throw CompressionCodecError.truncated }
                guard let rawSize = Int(exactly: readUInt32(inputBase, at: inputOffset + 4)),
                      let compressedSize = Int(exactly: readUInt32(inputBase, at: inputOffset + 8)),
                      rawSize <= 1 << 30, rawSize <= (1 << 30) - decodedSize
                else { throw CompressionCodecError.invalid }
                inputOffset += 12
                guard compressedSize <= input.count - inputOffset else { throw CompressionCodecError.truncated }
                decodedSize += rawSize
                inputOffset += compressedSize
                continue
            }
            throw CompressionCodecError.invalid
        }
        throw CompressionCodecError.truncated
    }

    @inline(__always)
    private static func copyMatch(outputBase: UnsafeMutablePointer<UInt8>, outputOffset: Int, outputCapacity: Int, distance: Int, length: Int) {
        let target = outputBase.advanced(by: outputOffset)
        let source = target.advanced(by: -distance)
        if distance >= 32 {
            if length <= 32, outputOffset &+ 32 <= outputCapacity {
                copy32(from: source, to: target)
                return
            }
            if length <= 64, outputOffset &+ 64 <= outputCapacity {
                copy32(from: source, to: target)
                copy32(from: source.advanced(by: 32), to: target.advanced(by: 32))
                return
            }
        } else if distance >= 16 {
            if length <= 16, outputOffset &+ 16 <= outputCapacity {
                copy16(from: source, to: target)
                return
            }
            if length <= 32, outputOffset &+ 32 <= outputCapacity {
                copy16(from: source, to: target)
                copy16(from: source.advanced(by: 16), to: target.advanced(by: 16))
                return
            }
        } else if distance >= 8 {
            if length <= 8, outputOffset &+ 8 <= outputCapacity {
                copy8(from: source, to: target)
                return
            }
            if length <= 16, outputOffset &+ 16 <= outputCapacity {
                copy8(from: source, to: target)
                copy8(from: source.advanced(by: 8), to: target.advanced(by: 8))
                return
            }
        }
        if distance >= 32 {
            if length <= 64, outputOffset &+ 64 <= outputCapacity {
                copy32(from: source, to: target)
                if length > 32 {
                    copy32(from: source.advanced(by: 32), to: target.advanced(by: 32))
                }
                return
            }
        }
        if distance >= length {
            copySmallNonOverlapping(from: source, to: target, count: length)
            return
        }
        if distance >= 8 {
            var copied = 0
            if distance >= 32 {
                while copied &+ 32 <= length {
                    copy32(from: source.advanced(by: copied), to: target.advanced(by: copied))
                    copied = copied &+ 32
                }
            }
            if distance >= 16 {
                while copied &+ 16 <= length {
                    copy16(from: source.advanced(by: copied), to: target.advanced(by: copied))
                    copied = copied &+ 16
                }
            }
            while copied &+ 8 <= length {
                copy8(from: source.advanced(by: copied), to: target.advanced(by: copied))
                copied = copied &+ 8
            }
            while copied < length {
                target[copied] = source[copied]
                copied = copied &+ 1
            }
            return
        }
        if length < 32 {
            copySmallMatch(source: source, target: target, length: length)
            return
        }
        if distance == 1 {
            target.update(repeating: source[0], count: length)
            return
        }

        copyRepeatedPattern(source: source, target: target, distance: distance, length: length)
    }

    private static func copyRepeatedPattern(source: UnsafePointer<UInt8>, target: UnsafeMutablePointer<UInt8>, distance: Int, length: Int) {
        let repetitions = max(1, 64 / distance)
        let patternLength = distance * repetitions
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: patternLength) { pattern in
            for index in 0..<patternLength {
                pattern[index] = source[index % distance]
            }
            var copied = 0
            while copied + patternLength <= length {
                copyBytes(from: pattern.baseAddress!, to: target.advanced(by: copied), count: patternLength)
                copied += patternLength
            }
            if copied < length {
                copyBytes(from: pattern.baseAddress!, to: target.advanced(by: copied), count: length - copied)
            }
        }
    }

    @inline(__always)
    private static func copySmallMatch(source: UnsafePointer<UInt8>, target: UnsafeMutablePointer<UInt8>, length: Int) {
        var copied = 0
        while copied &+ 4 <= length {
            target[copied] = source[copied]
            target[copied + 1] = source[copied + 1]
            target[copied + 2] = source[copied + 2]
            target[copied + 3] = source[copied + 3]
            copied = copied &+ 4
        }
        while copied < length {
            target[copied] = source[copied]
            copied = copied &+ 1
        }
    }

    @inline(__always)
    private static func copyBytes(from source: UnsafePointer<UInt8>, to destination: UnsafeMutablePointer<UInt8>, count: Int) {
        guard count > 0 else { return }
        if count <= 64 {
            copySmallNonOverlapping(from: source, to: destination, count: count)
            return
        }
        var sourcePosition = source
        var destinationPosition = destination
        var remaining = count
        let misalignment = Int(bitPattern: destinationPosition) & 63
        if misalignment != 0 {
            let head = min(remaining, 64 - misalignment)
            copySmallNonOverlapping(from: sourcePosition, to: destinationPosition, count: head)
            sourcePosition = sourcePosition.advanced(by: head)
            destinationPosition = destinationPosition.advanced(by: head)
            remaining -= head
        }
        while remaining >= 64 {
            copy32(from: sourcePosition, to: destinationPosition)
            copy32(from: sourcePosition.advanced(by: 32), to: destinationPosition.advanced(by: 32))
            sourcePosition = sourcePosition.advanced(by: 64)
            destinationPosition = destinationPosition.advanced(by: 64)
            remaining -= 64
        }
        if remaining > 0 {
            copySmallNonOverlapping(from: sourcePosition, to: destinationPosition, count: remaining)
        }
    }

    @inline(__always)
    private static func copySmallNonOverlapping(from source: UnsafePointer<UInt8>, to destination: UnsafeMutablePointer<UInt8>, count: Int) {
        if count >= 32 {
            if count <= 64 {
                copy32(from: source, to: destination)
                copy32(from: source.advanced(by: count - 32), to: destination.advanced(by: count - 32))
                return
            }
            UnsafeMutableRawPointer(destination).copyMemory(from: UnsafeRawPointer(source), byteCount: count)
            return
        }
        if count >= 16 {
            copy16(from: source, to: destination)
            copy16(from: source.advanced(by: count - 16), to: destination.advanced(by: count - 16))
            return
        }
        if count >= 8 {
            copy8(from: source, to: destination)
            copy8(from: source.advanced(by: count - 8), to: destination.advanced(by: count - 8))
            return
        }
        if count >= 4 {
            copy4(from: source, to: destination)
            copy4(from: source.advanced(by: count - 4), to: destination.advanced(by: count - 4))
            return
        }
        for index in 0..<count { destination[index] = source[index] }
    }

    @inline(__always)
    private static func copy4(from source: UnsafePointer<UInt8>, to destination: UnsafeMutablePointer<UInt8>) {
        let value = UnsafeRawPointer(source).loadUnaligned(as: UInt32.self)
        UnsafeMutableRawPointer(destination).storeBytes(of: value, as: UInt32.self)
    }

    @inline(__always)
    private static func copy8(from source: UnsafePointer<UInt8>, to destination: UnsafeMutablePointer<UInt8>) {
        let value = UnsafeRawPointer(source).loadUnaligned(as: UInt64.self)
        UnsafeMutableRawPointer(destination).storeBytes(of: value, as: UInt64.self)
    }

    @inline(__always)
    private static func copy16(from source: UnsafePointer<UInt8>, to destination: UnsafeMutablePointer<UInt8>) {
        let value = UnsafeRawPointer(source).loadUnaligned(as: SIMD16<UInt8>.self)
        UnsafeMutableRawPointer(destination).storeBytes(of: value, as: SIMD16<UInt8>.self)
    }

    @inline(__always)
    private static func copy32(from source: UnsafePointer<UInt8>, to destination: UnsafeMutablePointer<UInt8>) {
        let value = UnsafeRawPointer(source).loadUnaligned(as: SIMD32<UInt8>.self)
        UnsafeMutableRawPointer(destination).storeBytes(of: value, as: SIMD32<UInt8>.self)
    }

    @inline(__always)
    private static func load16(_ bytes: UnsafePointer<UInt8>, at index: Int) -> UInt16 {
        UnsafeRawPointer(bytes.advanced(by: index)).loadUnaligned(as: UInt16.self).littleEndian
    }

    @inline(__always)
    private static func load32(_ bytes: UnsafePointer<UInt8>, at index: Int) -> UInt32 {
        UnsafeRawPointer(bytes.advanced(by: index)).loadUnaligned(as: UInt32.self).littleEndian
    }

    @inline(__always)
    private static func load64(_ bytes: UnsafePointer<UInt8>, at index: Int) -> UInt64 {
        UnsafeRawPointer(bytes.advanced(by: index)).loadUnaligned(as: UInt64.self).littleEndian
    }

    @inline(__always)
    private static func isFrameMagic(_ bytes: UnsafePointer<UInt8>, offset: Int) -> Bool {
        bytes[offset] == 0x62 && bytes[offset + 1] == 0x76 && bytes[offset + 2] == 0x34
    }

    @inline(__always)
    private static func readUInt32(_ bytes: UnsafePointer<UInt8>, at offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }
}
