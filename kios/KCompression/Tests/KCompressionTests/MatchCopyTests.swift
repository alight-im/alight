import XCTest

@testable import KCompression

/// The word-at-a-time copies give the buffer a byte-by-byte copy gives, and leave every byte
/// outside the copied range alone.
final class MatchCopyTests: XCTestCase {
    private func seededBytes(_ count: Int) -> [UInt8] {
        (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 131 &+ $0 / 7 &+ 17) }
    }

    func testRepeatingMatchCopyMatchesByteByByteCopy() {
        let start = 48
        for offset in 1...start {
            for length in 0...90 {
                var expected = seededBytes(start + length + 24)
                var actual = expected
                for index in 0..<length { expected[start + index] = expected[start + index - offset] }
                actual.withUnsafeMutableBufferPointer { buffer in
                    RepeatingMatchCopy.copy(to: buffer.baseAddress! + start, offset: offset, length: length)
                }
                XCTAssertEqual(actual, expected, "offset \(offset) length \(length)")
            }
        }
    }

    func testExactCopyMatchesByteByByteCopy() {
        let source = seededBytes(64)
        for sourceStart in [0, 3] {
            for length in 0...48 {
                var expected = [UInt8](repeating: 0xA5, count: length + 32)
                var actual = expected
                for index in 0..<length { expected[16 + index] = source[sourceStart + index] }
                source.withUnsafeBufferPointer { input in
                    actual.withUnsafeMutableBufferPointer { output in
                        ExactCopy.copy(
                            from: input.baseAddress! + sourceStart, to: output.baseAddress! + 16, count: length)
                    }
                }
                XCTAssertEqual(actual, expected, "length \(length)")
            }
        }
    }

    /// A source range that starts inside the target range, or the other way round, copies as
    /// if through a temporary.
    func testExactCopyAllowsOverlappingRanges() {
        for length in 0...40 {
            for shift in 1...6 {
                let original = seededBytes(length + 2 * shift + 8)
                var forward = original
                var backward = original
                forward.withUnsafeMutableBufferPointer { buffer in
                    let base = buffer.baseAddress!
                    ExactCopy.copy(from: UnsafePointer(base), to: base + shift, count: length)
                }
                backward.withUnsafeMutableBufferPointer { buffer in
                    let base = buffer.baseAddress!
                    ExactCopy.copy(from: UnsafePointer(base + shift), to: base, count: length)
                }
                var expectedForward = original
                var expectedBackward = original
                for index in 0..<length {
                    expectedForward[shift + index] = original[index]
                    expectedBackward[index] = original[shift + index]
                }
                XCTAssertEqual(forward, expectedForward, "forward length \(length) shift \(shift)")
                XCTAssertEqual(backward, expectedBackward, "backward length \(length) shift \(shift)")
            }
        }
    }

    /// A match copied with the overrunning copies holds what a byte-by-byte copy writes, and
    /// nothing changes before the match or more than 32 bytes past it.
    func testOverrunningMatchCopiesMatchByteByByteCopy() {
        let start = 80
        let overrun = 32
        for offset in 1...start {
            for length in Array(0...100) + [127, 128, 129, 200, 257] {
                var expected = seededBytes(start + length + overrun + 16)
                var actual = expected
                for index in 0..<length { expected[start + index] = expected[start + index - offset] }
                actual.withUnsafeMutableBufferPointer { buffer in
                    let target = buffer.baseAddress! + start
                    if offset >= 16 {
                        let match = UnsafePointer(target - offset)
                        OverrunningCopy.copy16(from: match, to: target)
                        OverrunningCopy.copy16(from: match + 16, to: target + 16)
                        if length > 32 { OverrunningCopy.copyFarMatchTail(from: match, to: target, offset: offset, length: length) }
                    } else {
                        OverrunningCopy.copyNearMatchHead(to: target, offset: offset)
                        if length > OverrunningCopy.nearMatchHead {
                            OverrunningCopy.copyNearMatchTail(to: target, offset: offset, length: length)
                        }
                    }
                }
                XCTAssertTrue(actual[..<(start + length)] == expected[..<(start + length)], "offset \(offset) length \(length)")
                XCTAssertTrue(
                    actual[(start + length + overrun)...] == expected[(start + length + overrun)...],
                    "offset \(offset) length \(length): wrote more than \(overrun) bytes past the match")
            }
        }
    }
}
