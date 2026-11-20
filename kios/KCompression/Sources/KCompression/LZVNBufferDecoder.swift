/// The platform's LZVN buffer decoder (`lzvn_decode_buffer` in libcompression), behind
/// `compression_decode_buffer` for 0x900 and 0x901.
///
/// It is a jump-table decoder that keeps 8 bytes of slack at both ends:
///
/// - Every opcode, once its literal bytes are skipped, must leave at least 8 input bytes; otherwise
///   the call fails and returns 0. Input shorter than 8 bytes always fails, and so does a stream cut
///   anywhere before its end-of-stream opcode (0x06 followed by padding).
/// - The end-of-stream opcode returns the number of bytes written. Undefined opcodes (0x1E, 0x26,
///   0x2E, 0x36, 0x3E, 0x70-0x7F, 0xD0-0xDF) return 0.
/// - A match whose source lies before the destination start returns 0, as does a zero distance
///   (no previous distance).
/// - Near the end of the destination the decoder copies byte by byte. Filling the destination
///   returns its full size, the decoded prefix that fits, rather than failing.
///
/// The platform copies in 8-byte words where there is room and so writes past its position. Only
/// the bytes it reports are reproduced here.
enum LZVNBufferDecoder {
    /// Opcode classes, one byte per opcode, indexed without bounds checks.
    nonisolated(unsafe) private static let classes: UnsafePointer<LZVNBufferOpcode> = {
        let table = UnsafeMutablePointer<LZVNBufferOpcode>.allocate(capacity: 256)
        for opcode in 0..<256 { (table + opcode).initialize(to: LZVNBufferOpcode(opcode)) }
        return UnsafePointer(table)
    }()

    @inline(__always)
    private static func copyWord(_ target: UnsafeMutablePointer<UInt8>, _ source: UnsafePointer<UInt8>) {
        UnsafeMutableRawPointer(target).storeBytes(of: UnsafeRawPointer(source).loadUnaligned(as: UInt64.self), as: UInt64.self)
    }

    static func decode(
        _ source: UnsafePointer<UInt8>, count: Int, into destination: UnsafeMutablePointer<UInt8>, capacity: Int
    ) -> Int {
        guard capacity > 0 else { return 0 }
        let sourceLimit = count &- 8
        let destinationLimit = capacity &- 8
        let classes = Self.classes
        var src = 0
        var dst = 0
        var distance = 0
        if src > sourceLimit { return 0 }

        while true {
            let opcode = Int(source[src])
            let byte1 = Int(source[src &+ 1])
            let byte2 = Int(source[src &+ 2])
            var literalStart = 0
            var literalLength = 0
            var matchLength = 0
            switch classes[opcode] {
            case .endOfStream:
                return dst
            case .undefined:
                return 0
            case .nop:
                src &+= 1
                if src > sourceLimit { return 0 }
                continue
            case .smallDistance:
                literalLength = (opcode >> 6) & 3
                literalStart = src &+ 2
                distance = (opcode & 7) << 8 | byte1
                matchLength = ((opcode >> 3) & 7) &+ 3
            case .previousDistance:
                literalLength = (opcode >> 6) & 3
                literalStart = src &+ 1
                matchLength = ((opcode >> 3) & 7) &+ 3
            case .largeDistance:
                literalLength = (opcode >> 6) & 3
                literalStart = src &+ 3
                distance = byte1 | byte2 << 8
                matchLength = ((opcode >> 3) & 7) &+ 3
            case .mediumDistance:
                literalLength = (opcode >> 3) & 3
                literalStart = src &+ 3
                matchLength = ((opcode & 7) << 2 | (byte1 & 3)) &+ 3
                distance = byte1 >> 2 | byte2 << 6
            case .smallMatch, .largeMatch:
                let isSmall = opcode != 0xF0
                src &+= isSmall ? 1 : 2
                if src > sourceLimit { return 0 }
                let length = isSmall ? opcode & 0xF : byte1 &+ 16
                if let result = copyMatch(destination, &dst, length: length, distance: distance, capacity: capacity) {
                    return result
                }
                continue
            case .smallLiteral, .largeLiteral:
                let isSmall = opcode != 0xE0
                let length = isSmall ? opcode & 0xF : byte1 &+ 16
                let start = src &+ (isSmall ? 1 : 2)
                src = start &+ length
                if src > sourceLimit { return 0 }
                if dst &+ length > destinationLimit {
                    for index in 0..<length {
                        destination[dst] = source[start &+ index]
                        dst &+= 1
                        if dst >= capacity { return capacity }
                    }
                } else {
                    // At least 8 bytes follow on both sides, so whole words may overhang.
                    var index = 0
                    while index < length {
                        copyWord(destination + (dst &+ index), source + (start &+ index))
                        index &+= 8
                    }
                    dst &+= length
                }
                continue
            }
            // A literal of up to three bytes followed by a match.
            src = literalStart &+ literalLength
            if src > sourceLimit { return 0 }
            if dst &+ literalLength >= destinationLimit {
                for index in 0..<literalLength {
                    destination[dst] = source[literalStart &+ index]
                    dst &+= 1
                    if dst >= capacity { return capacity }
                }
                if dst &- distance < 0 || distance == 0 { return 0 }
                for _ in 0..<matchLength {
                    destination[dst] = destination[dst &- distance]
                    dst &+= 1
                    if dst >= capacity { return capacity }
                }
                continue
            }
            copyWord(destination + dst, source + literalStart)
            dst &+= literalLength
            if let result = copyMatch(destination, &dst, length: matchLength, distance: distance, capacity: capacity) {
                return result
            }
        }
    }

    /// Copies a match: in whole words when it ends at least 8 bytes before the capacity, byte by
    /// byte (stopping at a full destination) otherwise. Returns a final result (0 for a bad
    /// distance, `capacity` when full) or nil to go on.
    @inline(__always)
    private static func copyMatch(
        _ destination: UnsafeMutablePointer<UInt8>, _ dst: inout Int, length: Int, distance: Int, capacity: Int
    ) -> Int? {
        if dst &- distance < 0 { return 0 }
        let target = destination + dst
        if distance >= 8, capacity &- 8 >= dst &+ length {
            var index = 0
            while index < length {
                copyWord(target + index, target + (index &- distance))
                index &+= 8
            }
            dst &+= length
            return nil
        }
        if distance == 0 { return 0 }
        if capacity &- 8 >= dst &+ length {
            // Overlapping: after the first eight bytes, a whole number of periods back holds
            // the same bytes.
            for index in 0..<min(length, 8) { target[index] = target[index &- distance] }
            let period = distance &* ((8 &+ distance &- 1) / distance)
            var index = 8
            while index < length {
                copyWord(target + index, target + (index &- period))
                index &+= 8
            }
            dst &+= length
            return nil
        }
        for _ in 0..<length {
            destination[dst] = destination[dst &- distance]
            dst &+= 1
            if dst >= capacity { return capacity }
        }
        return nil
    }
}

/// The opcode classes of `lzvn_decode_buffer`'s jump table.
private enum LZVNBufferOpcode {
    case smallDistance
    case previousDistance
    case largeDistance
    case mediumDistance
    case smallMatch
    case largeMatch
    case smallLiteral
    case largeLiteral
    case nop
    case endOfStream
    case undefined

    init(_ opcode: Int) {
        switch opcode {
        case 0x06: self = .endOfStream
        case 0x0E, 0x16: self = .nop
        case 0x1E, 0x26, 0x2E, 0x36, 0x3E, 0x70...0x7F, 0xD0...0xDF: self = .undefined
        case 0xA0...0xBF: self = .mediumDistance
        case 0xE0: self = .largeLiteral
        case 0xE1...0xEF: self = .smallLiteral
        case 0xF0: self = .largeMatch
        case 0xF1...0xFF: self = .smallMatch
        default:
            switch opcode & 7 {
            case 6: self = .previousDistance
            case 7: self = .largeDistance
            default: self = .smallDistance
            }
        }
    }
}
