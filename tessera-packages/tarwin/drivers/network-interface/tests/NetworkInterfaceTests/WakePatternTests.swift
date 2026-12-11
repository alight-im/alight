import NetworkInterface
import XCTest

final class WakePatternTests: XCTestCase {
  private func refusal(
    offset: Int, mask: [UInt8], pattern: [UInt8], file: StaticString = #filePath,
    line: UInt = #line
  ) -> NetworkWakePatternRefusal? {
    guard case .failure(let refusal) = NetworkWakePattern.validate(
      offset: offset, mask: mask, pattern: pattern)
    else {
      XCTFail("wake pattern unexpectedly passed", file: file, line: line)
      return nil
    }
    return refusal
  }

  func testMalformedPatternEvidenceIsRefusedBeforeProgramming() {
    XCTAssertEqual(refusal(offset: -1, mask: [0xff], pattern: [0]), .negativeOffset(-1))
    XCTAssertEqual(refusal(offset: 0, mask: [], pattern: []), .emptyPattern)
    XCTAssertEqual(
      refusal(offset: 0, mask: [0xff], pattern: [0, 0]), .maskLengthMismatch(mask: 1, pattern: 2))
    XCTAssertEqual(
      refusal(
        offset: 0, mask: [UInt8](repeating: 0xff, count: 129),
        pattern: [UInt8](repeating: 0, count: 129)),
      .patternAboveMaximum(129))
    XCTAssertEqual(refusal(offset: 0, mask: [0, 0], pattern: [0, 0]), .noSignificantMaskBits)
    XCTAssertEqual(refusal(offset: 0, mask: [0xf0], pattern: [0x01]), .bitsOutsideMask)
    XCTAssertNil(NetworkWakePattern(offset: 0, mask: [0xf0], pattern: [0x01]))
  }

  func testMaskedBitsMatchAndWildcardBitsDoNotParticipate() throws {
    let pattern = try XCTUnwrap(
      NetworkWakePattern(offset: 2, mask: [0xf0, 0x03], pattern: [0x50, 0x02]))
    XCTAssertTrue(pattern.matches(frame: [0, 0, 0x5f, 0xfe]))
    XCTAssertFalse(pattern.matches(frame: [0, 0, 0x4f, 0xfe]))
    XCTAssertFalse(pattern.matches(frame: [0, 0, 0x5f, 0xfd]))
  }

  func testAShortFrameIsNeverAPartialMatch() throws {
    let pattern = try XCTUnwrap(
      NetworkWakePattern(offset: 12, mask: [0xff, 0xff], pattern: [0x08, 0x00]))
    XCTAssertTrue(pattern.matches(frame: [UInt8](repeating: 0, count: 12) + [0x08, 0x00]))
    XCTAssertFalse(pattern.matches(frame: [UInt8](repeating: 0, count: 12) + [0x08]))
  }

  func testEtherTypeConstructorMatchesTheFrameContract() throws {
    let pattern = NetworkWakePattern.etherType(0x0806)
    var frame = [UInt8](repeating: 0, count: 14)
    frame[12] = 0x08
    frame[13] = 0x06
    XCTAssertTrue(pattern.matches(frame: frame))
    frame[13] = 0x00
    XCTAssertFalse(pattern.matches(frame: frame))
  }

  func testMatcherAgreesWithAnIndependentBitLoopAcrossTheWindow() throws {
    for seed in 0..<64 {
      let offset = seed % 5
      let length = 1 + seed % 6
      var mask = (0..<length).map { UInt8((seed &* 37 &+ $0 &* 19) & 0xff) }
      mask[0] |= 1
      let pattern = (0..<length).map { UInt8((seed &* 11 &+ $0 &* 7) & 0xff) & mask[$0] }
      let frame = (0..<(offset + length + 3)).map {
        UInt8((seed &* 13 &+ $0 &* 29) & 0xff)
      }
      let candidate = try XCTUnwrap(
        NetworkWakePattern(offset: offset, mask: mask, pattern: pattern))
      var expected = frame.count >= offset + length
      if expected {
        for index in 0..<length {
          for bit in 0..<8 {
            let bitMask = UInt8(1 << bit)
            if mask[index] & bitMask != 0,
              frame[offset + index] & bitMask != pattern[index] & bitMask
            {
              expected = false
            }
          }
        }
      }
      XCTAssertEqual(candidate.matches(frame: frame), expected, "seed \(seed)")
    }
  }

  func testMemoryMatchingNeverReadsOutsideThePatternWindow() throws {
    let pattern = try XCTUnwrap(
      NetworkWakePattern(offset: 1, mask: [0xff], pattern: [0xaa]))
    var frame: [UInt8] = [0, 0xaa]
    let matched = frame.withUnsafeMutableBytes { bytes -> Bool in
      // Poisoned memory after the frame would trap in a checked implementation
      // only if read; the exact length contract is what this exercises.
      pattern.matches(frameMemory: UnsafeRawBufferPointer(bytes))
    }
    XCTAssertTrue(matched)
  }

  func testLogicalMatchingReadsOnlySignificantMaskBytes() throws {
    let pattern = try XCTUnwrap(
      NetworkWakePattern(offset: 3, mask: [0, 0xff, 0, 0x80], pattern: [0, 0x12, 0, 0x80]))
    let frame: [UInt8] = [9, 9, 9, 0xaa, 0x12, 0xcc, 0x80]
    var reads: [Int] = []
    XCTAssertTrue(pattern.matches(frameCount: frame.count) { index in
      reads.append(index)
      return frame[index]
    })
    XCTAssertEqual(reads, [4, 6])

    var altered = frame
    altered[3] ^= 0xff
    XCTAssertTrue(pattern.matches(frameCount: altered.count) { altered[$0] })
    altered[4] ^= 1
    XCTAssertFalse(pattern.matches(frameCount: altered.count) { altered[$0] })
    XCTAssertFalse(pattern.matches(frameCount: 6) { frame[$0] })
  }

  func testLogicalSetMatchReportsTheSameFirstSlot() throws {
    let first = try XCTUnwrap(NetworkWakePattern(offset: 0, mask: [0xff], pattern: [1]))
    let second = try XCTUnwrap(NetworkWakePattern(offset: 1, mask: [0x01], pattern: [1]))
    let set = NetworkWakePatternSet(patterns: [first, second])
    XCTAssertNil(set.firstMatch(frameCount: 2) { index in [0, 0][index] })
    XCTAssertEqual(set.firstMatch(frameCount: 2) { index in [1, 1][index] }, 0)
    XCTAssertEqual(set.firstMatch(frameCount: 2) { index in [0, 1][index] }, 1)
  }

  func testSetReportsTheFirstSlotSoWakeReasonIsExact() throws {
    let first = try XCTUnwrap(NetworkWakePattern(offset: 0, mask: [0xff], pattern: [1]))
    let second = try XCTUnwrap(NetworkWakePattern(offset: 0, mask: [0xff], pattern: [2]))
    let both = try XCTUnwrap(NetworkWakePattern(offset: 0, mask: [0x01], pattern: [1]))
    let set = NetworkWakePatternSet(patterns: [first, second, both])
    XCTAssertNil(set.firstMatch(frame: [0]))
    XCTAssertEqual(set.firstMatch(frame: [1]), 0)
    XCTAssertEqual(set.firstMatch(frame: [2]), 1)
    XCTAssertEqual(set.firstMatch(frame: [3]), 2)
    XCTAssertEqual(NetworkWakePatternSet(patterns: []).firstMatch(frame: [1]), nil)
  }
}
