enum KCompressionLZVN {
    private enum DecodeResult {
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

    static func decode(_ source: ArraySlice<UInt8>, outputCapacity: Int? = nil) throws -> [UInt8] {
        let implicitCapacity: Int
        if source.count > Int.max / 136 {
            implicitCapacity = 1 << 30
        } else {
            implicitCapacity = min(source.count * 136, 1 << 30)
        }
        let maximumCapacity = outputCapacity ?? implicitCapacity
        guard maximumCapacity >= 0, maximumCapacity <= 1 << 30 else { throw CompressionCodecError.invalid }

        if let outputCapacity {
            return try source.withUnsafeBufferPointer { input in
                try Array<UInt8>(unsafeUninitializedCapacity: outputCapacity) { output, initializedCount in
                    initializedCount = try decode(input, into: output)
                }
            }
        }

        var capacity = min(maximumCapacity, max(source.count * 2, 256))
        while true {
            var decodeResult = DecodeResult.finished(0)
            let decoded = try source.withUnsafeBufferPointer { input in
                try Array<UInt8>(unsafeUninitializedCapacity: capacity) { output, initializedCount in
                    let result = try decodeWithStatus(input, output: output)
                    decodeResult = result
                    initializedCount = result.count
                }
            }
            if !decodeResult.filledOutput || capacity == maximumCapacity { return decoded }
            capacity = min(maximumCapacity, capacity * 2)
        }
    }

    static func decode(_ source: UnsafeBufferPointer<UInt8>, into output: UnsafeMutableBufferPointer<UInt8>) throws -> Int {
        try decodeWithStatus(source, output: output).count
    }

    private static func decodeWithStatus(
        _ input: UnsafeBufferPointer<UInt8>, output: UnsafeMutableBufferPointer<UInt8>
    ) throws -> DecodeResult {
        if input.isEmpty { return .finished(0) }
        guard let inputBase = input.baseAddress else { throw CompressionCodecError.invalid }
        let inputCount = input.count
        var inputOffset = 0
        var outputOffset = 0
        var previousDistance = 0

        while inputOffset < inputCount {
            let opcode = inputBase[inputOffset]
            inputOffset = inputOffset &+ 1

            if opcode == 0x06 {
                guard inputCount &- inputOffset >= 7 else { throw CompressionCodecError.truncated }
                for index in 0..<7 where inputBase[inputOffset + index] != 0 { throw CompressionCodecError.truncated }
                return .finished(outputOffset)
            }
            if opcode == 0x0E || opcode == 0x16 { continue }

            if opcode >= 0xF0 {
                let matchLength: Int
                if opcode == 0xF0 {
                    guard inputOffset < inputCount else { throw CompressionCodecError.truncated }
                    matchLength = Int(inputBase[inputOffset]) + 16
                    inputOffset = inputOffset &+ 1
                } else {
                    matchLength = Int(opcode & 0x0F)
                }
                guard previousDistance > 0 else { throw CompressionCodecError.invalid }
                if try copyMatch(distance: previousDistance, length: matchLength, output: output, outputOffset: &outputOffset) {
                    return .outputFull(outputOffset)
                }
                continue
            }

            if opcode >= 0xE0 {
                let literalLength: Int
                if opcode == 0xE0 {
                    guard inputOffset < inputCount else { throw CompressionCodecError.truncated }
                    literalLength = Int(inputBase[inputOffset]) + 16
                    inputOffset = inputOffset &+ 1
                } else {
                    literalLength = Int(opcode & 0x0F)
                }
                guard literalLength <= inputCount &- inputOffset else { throw CompressionCodecError.truncated }
                if copyLiterals(
                    length: literalLength, input: inputBase, inputOffset: &inputOffset,
                    output: output, outputOffset: &outputOffset
                ) { return .outputFull(outputOffset) }
                continue
            }

            if opcode >= 0xA0 && opcode < 0xC0 {
                guard inputCount &- inputOffset >= 2 else { throw CompressionCodecError.truncated }
                let first = inputBase[inputOffset]
                let second = inputBase[inputOffset &+ 1]
                inputOffset = inputOffset &+ 2
                let literalLength = Int((opcode >> 3) & 0x03)
                let matchLength = Int((opcode & 0x07) << 2 | (first & 0x03)) + 3
                let distance = Int(first >> 2) | Int(second) << 6
                guard distance > 0 else { throw CompressionCodecError.invalid }
                guard literalLength <= inputCount &- inputOffset else { throw CompressionCodecError.truncated }
                if copyLiterals(
                    length: literalLength, input: inputBase, inputOffset: &inputOffset,
                    output: output, outputOffset: &outputOffset
                ) { return .outputFull(outputOffset) }
                if try copyMatch(distance: distance, length: matchLength, output: output, outputOffset: &outputOffset) {
                    return .outputFull(outputOffset)
                }
                previousDistance = distance
                continue
            }

            switch opcode & 0x07 {
            case 0...5:
                guard inputOffset < inputCount else { throw CompressionCodecError.truncated }
                let distanceLow = inputBase[inputOffset]
                inputOffset = inputOffset &+ 1
                let literalLength = Int(opcode >> 6)
                let matchLength = Int((opcode >> 3) & 0x07) + 3
                let distance = Int(opcode & 0x07) << 8 | Int(distanceLow)
                guard distance > 0 else { throw CompressionCodecError.invalid }
                guard literalLength <= inputCount &- inputOffset else { throw CompressionCodecError.truncated }
                if copyLiterals(
                    length: literalLength, input: inputBase, inputOffset: &inputOffset,
                    output: output, outputOffset: &outputOffset
                ) { return .outputFull(outputOffset) }
                if try copyMatch(distance: distance, length: matchLength, output: output, outputOffset: &outputOffset) {
                    return .outputFull(outputOffset)
                }
                previousDistance = distance

            case 6:
                let literalLength = Int(opcode >> 6)
                let matchLength = Int((opcode >> 3) & 0x07) + 3
                guard previousDistance > 0 else { throw CompressionCodecError.invalid }
                guard literalLength <= inputCount &- inputOffset else { throw CompressionCodecError.truncated }
                if copyLiterals(
                    length: literalLength, input: inputBase, inputOffset: &inputOffset,
                    output: output, outputOffset: &outputOffset
                ) { return .outputFull(outputOffset) }
                if try copyMatch(distance: previousDistance, length: matchLength, output: output, outputOffset: &outputOffset) {
                    return .outputFull(outputOffset)
                }

            default:
                guard inputCount &- inputOffset >= 2 else { throw CompressionCodecError.truncated }
                let distance = Int(inputBase[inputOffset]) | Int(inputBase[inputOffset &+ 1]) << 8
                inputOffset = inputOffset &+ 2
                let literalLength = Int(opcode >> 6)
                let matchLength = Int((opcode >> 3) & 0x07) + 3
                guard distance > 0 else { throw CompressionCodecError.invalid }
                guard literalLength <= inputCount &- inputOffset else { throw CompressionCodecError.truncated }
                if copyLiterals(
                    length: literalLength, input: inputBase, inputOffset: &inputOffset,
                    output: output, outputOffset: &outputOffset
                ) { return .outputFull(outputOffset) }
                if try copyMatch(distance: distance, length: matchLength, output: output, outputOffset: &outputOffset) {
                    return .outputFull(outputOffset)
                }
                previousDistance = distance
            }
        }
        return .finished(outputOffset)
    }

    @inline(__always)
    private static func copyLiterals(
        length: Int, input: UnsafePointer<UInt8>, inputOffset: inout Int,
        output: UnsafeMutableBufferPointer<UInt8>, outputOffset: inout Int
    ) -> Bool {
        let writable = min(length, output.count &- outputOffset)
        if writable > 0 {
            guard let outputBase = output.baseAddress else { return true }
            copyBytes(from: input.advanced(by: inputOffset), to: outputBase.advanced(by: outputOffset), count: writable)
            outputOffset = outputOffset &+ writable
        }
        inputOffset = inputOffset &+ length
        return writable < length
    }

    @inline(__always)
    private static func copyMatch(
        distance: Int, length: Int,
        output: UnsafeMutableBufferPointer<UInt8>, outputOffset: inout Int
    ) throws -> Bool {
        guard distance <= outputOffset else { throw CompressionCodecError.invalid }
        let writable = min(length, output.count &- outputOffset)
        if writable > 0 {
            guard let outputBase = output.baseAddress else { throw CompressionCodecError.invalid }
            copyOverlapping(outputBase: outputBase, outputOffset: outputOffset, outputCapacity: output.count, distance: distance, length: writable)
            outputOffset = outputOffset &+ writable
        }
        return writable < length
    }

    static func encodeLiterals(_ source: [UInt8]) -> [UInt8] {
        let encodedCount = encodedLiteralsCount(source.count)
        return source.withUnsafeBufferPointer { input in
            Array<UInt8>(unsafeUninitializedCapacity: encodedCount) { output, initializedCount in
                initializedCount = encodeLiterals(input, into: output)
            }
        }
    }

    static func encodeLiterals(_ source: UnsafeBufferPointer<UInt8>, into output: UnsafeMutableBufferPointer<UInt8>) -> Int {
        guard !source.isEmpty, let inputBase = source.baseAddress, let outputBase = output.baseAddress else { return 0 }
        let required = encodedLiteralsCount(source.count)
        guard required <= output.count else { return 0 }
        var inputOffset = 0
        var outputOffset = 0
        while inputOffset < source.count {
            let length = min(271, source.count - inputOffset)
            if length <= 15 {
                outputBase[outputOffset] = 0xE0 | UInt8(length)
                outputOffset += 1
            } else {
                outputBase[outputOffset] = 0xE0
                outputBase[outputOffset + 1] = UInt8(length - 16)
                outputOffset += 2
            }
            copyBytes(from: inputBase.advanced(by: inputOffset), to: outputBase.advanced(by: outputOffset), count: length)
            outputOffset += length
            inputOffset += length
        }
        outputBase[outputOffset] = 0x06
        for index in 1...7 { outputBase[outputOffset + index] = 0 }
        return outputOffset + 8
    }

    private static func encodedLiteralsCount(_ sourceCount: Int) -> Int {
        var remaining = sourceCount
        var encodedCount = 8
        while remaining > 0 {
            let length = min(271, remaining)
            encodedCount += length + (length <= 15 ? 1 : 2)
            remaining -= length
        }
        return encodedCount
    }

    @inline(__always)
    private static func copyOverlapping(outputBase: UnsafeMutablePointer<UInt8>, outputOffset: Int, outputCapacity: Int, distance: Int, length: Int) {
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
        if distance >= length {
            copySmallNonOverlapping(from: source, to: target, count: length)
            return
        }
        if distance >= 8 {
            var copied = 0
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
    private static func copyBytes(from source: UnsafePointer<UInt8>, to destination: UnsafeMutablePointer<UInt8>, count: Int) {
        guard count > 0 else { return }
        if count <= 64 {
            copySmallNonOverlapping(from: source, to: destination, count: count)
            return
        }
        UnsafeMutableRawPointer(destination).copyMemory(from: UnsafeRawPointer(source), byteCount: count)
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
        let first = UnsafeRawPointer(source).loadUnaligned(as: UInt64.self)
        let second = UnsafeRawPointer(source.advanced(by: 8)).loadUnaligned(as: UInt64.self)
        UnsafeMutableRawPointer(destination).storeBytes(of: first, as: UInt64.self)
        UnsafeMutableRawPointer(destination.advanced(by: 8)).storeBytes(of: second, as: UInt64.self)
    }

    @inline(__always)
    private static func copy32(from source: UnsafePointer<UInt8>, to destination: UnsafeMutablePointer<UInt8>) {
        copy16(from: source, to: destination)
        copy16(from: source.advanced(by: 16), to: destination.advanced(by: 16))
    }
}
