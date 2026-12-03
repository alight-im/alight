import XCTest

@testable import KCompression

/// The LZ4 block decoders (raw block, frame buffer and incremental frame) produce what decoding
/// one byte at a time produces, for every match offset and length their word-at-a-time paths
/// treat differently, with the destination exactly as large as the output and with it cut short.
final class LZ4SequenceDecodingTests: XCTestCase {
    private struct Sequence {
        var literals: [UInt8]
        var offset: Int
        var matchLength: Int
    }

    private struct Generator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9e37_79b9_7f4a_7c15
            var mixed = state
            mixed = (mixed ^ (mixed >> 30)) &* 0xbf58_476d_1ce4_e5b9
            mixed = (mixed ^ (mixed >> 27)) &* 0x94d0_49bb_1331_11eb
            return mixed ^ (mixed >> 31)
        }

        mutating func next(below bound: Int) -> Int { Int(next() % UInt64(bound)) }

        mutating func bytes(_ count: Int) -> [UInt8] {
            (0..<count).map { _ in UInt8(truncatingIfNeeded: next()) }
        }
    }

    private func appendExtension(_ value: Int, to block: inout [UInt8]) {
        var rest = value
        while rest >= 255 {
            block.append(255)
            rest -= 255
        }
        block.append(UInt8(rest))
    }

    /// An LZ4 block of `sequences` followed by a closing literal run.
    private func block(_ sequences: [Sequence], closingLiterals: [UInt8]) -> [UInt8] {
        var block = [UInt8]()
        for sequence in sequences {
            let literalNibble = min(sequence.literals.count, 15)
            let matchNibble = min(sequence.matchLength - 4, 15)
            block.append(UInt8(literalNibble << 4 | matchNibble))
            if literalNibble == 15 { appendExtension(sequence.literals.count - 15, to: &block) }
            block += sequence.literals
            block.append(UInt8(sequence.offset & 0xFF))
            block.append(UInt8(sequence.offset >> 8))
            if matchNibble == 15 { appendExtension(sequence.matchLength - 19, to: &block) }
        }
        let literalNibble = min(closingLiterals.count, 15)
        block.append(UInt8(literalNibble << 4))
        if literalNibble == 15 { appendExtension(closingLiterals.count - 15, to: &block) }
        block += closingLiterals
        return block
    }

    private func decodedByteByByte(_ sequences: [Sequence], closingLiterals: [UInt8]) -> [UInt8] {
        var output = [UInt8]()
        for sequence in sequences {
            output += sequence.literals
            for _ in 0..<sequence.matchLength { output.append(output[output.count - sequence.offset]) }
        }
        return output + closingLiterals
    }

    /// The block inside the platform's frame: one compressed block, then the end marker.
    private func frame(_ block: [UInt8], decodedCount: Int) -> [UInt8] {
        func word(_ value: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }
        return Array("bv41".utf8) + word(decodedCount) + word(block.count) + block + Array("bv4$".utf8)
    }

    private func decodedFrame(_ frame: [UInt8], capacity: Int) -> [UInt8] {
        // Poisoned first, so a byte the decoder did not write cannot pass as output.
        var output = [UInt8](repeating: 0xA5, count: capacity)
        let count = frame.withUnsafeBufferPointer { input in
            output.withUnsafeMutableBufferPointer { buffer in
                LZ4FrameBufferDecoder.decode(input.baseAddress!, count: input.count, into: buffer.baseAddress!, capacity: capacity)
            }
        }
        return Array(output.prefix(count))
    }

    /// The frame through the incremental decoder, taking its output `chunk` bytes at a time.
    private func decodedStream(_ frame: [UInt8], chunk: Int) -> [UInt8]? {
        let decoder = LZ4StreamDecoder()
        var output = [UInt8]()
        var piece = [UInt8](repeating: 0xA5, count: chunk)
        return frame.withUnsafeBufferPointer { input -> [UInt8]? in
            var nextIn = input.baseAddress!
            var availableIn = input.count
            while true {
                var availableOut = chunk
                let result = piece.withUnsafeMutableBufferPointer { buffer in
                    var nextOut = buffer.baseAddress!
                    return decoder.process(
                        availableIn: &availableIn, nextIn: &nextIn, availableOut: &availableOut, nextOut: &nextOut)
                }
                output += piece.prefix(chunk - availableOut)
                switch result {
                case .end: return output
                case .error: return nil
                case .ok: if availableOut == chunk { return nil }
                }
            }
        }
    }

    private func check(_ sequences: [Sequence], closingLiterals: [UInt8], _ label: String) throws {
        let expected = decodedByteByByte(sequences, closingLiterals: closingLiterals)
        let block = block(sequences, closingLiterals: closingLiterals)
        let frame = frame(block, decodedCount: expected.count)
        XCTAssertEqual(decodedStream(frame, chunk: 1000), expected, "stream, \(label)")
        for capacity in [expected.count, expected.count - 1, expected.count * 2 / 3, expected.count / 3] where capacity > 0 {
            let wanted = Array(expected.prefix(capacity))
            let raw = try KCompressionLZ4.decodeBlock(block[...], outputCapacity: capacity)
            XCTAssertEqual(raw, wanted, "block, \(label), capacity \(capacity) of \(expected.count)")
            XCTAssertEqual(
                decodedFrame(frame, capacity: capacity), wanted, "frame, \(label), capacity \(capacity) of \(expected.count)")
        }
    }

    func testEveryOffsetAndLengthMatchesByteByByteDecoding() throws {
        var generator = Generator(state: 0x51ed)
        let lengths = Array(4...40) + [47, 48, 49, 63, 64, 65, 80, 273, 274, 275, 530]
        for offset in Array(1...40) + [63, 64, 65, 300] {
            for matchLength in lengths {
                for literalCount in [0, 1, 7, 14, 15, 33] {
                    // Enough history for the offset, then the sequence under test in the middle
                    // of the block and again as its last match.
                    let lead = Sequence(literals: generator.bytes(max(offset, 20)), offset: 3, matchLength: 5)
                    let tested = Sequence(literals: generator.bytes(literalCount), offset: offset, matchLength: matchLength)
                    let filler = (0..<6).map { _ in
                        Sequence(literals: generator.bytes(generator.next(below: 12)), offset: 17 + generator.next(below: 3), matchLength: 6)
                    }
                    try check(
                        [lead, tested] + filler + [tested], closingLiterals: generator.bytes(5),
                        "offset \(offset) length \(matchLength) literals \(literalCount)")
                }
            }
        }
    }

    func testRandomSequencesMatchByteByByteDecoding() throws {
        var generator = Generator(state: 0xc0de)
        for trial in 0..<1500 {
            var sequences = [Sequence]()
            var produced = 0
            for _ in 0..<(1 + generator.next(below: 80)) {
                let literalCount: Int
                switch generator.next(below: 20) {
                case 0: literalCount = 15 + generator.next(below: 40)
                case 1: literalCount = 255 + generator.next(below: 300)
                default: literalCount = generator.next(below: 15)
                }
                let reachable = produced + literalCount
                if reachable == 0 { continue }
                let offset: Int
                switch generator.next(below: 4) {
                case 0: offset = 1 + generator.next(below: min(reachable, 16))
                case 1: offset = 1 + generator.next(below: min(reachable, 40))
                default: offset = 1 + generator.next(below: min(reachable, 65_535))
                }
                let matchLength: Int
                switch generator.next(below: 16) {
                case 0: matchLength = 19 + generator.next(below: 60)
                case 1: matchLength = 260 + generator.next(below: 600)
                default: matchLength = 4 + generator.next(below: 15)
                }
                sequences.append(Sequence(literals: generator.bytes(literalCount), offset: offset, matchLength: matchLength))
                produced = reachable + matchLength
            }
            try check(sequences, closingLiterals: generator.bytes(generator.next(below: 30)), "trial \(trial)")
        }
    }

    func testOffsetsBeforeTheOutputAreRefused() {
        var generator = Generator(state: 0xbad)
        for literalCount in [0, 3, 14, 20] {
            for excess in [1, 2, 40] {
                for sequencesBefore in [0, 4] {
                    var sequences = [Sequence(literals: generator.bytes(30), offset: 4, matchLength: 8)]
                    for _ in 0..<sequencesBefore {
                        sequences.append(Sequence(literals: generator.bytes(6), offset: 20, matchLength: 7))
                    }
                    let produced = sequences.reduce(0) { $0 + $1.literals.count + $1.matchLength }
                    sequences.append(
                        Sequence(literals: generator.bytes(literalCount), offset: produced + literalCount + excess, matchLength: 9))
                    for _ in sequencesBefore..<4 {
                        sequences.append(Sequence(literals: generator.bytes(6), offset: 20, matchLength: 7))
                    }
                    let closing = generator.bytes(8)
                    let block = block(sequences, closingLiterals: closing)
                    let decodedCount = sequences.reduce(closing.count) { $0 + $1.literals.count + $1.matchLength }
                    let label = "literals \(literalCount), \(excess) too far, after \(sequencesBefore) sequences"
                    XCTAssertThrowsError(try KCompressionLZ4.decodeBlock(block[...], outputCapacity: 4096), label)
                    XCTAssertEqual(decodedFrame(frame(block, decodedCount: decodedCount), capacity: decodedCount), [], label)
                    XCTAssertEqual(decodedFrame(frame(block, decodedCount: decodedCount), capacity: 4096), [], label)
                }
            }
        }
    }
}
