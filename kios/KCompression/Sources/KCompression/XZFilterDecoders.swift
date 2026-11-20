/// The processor families of the xz branch-call-jump filters (`simple/` in liblzma).
enum XZBranchArchitecture {
    case x86
    case powerPC
    case ia64
    case arm
    case armThumb
    case arm64
    case sparc

    /// The xz filter ID, or `nil` for IDs that name no branch filter.
    init?(filterID: UInt64) {
        switch filterID {
        case 0x04: self = .x86
        case 0x05: self = .powerPC
        case 0x06: self = .ia64
        case 0x07: self = .arm
        case 0x08: self = .armThumb
        case 0x0A: self = .arm64
        case 0x09: self = .sparc
        default: return nil
        }
    }

    /// The most bytes the filter can leave unconverted at the end of a buffer (`unfiltered_max`).
    var unfilteredMaximum: Int {
        switch self {
        case .x86: 5
        case .ia64: 16
        case .powerPC, .arm, .armThumb, .arm64, .sparc: 4
        }
    }

    /// The alignment the start offset must have.
    var alignment: UInt32 {
        switch self {
        case .x86: 1
        case .armThumb: 2
        case .ia64: 16
        case .powerPC, .arm, .arm64, .sparc: 4
        }
    }
}

/// liblzma's branch-call-jump filter decoder (`simple_coder.c` with the per-architecture
/// converters), which converts absolute branch targets back to relative ones.
///
/// It buffers the bytes at the end of each chunk that might begin an instruction, exactly as
/// liblzma does, so output appears at the same points.
final class XZBranchConverterDecoder: LZMAChainDecoder {
    private let architecture: XZBranchArchitecture
    private let next: LZMAChainDecoder
    private var endWasReached = false
    private var nowPosition: UInt32
    private let buffer: UnsafeMutablePointer<UInt8>
    private let allocated: Int
    private var position = 0
    private var filtered = 0
    private var size = 0
    private var x86PreviousMask: UInt32 = 0
    private var x86PreviousPosition = UInt32(bitPattern: -5)

    init(architecture: XZBranchArchitecture, startOffset: UInt32, next: LZMAChainDecoder) {
        self.architecture = architecture
        self.next = next
        nowPosition = startOffset
        allocated = 2 * architecture.unfilteredMaximum
        buffer = .allocate(capacity: allocated)
    }

    deinit {
        buffer.deallocate()
    }

    /// Runs the next decoder (`copy_or_code`); a finished next decoder marks the end.
    private func copyOrCode(
        _ input: UnsafePointer<UInt8>, _ inPosition: inout Int, _ inSize: Int,
        _ output: UnsafeMutablePointer<UInt8>, _ outPosition: inout Int, _ outSize: Int
    ) -> Bool {
        switch next.decode(input, &inPosition, inSize, output, &outPosition, outSize) {
        case .streamEnd:
            endWasReached = true
            return true
        case .ok: return true
        case .error: return false
        }
    }

    private func callFilter(_ bytes: UnsafeMutablePointer<UInt8>, _ count: Int) -> Int {
        let converted = convert(bytes, count)
        nowPosition &+= UInt32(truncatingIfNeeded: converted)
        return converted
    }

    func decode(
        _ input: UnsafePointer<UInt8>, _ inPosition: inout Int, _ inSize: Int,
        _ output: UnsafeMutablePointer<UInt8>, _ outPosition: inout Int, _ outSize: Int
    ) -> LZMACoderStatus {
        if position < filtered {
            copyBuffered(upTo: filtered, output, &outPosition, outSize)
            if position < filtered { return .ok }
            if endWasReached { return .streamEnd }
        }
        filtered = 0
        let outAvailable = outSize - outPosition
        let bufferAvailable = size - position
        if outAvailable > bufferAvailable || bufferAvailable == 0 {
            let outStart = outPosition
            if bufferAvailable > 0 {
                output.advanced(by: outPosition).update(from: buffer.advanced(by: position), count: bufferAvailable)
            }
            outPosition += bufferAvailable
            guard copyOrCode(input, &inPosition, inSize, output, &outPosition, outSize) else { return .error }
            let produced = outPosition - outStart
            let converted = produced == 0 ? 0 : callFilter(output.advanced(by: outStart), produced)
            let unconverted = produced - converted
            position = 0
            size = unconverted
            if endWasReached {
                size = 0
            } else if unconverted > 0 {
                outPosition -= unconverted
                buffer.update(from: output.advanced(by: outPosition), count: unconverted)
            }
        } else if position > 0 {
            buffer.update(from: buffer.advanced(by: position), count: bufferAvailable)
            size -= position
            position = 0
        }
        if size > 0 {
            guard copyOrCode(input, &inPosition, inSize, buffer, &size, allocated) else { return .error }
            filtered = callFilter(buffer, size)
            if endWasReached { filtered = size }
            copyBuffered(upTo: filtered, output, &outPosition, outSize)
        }
        if endWasReached, position == size { return .streamEnd }
        return .ok
    }

    private func copyBuffered(upTo end: Int, _ output: UnsafeMutablePointer<UInt8>, _ outPosition: inout Int, _ outSize: Int) {
        let count = Swift.min(end - position, outSize - outPosition)
        output.advanced(by: outPosition).update(from: buffer.advanced(by: position), count: count)
        position += count
        outPosition += count
    }

    /// Converts as many whole instructions as `count` bytes hold; returns how many bytes it covered.
    private func convert(_ bytes: UnsafeMutablePointer<UInt8>, _ count: Int) -> Int {
        switch architecture {
        case .x86: return convertX86(bytes, count)
        case .powerPC: return convertPowerPC(bytes, count)
        case .ia64: return convertIA64(bytes, count)
        case .arm: return convertARM(bytes, count)
        case .armThumb: return convertARMThumb(bytes, count)
        case .arm64: return convertARM64(bytes, count)
        case .sparc: return convertSPARC(bytes, count)
        }
    }

    private func convertX86(_ buffer: UnsafeMutablePointer<UInt8>, _ size: Int) -> Int {
        let allowedStatus = [true, true, true, false, true, false, false, false]
        let bitNumber: [UInt32] = [0, 1, 2, 2, 3, 3, 3, 3]
        func isMostSignificantByte(_ byte: UInt8) -> Bool { byte == 0 || byte == 0xFF }
        var previousMask = x86PreviousMask
        var previousPosition = x86PreviousPosition
        guard size >= 5 else { return 0 }
        if nowPosition &- previousPosition > 5 { previousPosition = nowPosition &- 5 }
        let limit = size - 5
        var index = 0
        while index <= limit {
            var byte = buffer[index]
            if byte != 0xE8, byte != 0xE9 {
                index += 1
                continue
            }
            let here = nowPosition &+ UInt32(truncatingIfNeeded: index)
            let offset = here &- previousPosition
            previousPosition = here
            if offset > 5 {
                previousMask = 0
            } else {
                for _ in 0..<offset {
                    previousMask &= 0x77
                    previousMask <<= 1
                }
            }
            byte = buffer[index + 4]
            if isMostSignificantByte(byte), allowedStatus[Int((previousMask >> 1) & 0x7)], previousMask >> 1 < 0x10 {
                var source =
                    UInt32(byte) << 24 | UInt32(buffer[index + 3]) << 16 | UInt32(buffer[index + 2]) << 8
                    | UInt32(buffer[index + 1])
                var destination: UInt32
                while true {
                    destination = source &- (here &+ 5)
                    if previousMask == 0 { break }
                    let bit = bitNumber[Int(previousMask >> 1)]
                    byte = UInt8(truncatingIfNeeded: destination >> (24 - bit * 8))
                    if !isMostSignificantByte(byte) { break }
                    source = destination ^ ((1 << (32 - bit * 8)) &- 1)
                }
                buffer[index + 4] = ~(UInt8(truncatingIfNeeded: (destination >> 24) & 1) &- 1)
                buffer[index + 3] = UInt8(truncatingIfNeeded: destination >> 16)
                buffer[index + 2] = UInt8(truncatingIfNeeded: destination >> 8)
                buffer[index + 1] = UInt8(truncatingIfNeeded: destination)
                index += 5
                previousMask = 0
            } else {
                index += 1
                previousMask |= 1
                if isMostSignificantByte(byte) { previousMask |= 0x10 }
            }
        }
        x86PreviousMask = previousMask
        x86PreviousPosition = previousPosition
        return index
    }

    private func convertPowerPC(_ buffer: UnsafeMutablePointer<UInt8>, _ size: Int) -> Int {
        var index = 0
        while index + 4 <= size {
            if buffer[index] >> 2 == 0x12, buffer[index + 3] & 3 == 1 {
                let source =
                    (UInt32(buffer[index]) & 3) << 24 | UInt32(buffer[index + 1]) << 16
                    | UInt32(buffer[index + 2]) << 8 | (UInt32(buffer[index + 3]) & ~3)
                let destination = source &- (nowPosition &+ UInt32(truncatingIfNeeded: index))
                buffer[index] = 0x48 | UInt8(truncatingIfNeeded: (destination >> 24) & 0x03)
                buffer[index + 1] = UInt8(truncatingIfNeeded: destination >> 16)
                buffer[index + 2] = UInt8(truncatingIfNeeded: destination >> 8)
                buffer[index + 3] = (buffer[index + 3] & 0x03) | UInt8(truncatingIfNeeded: destination)
            }
            index += 4
        }
        return index
    }

    private func convertIA64(_ buffer: UnsafeMutablePointer<UInt8>, _ size: Int) -> Int {
        let branchTable: [UInt32] = [
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
            4, 4, 6, 6, 0, 0, 7, 7, 4, 4, 0, 0, 4, 4, 0, 0,
        ]
        var index = 0
        while index + 16 <= size {
            let mask = branchTable[Int(buffer[index] & 0x1F)]
            var bitPosition = 5
            for slot in 0..<3 {
                defer { bitPosition += 41 }
                if (mask >> UInt32(slot)) & 1 == 0 { continue }
                let bytePosition = bitPosition >> 3
                let bitResidue = UInt64(bitPosition & 0x7)
                var instruction: UInt64 = 0
                for byte in 0..<6 {
                    instruction += UInt64(buffer[index + byte + bytePosition]) << (8 * UInt64(byte))
                }
                var normalized = instruction >> bitResidue
                if (normalized >> 37) & 0xF == 0x5, (normalized >> 9) & 0x7 == 0 {
                    var source = UInt32(truncatingIfNeeded: (normalized >> 13) & 0xFFFFF)
                    source |= UInt32(truncatingIfNeeded: (normalized >> 36) & 1) << 20
                    source <<= 4
                    var destination = source &- (nowPosition &+ UInt32(truncatingIfNeeded: index))
                    destination >>= 4
                    normalized &= ~(UInt64(0x8FFFFF) << 13)
                    normalized |= UInt64(destination & 0xFFFFF) << 13
                    normalized |= UInt64(destination & 0x100000) << (36 - 20)
                    instruction &= UInt64(UInt32(1) << UInt32(bitResidue) &- 1)
                    instruction |= normalized << bitResidue
                    for byte in 0..<6 {
                        buffer[index + byte + bytePosition] = UInt8(truncatingIfNeeded: instruction >> (8 * UInt64(byte)))
                    }
                }
            }
            index += 16
        }
        return index
    }

    private func convertARM(_ buffer: UnsafeMutablePointer<UInt8>, _ size: Int) -> Int {
        var index = 0
        while index + 4 <= size {
            if buffer[index + 3] == 0xEB {
                var source = UInt32(buffer[index + 2]) << 16 | UInt32(buffer[index + 1]) << 8 | UInt32(buffer[index])
                source <<= 2
                var destination = source &- (nowPosition &+ UInt32(truncatingIfNeeded: index) &+ 8)
                destination >>= 2
                buffer[index + 2] = UInt8(truncatingIfNeeded: destination >> 16)
                buffer[index + 1] = UInt8(truncatingIfNeeded: destination >> 8)
                buffer[index] = UInt8(truncatingIfNeeded: destination)
            }
            index += 4
        }
        return index
    }

    private func convertARMThumb(_ buffer: UnsafeMutablePointer<UInt8>, _ size: Int) -> Int {
        var index = 0
        while index + 4 <= size {
            if buffer[index + 1] & 0xF8 == 0xF0, buffer[index + 3] & 0xF8 == 0xF8 {
                var source =
                    (UInt32(buffer[index + 1]) & 7) << 19 | UInt32(buffer[index]) << 11
                    | (UInt32(buffer[index + 3]) & 7) << 8 | UInt32(buffer[index + 2])
                source <<= 1
                var destination = source &- (nowPosition &+ UInt32(truncatingIfNeeded: index) &+ 4)
                destination >>= 1
                buffer[index + 1] = 0xF0 | UInt8(truncatingIfNeeded: (destination >> 19) & 0x7)
                buffer[index] = UInt8(truncatingIfNeeded: destination >> 11)
                buffer[index + 3] = 0xF8 | UInt8(truncatingIfNeeded: (destination >> 8) & 0x7)
                buffer[index + 2] = UInt8(truncatingIfNeeded: destination)
                index += 2
            }
            index += 2
        }
        return index
    }

    private func convertARM64(_ buffer: UnsafeMutablePointer<UInt8>, _ size: Int) -> Int {
        var index = 0
        while index + 4 <= size {
            defer { index += 4 }
            var pc = nowPosition &+ UInt32(truncatingIfNeeded: index)
            var instruction =
                UInt32(buffer[index]) | UInt32(buffer[index + 1]) << 8 | UInt32(buffer[index + 2]) << 16
                | UInt32(buffer[index + 3]) << 24
            if instruction >> 26 == 0x25 {
                let source = instruction
                instruction = 0x9400_0000
                pc >>= 2
                pc = 0 &- pc
                instruction |= (source &+ pc) & 0x03FF_FFFF
            } else if instruction & 0x9F00_0000 == 0x9000_0000 {
                let source = ((instruction >> 29) & 3) | ((instruction >> 3) & 0x001F_FFFC)
                if (source &+ 0x0002_0000) & 0x001C_0000 != 0 { continue }
                instruction &= 0x9000_001F
                pc >>= 12
                pc = 0 &- pc
                let destination = source &+ pc
                instruction |= (destination & 3) << 29
                instruction |= (destination & 0x0003_FFFC) << 3
                instruction |= (0 &- (destination & 0x0002_0000)) & 0x00E0_0000
            } else {
                continue
            }
            buffer[index] = UInt8(truncatingIfNeeded: instruction)
            buffer[index + 1] = UInt8(truncatingIfNeeded: instruction >> 8)
            buffer[index + 2] = UInt8(truncatingIfNeeded: instruction >> 16)
            buffer[index + 3] = UInt8(truncatingIfNeeded: instruction >> 24)
        }
        return index
    }

    private func convertSPARC(_ buffer: UnsafeMutablePointer<UInt8>, _ size: Int) -> Int {
        var index = 0
        while index + 4 <= size {
            if (buffer[index] == 0x40 && buffer[index + 1] & 0xC0 == 0x00)
                || (buffer[index] == 0x7F && buffer[index + 1] & 0xC0 == 0xC0)
            {
                var source =
                    UInt32(buffer[index]) << 24 | UInt32(buffer[index + 1]) << 16 | UInt32(buffer[index + 2]) << 8
                    | UInt32(buffer[index + 3])
                source <<= 2
                var destination = source &- (nowPosition &+ UInt32(truncatingIfNeeded: index))
                destination >>= 2
                destination = (((0 &- ((destination >> 22) & 1)) << 22) & 0x3FFF_FFFF) | (destination & 0x3F_FFFF) | 0x4000_0000
                buffer[index] = UInt8(truncatingIfNeeded: destination >> 24)
                buffer[index + 1] = UInt8(truncatingIfNeeded: destination >> 16)
                buffer[index + 2] = UInt8(truncatingIfNeeded: destination >> 8)
                buffer[index + 3] = UInt8(truncatingIfNeeded: destination)
            }
            index += 4
        }
        return index
    }
}

/// liblzma's delta filter decoder (`delta_decoder.c`): adds each byte to the one `distance`
/// bytes before it, in place on the next decoder's output.
final class XZDeltaDecoder: LZMAChainDecoder {
    private let next: LZMAChainDecoder
    private let distance: Int
    private var position: UInt8 = 0
    private var history = [UInt8](repeating: 0, count: 256)

    init(distance: Int, next: LZMAChainDecoder) {
        self.distance = distance
        self.next = next
    }

    func decode(
        _ input: UnsafePointer<UInt8>, _ inPosition: inout Int, _ inSize: Int,
        _ output: UnsafeMutablePointer<UInt8>, _ outPosition: inout Int, _ outSize: Int
    ) -> LZMACoderStatus {
        let outStart = outPosition
        let status = next.decode(input, &inPosition, inSize, output, &outPosition, outSize)
        for index in outStart..<outPosition {
            output[index] &+= history[(distance + Int(position)) & 0xFF]
            history[Int(position)] = output[index]
            position &-= 1
        }
        return status
    }
}
