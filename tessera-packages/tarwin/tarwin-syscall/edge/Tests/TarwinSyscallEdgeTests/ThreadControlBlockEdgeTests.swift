import TarwinSyscallEdge
import XCTest

private func put64(_ value: UInt64, into bytes: inout [UInt8], at offset: Int) {
  for index in 0..<8 { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8)) }
}

final class ThreadControlBlockEdgeTests: XCTestCase {
  private let user: Range<UInt64> = 0x1000..<0x2000
  private let guardRegion: Range<UInt64> = 0x1000..<0x1400
  private let stack: Range<UInt64> = 0x1800..<0x1c00

  private func assess(
    _ address: UInt64, readable: Bool = true, writable: Bool = true
  ) -> ThreadControlBlockAddressAssessment {
    assessThreadControlBlockAddress(
      address: address, userRange: user, readable: readable, writable: writable,
      stack: stack, guardRegion: guardRegion)
  }

  func testTCBAddressRequiresExactAlignmentDataAccessAndUserRange() {
    XCTAssertEqual(assess(0x1400), .valid)
    XCTAssertEqual(assess(0x1401), .refused(.misaligned))
    XCTAssertEqual(assess(0x1400, readable: false), .refused(.notReadable))
    XCTAssertEqual(assess(0x1400, writable: false), .refused(.notWritable))

    let exactEnd = assessThreadControlBlockAddress(
      address: 0x1fc0, userRange: user, readable: true, writable: true,
      stack: 0x1800..<0x1c00, guardRegion: guardRegion)
    XCTAssertEqual(exactEnd, .valid)
    let beyondEnd = assessThreadControlBlockAddress(
      address: 0x1fc1, userRange: user, readable: true, writable: true,
      stack: 0x1800..<0x1c00, guardRegion: guardRegion)
    XCTAssertEqual(beyondEnd, .refused(.misaligned))
    let outside = assessThreadControlBlockAddress(
      address: 0x2000, userRange: user, readable: true, writable: true,
      stack: 0x1800..<0x1c00, guardRegion: guardRegion)
    XCTAssertEqual(outside, .refused(.outsideUserRange(.startsAtOrAboveUserEnd)))
  }

  func testTCBOverlapEdgesAreExactAndAdjacencyIsNotOverlap() {
    XCTAssertEqual(assess(0x13c0), .refused(.overlapsGuard))
    XCTAssertEqual(assess(0x1400), .valid)
    XCTAssertEqual(assess(0x17c0), .valid)
    XCTAssertEqual(assess(0x1800), .refused(.overlapsStack))
    XCTAssertEqual(assess(0x1c00), .valid)
  }

  func testTCBWireUsesExactOffsetsAndInvariantContent() {
    var bytes = [UInt8](repeating: 0, count: 64)
    put64(0x1400, into: &bytes, at: 0)
    put64(0x1111, into: &bytes, at: 8)
    put64(0x1800, into: &bytes, at: 16)
    put64(0x2222, into: &bytes, at: 24)
    put64(0x3333, into: &bytes, at: 32)
    put64(0x4444, into: &bytes, at: 40)
    let facts = bytes.withUnsafeBytes { ThreadControlBlockFacts(wire: $0) }
    XCTAssertEqual(facts?.selfAddress, 0x1400)
    XCTAssertEqual(facts?.stackProtector, 0x1111)
    XCTAssertEqual(facts?.stackLimit, 0x1800)
    XCTAssertEqual(facts?.runtimeThreadState, 0x2222)
    XCTAssertEqual(facts?.libTesseraThreadState, 0x3333)
    XCTAssertEqual(facts?.shadowStackBase, 0x4444)
    XCTAssertNil([UInt8](repeating: 0, count: 63).withUnsafeBytes {
      ThreadControlBlockFacts(wire: $0)
    })
    if let facts {
      XCTAssertEqual(assessThreadControlBlockContents(facts, address: 0x1400), .valid)
      XCTAssertEqual(
        assessThreadControlBlockContents(facts, address: 0x1480),
        .refused(.selfPointerMismatch(expected: 0x1480, actual: 0x1400)))
      var reserved = facts
      reserved.reserved48 = 1
      XCTAssertEqual(
        assessThreadControlBlockContents(reserved, address: 0x1400),
        .refused(.nonzeroReserved(offset: 48)))
      reserved.reserved48 = 0
      reserved.reserved56 = 1
      XCTAssertEqual(
        assessThreadControlBlockContents(reserved, address: 0x1400),
        .refused(.nonzeroReserved(offset: 56)))
    } else {
      XCTFail("a 64-byte TCB did not decode")
    }
  }

  func testThreadPointerSwitchPublishesDestinationTCBExactly() {
    XCTAssertNil(threadPointerSwitchIssue(
      destinationTCB: 0x2000, sourceTCB: 0x1000, publishedAfterSwitch: 0x2000))
    XCTAssertEqual(
      threadPointerSwitchIssue(
        destinationTCB: 0x2000, sourceTCB: 0x1000, publishedAfterSwitch: 0x1000),
      .sourceThreadPointerKept(expected: 0x2000, actual: 0x1000))
    XCTAssertEqual(
      threadPointerSwitchIssue(
        destinationTCB: 0x2000, sourceTCB: 0x1000, publishedAfterSwitch: 0x3000),
      .unrelatedThreadPointer(expected: 0x2000, actual: 0x3000))
  }
}
