import TarwinIPC
import XCTest

private final class TransactionHarness {
  let slots: UnsafeMutableBufferPointer<ServiceTransactionSlot>
  var table: ServiceTransactionTable

  init(capacity: Int = 4) {
    slots = UnsafeMutableBufferPointer<ServiceTransactionSlot>.allocate(capacity: capacity)
    slots.initialize(repeating: ServiceTransactionSlot())
    table = ServiceTransactionTable(slots: slots)!
  }

  deinit {
    slots.deinitialize()
    slots.deallocate()
  }

  func open(
    _ transaction: UInt64, deadline: UInt64 = .max, port: UInt64 = 10, key: UInt64 = 20,
    context: UInt64 = 30, now: UInt64 = 0
  ) -> ServiceOpenResult {
    table.open(
      transaction: transaction, deadline: deadline, port: port, key: key, context: context,
      now: now)
  }
}

private func wireHeader(transaction: UInt64, flags: UInt32) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 24)
  for index in 0..<8 { bytes[index] = UInt8(truncatingIfNeeded: transaction >> (index * 8)) }
  for index in 0..<4 { bytes[16 + index] = UInt8(truncatingIfNeeded: flags >> (index * 8)) }
  return bytes
}

final class ServiceTransactionTests: XCTestCase {
  func testOutOfOrderRepliesMatchExactlyOnce() {
    let harness = TransactionHarness()
    guard case .opened = harness.open(11, port: 1, key: 2, context: 100),
      case .opened = harness.open(22, port: 1, key: 3, context: 200),
      case .opened = harness.open(33, port: 1, key: 4, context: 300)
    else { return XCTFail("open failed") }

    switch harness.table.match(transaction: 33, now: 0) {
    case .matched(let call):
      XCTAssertEqual(call.transaction, 33)
      XCTAssertEqual(call.port, 1)
      XCTAssertEqual(call.key, 4)
      XCTAssertEqual(call.context, 300)
    default: XCTFail("transaction 33 did not match")
    }
    XCTAssertEqual(harness.table.match(transaction: 33, now: 0), .none)
    XCTAssertEqual(harness.table.match(transaction: 44, now: 0), .none)

    guard case .matched(let first) = harness.table.match(transaction: 11, now: 0) else {
      return XCTFail("transaction 11 did not match")
    }
    XCTAssertEqual(first.context, 100)
    XCTAssertEqual(harness.table.count, 1)
  }

  func testDuplicateLiveTransactionRejectedAndReusableAfterMatch() {
    let harness = TransactionHarness()
    guard case .opened = harness.open(77) else { return XCTFail("open failed") }
    XCTAssertEqual(harness.open(77), .duplicate)
    guard case .matched = harness.table.match(transaction: 77, now: 0) else {
      return XCTFail("match failed")
    }
    guard case .opened = harness.open(77) else { return XCTFail("reopen failed") }
    XCTAssertEqual(harness.table.count, 1)
  }

  func testZeroTransactionInvalidAndNeverMatched() {
    let harness = TransactionHarness()
    XCTAssertEqual(harness.open(0), .invalidTransaction)
    XCTAssertEqual(harness.table.match(transaction: 0, now: 0), .none)
  }

  func testCallsWithoutDeadlineHaveNoNextDeadline() {
    let harness = TransactionHarness()
    XCTAssertNil(harness.table.nextDeadline)
    guard case .opened = harness.open(9, deadline: .max) else { return XCTFail("open failed") }
    XCTAssertNil(harness.table.nextDeadline)
  }

  func testDeadlineWinsOverLateResponseAndExpiredCallsAreTakenOnce() {
    let harness = TransactionHarness()
    guard case .opened = harness.open(5, deadline: 10, context: 55) else {
      return XCTFail("open failed")
    }
    XCTAssertNil(harness.table.takeExpired(now: 9))
    XCTAssertEqual(harness.table.nextDeadline, 10)

    switch harness.table.match(transaction: 5, now: 10) {
    case .expired(let call): XCTAssertEqual(call.context, 55)
    default: XCTFail("deadline did not win")
    }
    XCTAssertEqual(harness.table.count, 0)
    XCTAssertNil(harness.table.takeExpired(now: 10))

    guard case .opened = harness.open(6, deadline: 11, context: 66) else {
      return XCTFail("second open failed")
    }
    guard let expired = harness.table.takeExpired(now: 11) else {
      return XCTFail("expiry not taken")
    }
    XCTAssertEqual(expired.transaction, 6)
    XCTAssertNil(harness.table.takeExpired(now: 12))
  }

  func testOpenAtExpiredDeadlineFailsWithoutConsumingSlot() {
    let harness = TransactionHarness(capacity: 1)
    XCTAssertEqual(harness.open(1, deadline: 5, now: 5), .expired)
    XCTAssertEqual(harness.table.count, 0)
    guard case .opened = harness.open(2, deadline: 6, now: 5) else {
      return XCTFail("slot was consumed")
    }
  }

  func testCapacityIsBoundedAndReuseAfterCompletion() {
    let harness = TransactionHarness(capacity: 2)
    guard case .opened = harness.open(1), case .opened = harness.open(2) else {
      return XCTFail("opens failed")
    }
    XCTAssertEqual(harness.open(3), .noSpace)
    guard case .matched = harness.table.match(transaction: 2, now: 0) else {
      return XCTFail("match failed")
    }
    guard case .opened = harness.open(3) else { return XCTFail("reuse failed") }
    XCTAssertEqual(harness.table.count, 2)
  }

  func testTokenCancellationChecksGenerationBeforeReuse() {
    let harness = TransactionHarness(capacity: 1)
    guard case .opened(let first) = harness.open(1, context: 10) else {
      return XCTFail("open failed")
    }
    guard let cancelled = harness.table.cancel(token: first) else {
      return XCTFail("cancel failed")
    }
    XCTAssertEqual(cancelled.context, 10)
    guard case .opened(let second) = harness.open(2, context: 20) else {
      return XCTFail("reopen failed")
    }
    XCTAssertNotEqual(first, second)
    XCTAssertNil(harness.table.cancel(token: first))
    guard let live = harness.table.cancel(token: second) else {
      return XCTFail("second cancel failed")
    }
    XCTAssertEqual(live.transaction, 2)
  }

  func testPortKeyCancellationDrainsOneAtATime() {
    let harness = TransactionHarness()
    guard case .opened = harness.open(1, port: 8, key: 9, context: 91),
      case .opened = harness.open(2, port: 8, key: 9, context: 92),
      case .opened = harness.open(3, port: 8, key: 10, context: 93)
    else { return XCTFail("opens failed") }

    XCTAssertEqual(harness.table.takeCancelled(port: 8, key: 9)?.context, 91)
    XCTAssertEqual(harness.table.takeCancelled(port: 8, key: 9)?.context, 92)
    XCTAssertNil(harness.table.takeCancelled(port: 8, key: 9))
    XCTAssertEqual(harness.table.count, 1)
    XCTAssertEqual(harness.table.takeCancelled(port: 8, key: 10)?.transaction, 3)
  }

  func testPeerCloseDrainsEveryOutstandingCallOneAtATime() {
    let harness = TransactionHarness()
    guard case .opened = harness.open(1), case .opened = harness.open(2),
      case .opened = harness.open(3)
    else { return XCTFail("opens failed") }
    var drained: Set<UInt64> = []
    while let call = harness.table.takePeerClosed() { drained.insert(call.transaction) }
    XCTAssertEqual(drained, [1, 2, 3])
    XCTAssertEqual(harness.table.count, 0)
    XCTAssertNil(harness.table.takePeerClosed())
  }

  func testResponseWireParsingRequiresNonzeroTransactionAndResponseBit() {
    wireHeader(transaction: 0x0102_0304_0506_0708, flags: 1).withUnsafeBytes { bytes in
      XCTAssertEqual(serviceResponseTransaction(bytes), 0x0102_0304_0506_0708)
    }
    wireHeader(transaction: 0x0102_0304_0506_0708, flags: 0).withUnsafeBytes { bytes in
      XCTAssertNil(serviceResponseTransaction(bytes))
    }
    wireHeader(transaction: 0, flags: 1).withUnsafeBytes { bytes in
      XCTAssertNil(serviceResponseTransaction(bytes))
    }
    wireHeader(transaction: 7, flags: 3).withUnsafeBytes { bytes in
      XCTAssertEqual(serviceResponseTransaction(bytes), 7)
    }
    [UInt8](repeating: 0xff, count: 23).withUnsafeBytes { bytes in
      XCTAssertNil(serviceResponseTransaction(bytes))
    }
  }
}
