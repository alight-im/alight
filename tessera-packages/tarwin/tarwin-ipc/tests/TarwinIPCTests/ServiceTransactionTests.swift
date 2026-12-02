import TarwinIPC
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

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

    var cancelled: Set<UInt64> = []
    if let first = harness.table.takeCancelled(port: 8, key: 9)?.context { cancelled.insert(first) }
    if let second = harness.table.takeCancelled(port: 8, key: 9)?.context { cancelled.insert(second) }
    XCTAssertEqual(cancelled, [91, 92])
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

  /// Opening and matching asynchronous calls are hot operations. Duplicate
  /// detection uses the same transaction chain as response matching; its cost
  /// must not grow as unrelated calls occupy the bounded endpoint table.
  func testTransactionLookupCostDoesNotGrowWithUnrelatedCalls() {
    let capacity = 256
    let harness = TransactionHarness(capacity: capacity)
    let stages = 8
    let decoysPerStage = capacity / (stages + 1)
    let iterations = 1000
    var transaction: UInt64 = 1
    var failures = 0
    var stageTimes: [UInt64] = []
    for _ in 0..<stages {
      for _ in 0..<decoysPerStage {
        transaction &+= 1
        if case .opened = harness.open(transaction) {} else { failures &+= 1 }
      }
      let duplicate = transaction
      var ts = timespec()
      clock_gettime(CLOCK_MONOTONIC, &ts)
      let start = UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
      for _ in 0..<iterations {
        if case .duplicate = harness.open(duplicate) {} else { failures &+= 1 }
      }
      clock_gettime(CLOCK_MONOTONIC, &ts)
      stageTimes.append(
        UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec) &- start)
    }
    XCTAssertEqual(failures, 0)
    guard let first = stageTimes.first, let last = stageTimes.last else { return }
    print("service-transaction duplicate lookup batch times: \(stageTimes)")
    XCTAssertLessThanOrEqual(
      last, first * 3,
      "lookup cost grew from \(first) to \(last) ns as unrelated calls occupied the table")
  }

  /// Peer close drains through the embedded active chain. The drain as a
  /// whole is necessarily linear in the number of live calls, but each victim
  /// must be O(1): with a slab scan the last batch would reread every empty
  /// lower slot and cost far more than the first batch.
  func testPeerCloseVictimCostDoesNotGrowWithinDrain() {
    let capacity = 1024
    let batch = 128
    let harness = TransactionHarness(capacity: capacity)
    for index in 0..<capacity {
      guard case .opened = harness.open(UInt64(index + 1)) else {
        return XCTFail("open \(index) failed")
      }
    }
    var batchTimes: [UInt64] = []
    var ts = timespec()
    while harness.table.count != 0 {
      clock_gettime(CLOCK_MONOTONIC, &ts)
      let start = UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
      let count = min(batch, harness.table.count)
      for _ in 0..<count {
        guard harness.table.takePeerClosed() != nil else {
          XCTFail("peer-close victim missing with \(harness.table.count) calls live")
          return
        }
      }
      clock_gettime(CLOCK_MONOTONIC, &ts)
      batchTimes.append(
        UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec) &- start)
    }
    XCTAssertEqual(batchTimes.count, capacity / batch)
    guard let first = batchTimes.first, let last = batchTimes.last else { return }
    print("service-transaction peer-close drain batch times: \(batchTimes)")
    XCTAssertLessThanOrEqual(
      last, first * 3,
      "peer-close victim cost grew from \(first) to \(last) ns per batch during one drain")
  }

  func testDeadlineHeapMatchesAModelAcrossRandomInsertAndMatchRemoval() {
    let harness = TransactionHarness(capacity: 32)
    var live: [UInt64: UInt64] = [:]
    var nextTransaction: UInt64 = 1
    var state: UInt64 = 0x853c_49e6_748f_ea9b
    func random() -> UInt64 {
      state = state &* 2862933555777941757 &+ 3037000493
      return state >> 11
    }
    for _ in 0..<600 {
      if live.count < 32 && (live.isEmpty || random() % 100 < 65) {
        let transaction = nextTransaction
        nextTransaction &+= 1
        let deadline = 10 + random() % 2000
        guard case .opened = harness.open(transaction, deadline: deadline) else {
          XCTFail("model open failed at \(transaction)")
          return
        }
        live[transaction] = deadline
      } else if !live.isEmpty {
        let victims = live.keys.sorted()
        let victim = victims[Int(random() % UInt64(victims.count))]
        guard case .matched(let call) = harness.table.match(transaction: victim, now: 0) else {
          XCTFail("model match failed at \(victim)")
          return
        }
        XCTAssertEqual(call.deadline, live[victim])
        live.removeValue(forKey: victim)
      }
      XCTAssertEqual(harness.table.nextDeadline, live.values.min())
    }
    var drained: [UInt64] = []
    while let call = harness.table.takeExpired(now: 3000) {
      guard let expected = live.removeValue(forKey: call.transaction) else {
        XCTFail("heap returned an unknown transaction")
        return
      }
      XCTAssertEqual(call.deadline, expected)
      drained.append(call.deadline)
    }
    XCTAssertEqual(drained, drained.sorted())
    XCTAssertTrue(live.isEmpty)
    XCTAssertNil(harness.table.nextDeadline)
    XCTAssertEqual(harness.table.count, 0)
  }

  /// Randomly interleave every removal owner against a model. Besides exact
  /// transaction lookup, this exercises the collision chains, slot reuse,
  /// generation-checked tokens and the embedded deadline heap when finite
  /// deadlines share storage with immortal `.max` calls.
  func testRandomInterleavingMatchesModelAcrossEveryRemovalOwner() {
    let harness = TransactionHarness(capacity: 48)
    struct LiveCall {
      var token: UInt64
      var deadline: UInt64
      var port: UInt64
      var key: UInt64
    }
    var live: [UInt64: LiveCall] = [:]
    var nextTransaction: UInt64 = 1
    var state: UInt64 = 0x243f_6a88_85a3_08d3
    func random() -> UInt64 {
      state = state &* 2862933555777941757 &+ 3037000493
      return state >> 11
    }
    func expectedDeadline() -> UInt64? {
      live.values.map(\.deadline).filter { $0 != .max }.min()
    }
    for step in 0..<900 {
      if live.count < 48 && (live.isEmpty || random() % 100 < 58) {
        let transaction = nextTransaction
        nextTransaction &+= 1
        let deadline: UInt64 = random() % 4 == 0 ? .max : 20 + random() % 3000
        let port = 7 + random() % 3
        let key = 30 + random() % 5
        guard case .opened(let token) = harness.open(
          transaction, deadline: deadline, port: port, key: key, context: transaction + 500)
        else {
          XCTFail("model open failed at step \(step)")
          return
        }
        live[transaction] = LiveCall(token: token, deadline: deadline, port: port, key: key)
      } else if !live.isEmpty {
        let victims = live.keys.sorted()
        let victim = victims[Int(random() % UInt64(victims.count))]
        let expected = live[victim]!
        switch random() % 3 {
        case 0:
          guard case .matched(let call) = harness.table.match(transaction: victim, now: 0) else {
            XCTFail("model match failed for \(victim) at step \(step)")
            return
          }
          XCTAssertEqual(call.deadline, expected.deadline)
        case 1:
          guard let call = harness.table.cancel(token: expected.token) else {
            XCTFail("token cancellation failed for \(victim) at step \(step)")
            return
          }
          XCTAssertEqual(call.transaction, victim)
        default:
          var found: PendingServiceCall?
          while let call = harness.table.takeCancelled(port: expected.port, key: expected.key) {
            if call.transaction == victim {
              found = call
              break
            }
            // Colliding port/key operations are genuinely cancelled too: remove
            // them from the model because Port.cancel's contract is every match.
            live.removeValue(forKey: call.transaction)
          }
          guard let call = found else {
            XCTFail("port/key cancellation failed for \(victim) at step \(step)")
            return
          }
          XCTAssertEqual(call.deadline, expected.deadline)
        }
        live.removeValue(forKey: victim)
      }
      XCTAssertEqual(harness.table.count, live.count, "count diverged at step \(step)")
      XCTAssertEqual(harness.table.nextDeadline, expectedDeadline(), "deadline diverged at step \(step)")
    }
    let remaining = live.count
    var peerClosed = 0
    while let call = harness.table.takePeerClosed() {
      XCTAssertNotNil(live.removeValue(forKey: call.transaction))
      peerClosed += 1
    }
    XCTAssertEqual(peerClosed, remaining)
    XCTAssertTrue(live.isEmpty)
    XCTAssertEqual(harness.table.count, 0)
    XCTAssertNil(harness.table.nextDeadline)
  }

}
