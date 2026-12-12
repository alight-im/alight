import XCTest

@testable import TarwinCallKernel

/// Exchange serials are identity evidence: once the nonzero UInt64
/// numbering is exhausted the space must stop opening exchanges rather than
/// issue zero or reuse an earlier serial.
final class ExceptionExchangeSerialTests: XCTestCase {
  func testExceptionExchangeSerialsExhaustWithoutWrapping() {
    let host = Host(events: 4, lanes: 8, firstExceptionSerial: UInt64.max - 1)
    guard let space = host.exceptions else { return XCTFail("exception space missing") }

    guard let first = space.pointee.open(slot: 0, thread: 91, handler: 92)
    else { return XCTFail("first serial was not issued") }
    XCTAssertEqual(first, UInt64.max - 1)
    _ = space.pointee.close(slot: 0)

    guard let last = space.pointee.open(slot: 0, thread: 91, handler: 92)
    else { return XCTFail("final nonzero serial was not issued") }
    XCTAssertEqual(last, UInt64.max)
    _ = space.pointee.close(slot: 0)

    XCTAssertNil(space.pointee.open(slot: 0, thread: 91, handler: 92))
    XCTAssertNil(space.pointee.open(slot: 1, thread: 93, handler: 92))
  }

  func testZeroIsNotAFreshExceptionSpaceFirstSerial() {
    let host = Host(events: 4, lanes: 0)
    func slab<T: ~Copyable>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T> {
      UnsafeMutableBufferPointer<T>.allocate(capacity: count)
    }
    let lanes = slab(ExceptionLaneSlot.self, 1)
    let laneIndex = slab(Int.self, 2)
    let exchanges = slab(ExceptionExchangeSlot.self, 1)
    let threadIndex = slab(Int.self, 2)
    let handlerIndex = slab(Int.self, 2)
    defer {
      lanes.deallocate()
      laneIndex.deallocate()
      exchanges.deallocate()
      threadIndex.deallocate()
      handlerIndex.deallocate()
    }

    if case .some = KernelExceptionSpace(
      space: UnsafePointer(host.space), lanes: lanes, laneIndex: laneIndex,
      exchanges: exchanges, threadIndex: threadIndex, handlerIndex: handlerIndex,
      firstSerial: 0)
    { XCTFail("zero first serial constructed an exception space") }
  }
}
