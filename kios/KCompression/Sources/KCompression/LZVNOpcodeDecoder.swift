/// The platform's resumable LZVN opcode decoder (`lzvnDecode`): the open-source `lzvn_decode`
/// with result codes, working on offsets into one buffer that holds the input region below the
/// output region, as the platform's stream states do. A match-only opcode reuses the previous
/// distance unchecked, so on damaged input a match may read below the output region; with this
/// layout it reads the input region there, exactly like the platform.
struct LZVNOpcodeDecoder {
    enum Result {
        /// The end-of-stream opcode was decoded.
        case endOfStream
        /// An opcode, or a literal with one byte of the next opcode, is not wholly present.
        case sourceTruncated
        /// The output region filled; a split literal or match is saved and resumed.
        case destinationFull
        /// An undefined opcode or a literal-and-match distance of zero or before the output start.
        case invalid
    }

    private enum Opcode {
        case smallDistance, mediumDistance, largeDistance, previousDistance
        case smallMatch, largeMatch, smallLiteral, largeLiteral, nop, endOfStream, undefined
    }

    /// `opcodeKinds` in permanent storage, read without bounds checks.
    nonisolated(unsafe) private static let opcodes: UnsafePointer<Opcode> = {
        let table = UnsafeMutablePointer<Opcode>.allocate(capacity: 256)
        table.initialize(from: opcodeKinds, count: 256)
        return UnsafePointer(table)
    }()

    private static let opcodeKinds: [Opcode] = (0..<256).map { op -> Opcode in
        switch op {
        case 0x06: return .endOfStream
        case 0x0E, 0x16: return .nop
        case 0x70...0x7F, 0xD0...0xDF: return .undefined
        case 0xA0...0xBF: return .mediumDistance
        case 0xE0: return .largeLiteral
        case 0xE1...0xEF: return .smallLiteral
        case 0xF0: return .largeMatch
        case 0xF1...0xFF: return .smallMatch
        default:
            switch op & 7 {
            case 7: return .largeDistance
            case 6: return op < 0x40 ? .undefined : .previousDistance
            default: return .smallDistance
            }
        }
    }

    var src = 0
    var srcEnd = 0
    var dst = 0
    var dstBegin = 0
    var dstEnd = 0
    var pendingLiteral = 0
    var pendingMatch = 0
    var pendingDistance = 0
    var previousDistance = 0
    var endOfStream = false
    /// The furthest output offset written. It passes `dst` where the platform's word-wide copies
    /// overshoot the bytes an opcode produces, and when the decoder stops on a truncated opcode and
    /// rolls back to the previous one, whose bytes stay written.
    var written = 0

    @inline(__always)
    private static func copyWord(_ target: UnsafeMutablePointer<UInt8>, _ source: UnsafePointer<UInt8>) {
        UnsafeMutableRawPointer(target).storeBytes(of: UnsafeRawPointer(source).loadUnaligned(as: UInt64.self), as: UInt64.self)
    }

    /// Copies `count` bytes from `distance` back, as a byte-by-byte copy would: whole words when
    /// a word never overlaps its source, otherwise byte by byte for the first eight and then
    /// whole words from a whole number of periods back; trailing bytes one at a time.
    @inline(__always)
    private static func copyBack(_ target: UnsafeMutablePointer<UInt8>, distance: Int, count: Int) {
        // A zero distance (a match-only opcode before any distance) copies each byte onto itself.
        guard distance != 0 else { return }
        var index = 0
        if distance >= 8 {
            while index &+ 8 <= count {
                copyWord(target + index, target + (index &- distance))
                index &+= 8
            }
        } else if count >= 16 {
            while index < 8 {
                target[index] = target[index &- distance]
                index &+= 1
            }
            let period = distance &* ((8 &+ distance &- 1) / distance)
            while index &+ 8 <= count {
                copyWord(target + index, target + (index &- period))
                index &+= 8
            }
        }
        while index < count {
            target[index] = target[index &- distance]
            index &+= 1
        }
    }

    /// Decodes from `src` to `srcEnd` into `dst` up to `dstEnd`, all offsets into `base`.
    mutating func decode(_ base: UnsafeMutablePointer<UInt8>) -> Result {
        let opcodes = Self.opcodes
        var srcLength = srcEnd - src
        var dstLength = dstEnd - dst
        if srcLength == 0 || dstLength == 0 { return .sourceTruncated }
        var s = src
        var d = dst
        // The resume point (the last opcode's start) and the furthest byte written are kept in
        // locals and stored when the call returns.
        var committedSrc = src
        var committedDst = dst
        var committedDistance = previousDistance
        var highest = written
        defer {
            src = committedSrc
            dst = committedDst
            previousDistance = committedDistance
            written = Swift.max(highest, d, committedDst)
        }
        var distance = previousDistance
        var literal = 0
        var match = 0
        var opcodeLength = 0

        enum Step { case dispatch, copyLiteralAndMatch, copyMatch, copyLiteral }
        var step = Step.dispatch

        if pendingLiteral != 0 {
            literal = pendingLiteral
            match = pendingMatch
            distance = pendingDistance
            pendingLiteral = 0
            pendingMatch = 0
            pendingDistance = 0
            step = match != 0 ? .copyLiteralAndMatch : .copyLiteral
        } else if pendingMatch != 0 {
            match = pendingMatch
            distance = pendingDistance
            pendingMatch = 0
            pendingDistance = 0
            step = .copyMatch
        }

        // Fast loop: with at least `margin` bytes of input and output left at an opcode's start, no
        // opcode can run short of either, so the careful steps' truncation and full-destination
        // branches cannot fire and each opcode is decoded and copied in one place. The copies, the
        // furthest byte written and the resume points are exactly the careful steps'.
        let margin = 320
        if step == .dispatch {
            fast: while srcLength >= margin && dstLength >= margin {
                let opcode = Int(base[s])
                let kind = opcodes[opcode]
                var literalCount = 0
                var matchCount = 0
                var length = 0
                switch kind {
                case .smallDistance:
                    literalCount = opcode &>> 6
                    matchCount = ((opcode &>> 3) & 7) &+ 3
                    distance = (opcode & 7) &<< 8 | Int(base[s &+ 1])
                    length = 2
                case .mediumDistance:
                    literalCount = (opcode &>> 3) & 3
                    let word = Int(base[s &+ 1]) | Int(base[s &+ 2]) &<< 8
                    matchCount = ((opcode & 7) &<< 2 | (word & 3)) &+ 3
                    distance = word &>> 2
                    length = 3
                case .largeDistance:
                    literalCount = opcode &>> 6
                    matchCount = ((opcode &>> 3) & 7) &+ 3
                    distance = Int(base[s &+ 1]) | Int(base[s &+ 2]) &<< 8
                    length = 3
                case .previousDistance:
                    literalCount = opcode &>> 6
                    matchCount = ((opcode &>> 3) & 7) &+ 3
                    length = 1
                case .smallMatch, .largeMatch:
                    committedSrc = s
                    committedDst = d
                    committedDistance = distance
                    let small = kind == .smallMatch
                    match = small ? opcode & 0xF : Int(base[s &+ 1]) &+ 16
                    s &+= small ? 1 : 2
                    srcLength &-= small ? 1 : 2
                    let copied = distance >= 8 ? (match &+ 7) & ~7 : match
                    Self.copyBack(base + d, distance: distance, count: copied)
                    highest = Swift.max(highest, d &+ copied)
                    d &+= match
                    dstLength &-= match
                    continue fast
                case .smallLiteral, .largeLiteral:
                    committedSrc = s
                    committedDst = d
                    committedDistance = distance
                    let small = kind == .smallLiteral
                    literal = small ? opcode & 0xF : Int(base[s &+ 1]) &+ 16
                    let skip = small ? 1 : 2
                    s &+= skip
                    srcLength &-= skip
                    let copied = (literal &+ 7) & ~7
                    var index = 0
                    while index < copied {
                        Self.copyWord(base + (d &+ index), base + (s &+ index))
                        index &+= 8
                    }
                    highest = Swift.max(highest, d &+ copied)
                    d &+= literal
                    dstLength &-= literal
                    s &+= literal
                    srcLength &-= literal
                    continue fast
                case .nop:
                    committedSrc = s
                    committedDst = d
                    committedDistance = distance
                    s &+= 1
                    srcLength &-= 1
                    continue fast
                case .endOfStream, .undefined:
                    break fast
                }
                // A literal of up to three bytes and a match.
                committedSrc = s
                committedDst = d
                committedDistance = distance
                s &+= length
                srcLength &-= length
                UnsafeMutableRawPointer(base + d).storeBytes(
                    of: UnsafeRawPointer(base + s).loadUnaligned(as: UInt32.self), as: UInt32.self)
                highest = Swift.max(highest, d &+ 4)
                d &+= literalCount
                s &+= literalCount
                if distance == 0 || distance &- 1 >= d &- dstBegin { return .invalid }
                dstLength &-= literalCount
                srcLength &-= literalCount
                match = matchCount
                literal = literalCount
                let copied = distance >= 8 ? (match &+ 7) & ~7 : match
                Self.copyBack(base + d, distance: distance, count: copied)
                highest = Swift.max(highest, d &+ copied)
                d &+= match
                dstLength &-= match
            }
        }

        while true {
            if step == .dispatch {
                let opcode = Int(base[s])
                let kind = opcodes[opcode]
                if kind != .endOfStream && kind != .undefined {
                    committedSrc = s
                    committedDst = d
                    committedDistance = distance
                }
                switch kind {
                case .smallDistance:
                    literal = opcode &>> 6
                    if srcLength <= literal &+ 2 { return .sourceTruncated }
                    match = ((opcode &>> 3) & 7) &+ 3
                    distance = (opcode & 7) &<< 8 | Int(base[s &+ 1])
                    opcodeLength = 2
                    step = .copyLiteralAndMatch
                case .mediumDistance:
                    literal = (opcode &>> 3) & 3
                    if srcLength <= literal &+ 3 { return .sourceTruncated }
                    let word = Int(base[s &+ 1]) | Int(base[s &+ 2]) &<< 8
                    match = ((opcode & 7) &<< 2 | (word & 3)) &+ 3
                    distance = word &>> 2
                    opcodeLength = 3
                    step = .copyLiteralAndMatch
                case .largeDistance:
                    literal = opcode &>> 6
                    if srcLength <= literal &+ 3 { return .sourceTruncated }
                    match = ((opcode &>> 3) & 7) &+ 3
                    distance = Int(base[s &+ 1]) | Int(base[s &+ 2]) &<< 8
                    opcodeLength = 3
                    step = .copyLiteralAndMatch
                case .previousDistance:
                    literal = opcode &>> 6
                    match = ((opcode &>> 3) & 7) &+ 3
                    opcodeLength = 1
                    if srcLength <= literal &+ 1 { return .sourceTruncated }
                    step = .copyLiteralAndMatch
                case .smallMatch:
                    if srcLength < 2 { return .sourceTruncated }
                    match = opcode & 0xF
                    s &+= 1
                    srcLength &-= 1
                    step = .copyMatch
                case .largeMatch:
                    if srcLength < 3 { return .sourceTruncated }
                    match = Int(base[s &+ 1]) &+ 16
                    s &+= 2
                    srcLength &-= 2
                    step = .copyMatch
                case .smallLiteral:
                    literal = opcode & 0xF
                    opcodeLength = 1
                    step = .copyLiteral
                case .largeLiteral:
                    if srcLength < 3 { return .sourceTruncated }
                    literal = Int(base[s &+ 1]) &+ 16
                    opcodeLength = 2
                    step = .copyLiteral
                case .nop:
                    if srcLength < 2 { return .sourceTruncated }
                    s &+= 1
                    srcLength &-= 1
                    continue
                case .endOfStream:
                    if srcLength < 8 { return .sourceTruncated }
                    endOfStream = true
                    committedSrc = s &+ 8
                    committedDst = d
                    committedDistance = distance
                    return .endOfStream
                case .undefined:
                    return .invalid
                }
            }
            switch step {
            case .copyLiteralAndMatch:
                s &+= opcodeLength
                srcLength &-= opcodeLength
                if !(dstLength >= 4 && srcLength >= 4) && literal > dstLength {
                    (base + d).update(from: base + s, count: dstLength)
                    committedSrc = s &+ dstLength
                    committedDst = d &+ dstLength
                    pendingLiteral = literal &- dstLength
                    pendingMatch = match
                    pendingDistance = distance
                    return .destinationFull
                }
                if dstLength >= 4 && srcLength >= 4 {
                    // The platform stores the (at most 3) literal bytes as one 4-byte word.
                    UnsafeMutableRawPointer(base + d).storeBytes(
                        of: UnsafeRawPointer(base + s).loadUnaligned(as: UInt32.self), as: UInt32.self)
                    highest = Swift.max(highest, d &+ 4)
                } else {
                    for index in 0..<literal { base[d &+ index] = base[s &+ index] }
                }
                d &+= literal
                s &+= literal
                if distance == 0 || distance &- 1 >= d &- dstBegin { return .invalid }
                dstLength &-= literal
                srcLength &-= literal
                fallthrough
            case .copyMatch:
                if match > dstLength {
                    Self.copyBack(base + d, distance: distance, count: dstLength)
                    committedSrc = s
                    committedDst = d &+ dstLength
                    pendingLiteral = 0
                    pendingMatch = match &- dstLength
                    pendingDistance = distance
                    return .destinationFull
                }
                // With room to spare and no overlap within a word, the platform copies whole
                // 8-byte words, writing up to 7 bytes past the match.
                let copied = dstLength >= match &+ 7 && distance >= 8 ? (match &+ 7) & ~7 : match
                Self.copyBack(base + d, distance: distance, count: copied)
                highest = Swift.max(highest, d &+ copied)
                d &+= match
                dstLength &-= match
            case .copyLiteral:
                if srcLength <= opcodeLength &+ literal { return .sourceTruncated }
                s &+= opcodeLength
                srcLength &-= opcodeLength
                if literal > dstLength {
                    (base + d).update(from: base + s, count: dstLength)
                    committedSrc = s &+ dstLength
                    committedDst = d &+ dstLength
                    pendingLiteral = literal &- dstLength
                    pendingMatch = 0
                    pendingDistance = distance
                    return .destinationFull
                }
                // As for matches, a literal with room on both sides is copied in whole 8-byte words.
                if dstLength >= literal &+ 7 && srcLength >= literal &+ 7 {
                    let copied = (literal &+ 7) & ~7
                    var index = 0
                    while index < copied {
                        Self.copyWord(base + (d &+ index), base + (s &+ index))
                        index &+= 8
                    }
                    highest = Swift.max(highest, d &+ copied)
                } else {
                    (base + d).update(from: base + s, count: literal)
                    highest = Swift.max(highest, d &+ literal)
                }
                d &+= literal
                dstLength &-= literal
                s &+= literal
                srcLength &-= literal
            case .dispatch:
                break
            }
            step = .dispatch
        }
    }
}
