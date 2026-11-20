import XCTest

@testable import TarwinObject

private func collect(
  layout: FramePointerLayout,
  fp: UInt64,
  memory: [UInt64: UInt64],
  capacity: Int = 8,
  userRange: Range<UInt64> = 0x1000..<0x5000,
  decode: @escaping (UInt64) -> UInt64? = { $0 }
) -> (FrameBacktrace, [UInt64]) {
  var storage = [UInt64](repeating: 0, count: capacity)
  return storage.withUnsafeMutableBufferPointer { output in
    let result = collectFramePointerBacktrace(
      layout: layout, initialFramePointer: fp, userRange: userRange, into: output,
      load: { memory[$0] }, decodeReturn: decode)
    return (result, Array(output.prefix(result.count)))
  }
}

final class ExceptionBacktraceTests: XCTestCase {
  func testRecordAtPointerWalksCallerReturnAddressesInOrder() {
    let memory: [UInt64: UInt64] = [
      0x2000: 0x3000, 0x2008: 0x1111,
      0x3000: 0, 0x3008: 0x1222,
    ]
    let (result, pcs) = collect(layout: .recordAtPointer, fp: 0x2000, memory: memory)
    XCTAssertEqual(result, FrameBacktrace(count: 2, end: .clean))
    XCTAssertEqual(pcs, [0x1111, 0x1222])
  }

  func testCanonicalFrameAddressUsesRv64NegativeSlots() {
    let memory: [UInt64: UInt64] = [
      0x1ff0: 0x3000, 0x1ff8: 0x2111,
      0x2ff0: 0, 0x2ff8: 0x2222,
    ]
    let (result, pcs) = collect(layout: .canonicalFrameAddress, fp: 0x2000, memory: memory)
    XCTAssertEqual(result, FrameBacktrace(count: 2, end: .clean))
    XCTAssertEqual(pcs, [0x2111, 0x2222])
  }

  func testArchitecturalDecoderIsAppliedAndAuthenticationFailureStops() {
    let memory: [UInt64: UInt64] = [
      0x2000: 0x3000, 0x2008: 0xff00_0000_0000_1111,
      0x3000: 0, 0x3008: 0x2222,
    ]
    let stripped = collect(layout: .recordAtPointer, fp: 0x2000, memory: memory) {
      $0 == 0xff00_0000_0000_1111 ? 0x1111 : $0
    }
    XCTAssertEqual(stripped.0.end, .clean)
    XCTAssertEqual(stripped.1, [0x1111, 0x2222])

    let rejected = collect(layout: .recordAtPointer, fp: 0x2000, memory: memory) {
      $0 == 0xff00_0000_0000_1111 ? nil : $0
    }
    XCTAssertEqual(rejected.0, FrameBacktrace(count: 0, end: .invalidReturnAddress))
    XCTAssertEqual(rejected.1, [])
  }

  func testMalformedCyclesReverseLinksUnalignedAndOutsideFramesStopExactly() {
    let reverse: [UInt64: UInt64] = [0x3000: 0x2000, 0x3008: 0x1111]
    XCTAssertEqual(
      collect(layout: .recordAtPointer, fp: 0x3000, memory: reverse).0,
      FrameBacktrace(count: 1, end: .malformedChain))

    let cycle: [UInt64: UInt64] = [0x2000: 0x2000, 0x2008: 0x1111]
    XCTAssertEqual(
      collect(layout: .recordAtPointer, fp: 0x2000, memory: cycle).0,
      FrameBacktrace(count: 1, end: .malformedChain))

    XCTAssertEqual(
      collect(layout: .recordAtPointer, fp: 0x2004, memory: [:]).0,
      FrameBacktrace(count: 0, end: .malformedChain))
    XCTAssertEqual(
      collect(layout: .recordAtPointer, fp: 0x4ff8, memory: [:]).0,
      FrameBacktrace(count: 0, end: .malformedChain))
    XCTAssertEqual(
      collect(layout: .canonicalFrameAddress, fp: 0x1008, memory: [:]).0,
      FrameBacktrace(count: 0, end: .malformedChain))
  }

  func testReadFaultKeepsOnlyValidatedPrefix() {
    let memory: [UInt64: UInt64] = [
      0x2000: 0x3000, 0x2008: 0x1111,
      0x3000: 0x4000,  // missing return word at 0x3008
    ]
    let (result, pcs) = collect(layout: .recordAtPointer, fp: 0x2000, memory: memory)
    XCTAssertEqual(result, FrameBacktrace(count: 1, end: .readFault))
    XCTAssertEqual(pcs, [0x1111])
  }

  func testCapacityIsExplicitAndPrefixIsNotSilentlyTruncated() {
    let memory: [UInt64: UInt64] = [
      0x2000: 0x3000, 0x2008: 0x1111,
      0x3000: 0x4000, 0x3008: 0x1222,
    ]
    let (result, pcs) = collect(layout: .recordAtPointer, fp: 0x2000, memory: memory, capacity: 1)
    XCTAssertEqual(result, FrameBacktrace(count: 1, end: .capacity))
    XCTAssertEqual(pcs, [0x1111])
  }

  func testZeroRootFrameRecordEndsCleanlyWithoutInventingACaller() {
    let memory: [UInt64: UInt64] = [0x2000: 0, 0x2008: 0]
    let (result, pcs) = collect(layout: .recordAtPointer, fp: 0x2000, memory: memory)
    XCTAssertEqual(result, FrameBacktrace(count: 0, end: .clean))
    XCTAssertEqual(pcs, [])
    XCTAssertEqual(
      collect(layout: .recordAtPointer, fp: 0, memory: [:]).0,
      FrameBacktrace(count: 0, end: .clean))
  }
}
