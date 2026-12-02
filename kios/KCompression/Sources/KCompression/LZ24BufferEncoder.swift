/// A byte-exact port of libcompression's LZ24 buffer encoder (`compression_encode_buffer` with algorithm
/// values `0xA00...0xAFF`, macOS 27).
///
/// The stream is `decodedSize: UInt32 (little endian)` followed by blocks of up to 4096 source bytes.
/// Each block is either stored (`00 00` and the raw bytes) or a run of 3-byte tokens
/// (`literals | match << 5 | distance << 10`, each field 5/5/14 bits) followed by their literals.
///
/// The encoder finds one longest match (at most 31 bytes, distance 32...16383) per position, then
/// runs an optimal parse whose per-token penalty `λ` is binary searched so that the block uses at most
/// `ceil(blockSize / level)` tokens. Lower levels therefore give smaller output; higher levels give
/// fewer, longer tokens that decode faster.
enum LZ24BufferEncoder {
    /// The levels the encoder accepts. `compression_encode_buffer` passes `algorithm & 0xFF`.
    static let levels: ClosedRange<Int> = 1...31

    /// Encodes like `compression_encode_buffer(destination, capacity, source, count, nil, algorithm)`.
    ///
    /// - Parameter algorithm: A libcompression algorithm value. Values outside `0xA00...0xAFF`, and values
    ///   whose low byte is not a valid level (`0xA00`, `0xA20...0xAFF`), encode nothing and return 0.
    /// - Returns: The number of bytes written, or 0 on failure.
    static func encode(
        _ source: UnsafePointer<UInt8>, count: Int,
        into destination: UnsafeMutablePointer<UInt8>, capacity: Int,
        algorithm: Int
    ) -> Int {
        guard algorithm ^ 0xA00 >= 0, algorithm ^ 0xA00 < 0x100 else { return 0 }
        return encode(source, count: count, into: destination, capacity: capacity, level: algorithm & 0xFF)
    }

    /// Encodes `count` bytes of `source` at `level` (1...31) into `destination`.
    ///
    /// Matches Apple's output when Apple's scratch buffer holds no previous encoder state: the platform
    /// keeps the last token penalty `λ` in a caller-provided scratch buffer and starts the next call's
    /// search from it, while its own scratch (a NULL scratch argument) always starts from 0 (SPEC.md, LZ24).
    ///
    /// - Returns: The number of bytes written (4 for empty input), or 0 when `level` is invalid, `count` does
    ///   not fit in 32 bits or `capacity` is too small.
    static func encode(
        _ source: UnsafePointer<UInt8>, count: Int,
        into destination: UnsafeMutablePointer<UInt8>, capacity: Int,
        level: Int
    ) -> Int {
        guard count >= 0, count >> 32 == 0, levels.contains(level), capacity >= 4 else { return 0 }
        let total = UInt32(count)
        storeLittleEndian(total, at: destination, byteCount: 4)
        guard total > 0 else { return 4 }
        var workspace = Workspace()
        defer { workspace.deallocate() }
        return workspace.encode(source, count: total, into: destination, capacity: capacity, level: UInt32(level))
    }

    @inline(__always)
    static func storeLittleEndian(_ value: UInt32, at pointer: UnsafeMutablePointer<UInt8>, byteCount: Int) {
        for index in 0..<byteCount { pointer[index] = UInt8(truncatingIfNeeded: value >> (8 * UInt32(index))) }
    }
}

extension LZ24BufferEncoder {
    /// One token of a parse: `literals` bytes, then a copy of `match` bytes from `distance` back.
    struct Token {
        var literals: UInt8
        var match: UInt8
        var distance: UInt16
    }

    /// The tables the encoder needs, allocated once per call (Apple's 279,532-byte scratch buffer).
    struct Workspace {
        static let blockSize = 4096
        static let maximumLength: UInt32 = 31

        /// Most recent position per 14-bit hash of 4 bytes.
        let head = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: 1 << 14)
        /// Previous position with the same hash, indexed by position & 0x3FFF.
        let chain = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: 1 << 14)
        /// Longest match per block position.
        let matchLength = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: blockSize)
        let matchDistance = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: blockSize)
        // Parse nodes 0...blockSize + 30 (the literal relaxation writes up to 31 nodes ahead).
        let cost = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: blockSize + 32)
        let literalCost = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: blockSize + 32)
        let literalRun = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: blockSize + 32)
        let tokenLiterals = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: blockSize + 32)
        let tokenMatch = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: blockSize + 32)
        let tokenDistance = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: blockSize + 32)
        /// The backward token chain of the latest parse and of the best feasible parse.
        var candidate = UnsafeMutableBufferPointer<Token>.allocate(capacity: blockSize)
        var accepted = UnsafeMutableBufferPointer<Token>.allocate(capacity: blockSize)

        func deallocate() {
            head.deallocate(); chain.deallocate(); matchLength.deallocate(); matchDistance.deallocate()
            cost.deallocate(); literalCost.deallocate(); literalRun.deallocate()
            tokenLiterals.deallocate(); tokenMatch.deallocate(); tokenDistance.deallocate()
            candidate.deallocate(); accepted.deallocate()
        }

        @inline(__always)
        static func hash(_ pointer: UnsafePointer<UInt8>) -> Int {
            let word = UnsafeRawPointer(pointer).loadUnaligned(as: UInt32.self)
            return Int((UInt32(littleEndian: word) &* 0x9E37_79B1) >> 18)
        }

        mutating func encode(
            _ source: UnsafePointer<UInt8>, count total: UInt32,
            into destination: UnsafeMutablePointer<UInt8>, capacity: Int, level: UInt32
        ) -> Int {
            let destinationEnd = destination + capacity
            var output = destination + 4
            var lambdaState: UInt32 = 0
            var position: UInt32 = 0
            var remaining = total
            while remaining > 0 {
                let block = min(remaining, UInt32(Self.blockSize))
                if position & 0x7FFF_FFFF == 0 {
                    let fill = UInt32(truncatingIfNeeded: (position >> 24) &- 2) & 0xFF
                    head.update(repeating: fill &* 0x0101_0101)
                }
                findMatches(source, count: total, from: position, block: block)
                guard let (lambda, size, tokenCount) = searchParse(block: block, level: level, initialLambda: lambdaState)
                else { return 0 }
                lambdaState = lambda

                let left = destinationEnd - output
                if size >= block + 2 {
                    guard left >= Int(block) + 2 else { return 0 }
                    output[0] = 0
                    output[1] = 0
                    (output + 2).update(from: source + Int(position), count: Int(block))
                    output += 2 + Int(block)
                } else {
                    guard left >= Int(size) + 1 else { return 0 }
                    var offset = Int(position)
                    for index in stride(from: tokenCount - 1, through: 0, by: -1) {
                        let token = accepted[index]
                        let word = UInt32(token.literals) | UInt32(token.match) << 5 | UInt32(token.distance) << 10
                        LZ24BufferEncoder.storeLittleEndian(word, at: output, byteCount: 3)
                        output += 3
                        output.update(from: source + offset, count: Int(token.literals))
                        output += Int(token.literals)
                        offset += Int(token.literals) + Int(token.match)
                    }
                }
                position += block
                remaining -= block
            }
            return output - destination
        }

        /// Stores the longest match (up to 31 bytes, 64 chain candidates) for every position of the block.
        /// Positions enter the hash chains 31 bytes late, so every distance is at least 32.
        func findMatches(_ source: UnsafePointer<UInt8>, count total: UInt32, from start: UInt32, block: UInt32) {
            let end = start + block
            var i = start
            while i != end {
                let slot = Int(i & 0xFFF)
                matchLength[slot] = 0
                let available = total - i
                if available >= 4 {
                    var candidate = head[Self.hash(source + Int(i))]
                    var distance = i &- candidate
                    if distance >> 14 == 0 {
                        var best: UInt32 = 0
                        var steps = 63
                        while true {
                            let length = Self.matchLength(source, at: i, candidate: candidate, available: available)
                            if length > best {
                                matchLength[slot] = UInt8(length)
                                matchDistance[slot] = UInt16(distance)
                                best = length
                                if length == Self.maximumLength { break }
                            }
                            candidate = chain[Int(candidate & 0x3FFF)]
                            distance = i &- candidate
                            if distance >> 14 != 0 || steps == 0 { break }
                            steps -= 1
                        }
                        if end - i < best { matchLength[slot] = UInt8(end - i) }
                    }
                    if i >= 31 {
                        let inserted = i - 31
                        let h = Self.hash(source + Int(inserted))
                        chain[Int(inserted & 0x3FFF)] = head[h]
                        head[h] = inserted
                    }
                }
                i += 1
            }
        }

        /// The common prefix length of `source[i...]` and `source[candidate...]`, capped at 31 and at the input end.
        @inline(__always)
        static func matchLength(_ source: UnsafePointer<UInt8>, at i: UInt32, candidate: UInt32, available: UInt32) -> UInt32 {
            let limit = min(available, maximumLength)
            let a = source + Int(i), b = source + Int(candidate)
            var length: UInt32 = 0
            if limit >= 8 {
                while length + 8 <= limit {
                    let x = UnsafeRawPointer(a + Int(length)).loadUnaligned(as: UInt64.self)
                    let y = UnsafeRawPointer(b + Int(length)).loadUnaligned(as: UInt64.self)
                    let difference = UInt64(littleEndian: x) ^ UInt64(littleEndian: y)
                    if difference != 0 { return length + UInt32(difference.trailingZeroBitCount >> 3) }
                    length += 8
                }
            }
            while length < limit, a[Int(length)] == b[Int(length)] { length += 1 }
            return length
        }

        /// Binary searches `λ` in 0...127 for the cheapest parse with at most `ceil(block / level)` tokens.
        /// Returns the final `λ` (Apple's saved state), the encoded size and the token count of the accepted
        /// parse (left reversed in `accepted`), or `nil` where Apple traps.
        mutating func searchParse(block: UInt32, level: UInt32, initialLambda: UInt32) -> (UInt32, UInt32, Int)? {
            var low: UInt32 = 0, high: UInt32 = 0x80, lambda = initialLambda
            var acceptedSize: UInt32 = 0, acceptedCount = 0
            let budget = level - 1 + block
            while low < high {
                parse(block: block, lambda: lambda)
                guard let (size, tokenCount) = traceBack(block: block) else { return nil }
                if UInt32(tokenCount) * level > budget {
                    low = lambda + 1
                    if lambda == initialLambda {
                        lambda = 2 * lambda + 1
                        if low + high > 2 * lambda { continue }
                    }
                    lambda = (high + low) >> 1
                } else {
                    swap(&candidate, &accepted)
                    acceptedSize = size
                    acceptedCount = tokenCount
                    let next = (lambda + low) >> 1
                    high = lambda
                    lambda = next
                }
            }
            guard low < 0x80 else { return nil }
            return (low, acceptedSize, acceptedCount)
        }

        /// Fills the parse nodes for one `λ`. Costs count 4 per output byte plus `λ` per token start,
        /// with ties and update order exactly as Apple's loop.
        func parse(block: UInt32, lambda: UInt32) {
            let nodeCount = Int(block) + 31
            UnsafeMutableBufferPointer(rebasing: cost[..<nodeCount]).update(repeating: .max)
            UnsafeMutableBufferPointer(rebasing: literalCost[..<nodeCount]).update(repeating: .max)
            UnsafeMutableBufferPointer(rebasing: literalRun[..<nodeCount]).update(repeating: 0xFF)
            UnsafeMutableBufferPointer(rebasing: tokenLiterals[..<nodeCount]).update(repeating: 0xFF)
            UnsafeMutableBufferPointer(rebasing: tokenMatch[..<nodeCount]).update(repeating: 0xFF)
            UnsafeMutableBufferPointer(rebasing: tokenDistance[..<nodeCount]).update(repeating: 0xFFFF)
            cost[0] = 0
            literalCost[0] = 0x8000_0000
            tokenLiterals[0] = 0
            literalRun[0] = 31
            var current: UInt32 = 0
            var j = 0
            let end = Int(block)
            while true {
                let pendingCost = literalCost[j]
                if current > pendingCost {
                    cost[j] = pendingCost
                    tokenLiterals[j] = literalRun[j]
                    tokenMatch[j] = 0
                    tokenDistance[j] = 0
                    current = pendingCost
                }
                if j == end { break }
                let run = literalRun[j]
                if run != 31 {
                    let extended = pendingCost &+ 4
                    if literalCost[j + 1] > extended {
                        literalCost[j + 1] = extended
                        literalRun[j + 1] = run &+ 1
                    }
                }
                var started = lambda &+ 0x88 &+ current
                var k = 31
                while k != 0, literalCost[j + k] > started {
                    literalCost[j + k] = started
                    literalRun[j + k] = UInt8(k)
                    started &-= 4
                    k -= 1
                }
                let length = Int(matchLength[j])
                let distance = matchDistance[j]
                let target = j + length
                var targetCost = cost[target]
                let afterLiterals = pendingCost &+ lambda
                if targetCost > afterLiterals {
                    cost[target] = afterLiterals
                    tokenLiterals[target] = run
                    tokenMatch[target] = UInt8(length)
                    tokenDistance[target] = distance
                    current = cost[j]
                    targetCost = afterLiterals
                }
                let matchOnly = lambda &+ 12 &+ current
                if targetCost > matchOnly {
                    cost[target] = matchOnly
                    tokenLiterals[target] = 0
                    tokenMatch[target] = UInt8(length)
                    tokenDistance[target] = distance
                }
                j += 1
                current = cost[j]
            }
        }

        /// Walks the parse back from the block end into `candidate` (last token first).
        /// Returns the encoded size and the token count, or `nil` where Apple would trap or loop forever.
        func traceBack(block: UInt32) -> (UInt32, Int)? {
            var k = Int(block), size: UInt32 = 0, count = 0
            while k != 0 {
                let literals = tokenLiterals[k], match = tokenMatch[k]
                let step = Int(literals) + Int(match)
                guard step > 0, step <= k, count < Self.blockSize else { return nil }
                candidate[count] = Token(literals: literals, match: match, distance: tokenDistance[k])
                count += 1
                size += UInt32(literals) + 3
                k -= step
            }
            return (size, count)
        }
    }
}
