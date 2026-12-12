import TarwinIPC
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class ChannelCallHarness {
  let transactionSlots: UnsafeMutableBufferPointer<ServiceTransactionSlot>
  let callSlots: UnsafeMutableBufferPointer<ChannelCallSlot>
  let portSlots: UnsafeMutableBufferPointer<PortSlot>
  var table: ChannelCallTable
  var port: CompletionPort

  init(capacity: Int = 4, portCapacity: Int = 8) {
    transactionSlots = UnsafeMutableBufferPointer<ServiceTransactionSlot>.allocate(capacity: capacity)
    callSlots = UnsafeMutableBufferPointer<ChannelCallSlot>.allocate(capacity: capacity)
    portSlots = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: portCapacity)
    transactionSlots.initialize(repeating: ServiceTransactionSlot())
    callSlots.initialize(repeating: ChannelCallSlot())
    portSlots.initialize(repeating: PortSlot())
    table = ChannelCallTable(transactions: transactionSlots, calls: callSlots)!
    port = CompletionPort(storage: portSlots)!
  }

  deinit {
    transactionSlots.deinitialize()
    transactionSlots.deallocate()
    callSlots.deinitialize()
    callSlots.deallocate()
    portSlots.deinitialize()
    portSlots.deallocate()
  }

  func response(_ base: UInt64 = 0x5000) -> ChannelCallResponse {
    ChannelCallResponse(
      process: 55, bytesAddress: base, byteCapacity: 128,
      handlesAddress: base + 0x1000, handleCapacity: 4)
  }

  func begin(
    _ transaction: UInt64, deadline: UInt64 = .max,
    port: UInt64 = 70, key: UInt64 = 90, now: UInt64 = 0
  ) -> ChannelCallBeginResult {
    table.begin(
      transaction: transaction, deadline: deadline, port: port, key: key,
      response: response(transaction << 8), now: now)
  }

  func activate(_ reservation: ChannelCallReservation, object: UInt64 = 33) -> PortOperation? {
    guard let operation = port.reserve(
      object: object, key: 90, kind: 10, attachment: reservation.attachment)
    else { return nil }
    guard table.activate(reservation, operation: operation) else { return nil }
    return operation
  }

  func open(
    _ transaction: UInt64, deadline: UInt64 = .max, key: UInt64 = 90, now: UInt64 = 0,
    object: UInt64 = 33
  ) -> (ChannelCallReservation, PortOperation)? {
    guard case .reserved(let reservation) = begin(
      transaction, deadline: deadline, key: key, now: now),
      let operation = activate(reservation, object: object)
    else { return nil }
    return (reservation, operation)
  }
}

final class ChannelCallTableTests: XCTestCase {
  func testResponseMatchConsumesTransactionAndCompletionExactlyOnce() {
    let harness = ChannelCallHarness()
    guard let (_, operation) = harness.open(44) else { return XCTFail("open failed") }
    XCTAssertEqual(harness.table.count, 1)

    guard case .matched(let pending) = harness.table.matchResponse(transaction: 44, now: 0)
    else { return XCTFail("response did not match") }
    XCTAssertEqual(pending.transaction, 44)
    XCTAssertEqual(pending.port, 70)
    XCTAssertEqual(pending.key, 90)
    XCTAssertEqual(pending.operation, operation)
    XCTAssertEqual(pending.response.process, 55)
    XCTAssertEqual(pending.response.bytesAddress, 44 << 8)
    XCTAssertEqual(pending.response.byteCapacity, 128)
    XCTAssertEqual(pending.response.handlesAddress, (44 << 8) + 0x1000)
    XCTAssertEqual(pending.response.handleCapacity, 4)

    XCTAssertEqual(harness.table.matchResponse(transaction: 44, now: 0), .none)
    XCTAssertEqual(harness.table.count, 0)
  }

  /// The completion-donation key exists only while an activated transaction
  /// is live, and looking at it never consumes the response match.
  func testCompletionWorkLookupReflectsActivationAndConsumption() {
    let harness = ChannelCallHarness()
    guard case .reserved(let reservation) = harness.begin(44) else {
      return XCTFail("begin failed")
    }
    XCTAssertNil(harness.table.completionWork(for: 44))
    guard let operation = harness.activate(reservation, object: 33) else {
      return XCTFail("activation failed")
    }
    let expected = ChannelCallCompletionWork(port: 70, source: operation.source, transaction: 44)
    XCTAssertEqual(harness.table.completionWork(for: 44), expected)
    XCTAssertEqual(harness.table.completionWork(for: 44), expected)
    XCTAssertEqual(harness.table.count, 1)
    guard case .matched = harness.table.matchResponse(transaction: 44, now: 0) else {
      return XCTFail("lookup consumed the response match")
    }
    XCTAssertNil(harness.table.completionWork(for: 44))
  }

  func testBeginValidationCapacityAndReuse() {
    let harness = ChannelCallHarness(capacity: 3)
    XCTAssertEqual(harness.begin(0), .invalidTransaction)
    XCTAssertEqual(
      harness.table.begin(
        transaction: 99, deadline: .max, port: 70, key: 90,
        response: ChannelCallResponse(
          process: 0, bytesAddress: 1, byteCapacity: 1, handlesAddress: 0, handleCapacity: 0),
        now: 0), .invalidProcess)
    guard let _ = harness.open(1), let _ = harness.open(2) else {
      return XCTFail("opens failed")
    }
    XCTAssertEqual(harness.begin(1), .duplicate)
    guard let _ = harness.open(3) else { return XCTFail("third open failed") }
    XCTAssertEqual(harness.begin(4), .noSpace)
    // End capacity is measured only after deadline and duplicate evidence:
    // validation never consumes capacity, even when the end is full.
    XCTAssertEqual(harness.begin(1), .duplicate)
    XCTAssertEqual(harness.begin(5, deadline: 8, now: 8), .expired)
    XCTAssertEqual(harness.begin(1, deadline: 8, now: 8), .expired)
    XCTAssertEqual(harness.table.count, 3)
    guard case .matched = harness.table.matchResponse(transaction: 2, now: 0) else {
      return XCTFail("match failed")
    }
    guard case .reserved(let reservation) = harness.begin(2) else {
      return XCTFail("slot was not reusable")
    }
    XCTAssertNotNil(harness.activate(reservation))
    XCTAssertEqual(harness.table.count, 3)
  }

  func testExpiredBeginDoesNotConsumeStorageAndDeadlineWinsOverResponse() {
    let harness = ChannelCallHarness()
    XCTAssertEqual(harness.begin(1, deadline: 5, now: 5), .expired)
    XCTAssertEqual(harness.table.count, 0)
    guard let _ = harness.open(2, deadline: 6, now: 5) else {
      return XCTFail("live open failed")
    }
    XCTAssertEqual(harness.table.nextDeadline, 6)
    guard case .expired(let pending) = harness.table.matchResponse(transaction: 2, now: 6)
    else { return XCTFail("deadline did not win") }
    XCTAssertEqual(pending.transaction, 2)
    XCTAssertNil(harness.table.takeExpired(now: 6))
  }

  func testAbandonOnlyBeforeActivationAndReleasesTransaction() {
    let harness = ChannelCallHarness(capacity: 1)
    guard case .reserved(let first) = harness.begin(7) else {
      return XCTFail("begin failed")
    }
    let wrong = harness.port.reserve(object: 1, key: 90, kind: 10, attachment: 0)!
    XCTAssertFalse(harness.table.activate(first, operation: wrong))
    XCTAssertTrue(harness.table.abandon(first))
    XCTAssertFalse(harness.table.abandon(first))
    XCTAssertEqual(harness.table.count, 0)

    guard case .reserved(let second) = harness.begin(7) else {
      return XCTFail("transaction remained reserved")
    }
    guard let operation = harness.port.reserve(
      object: 1, key: 90, kind: 10, attachment: second.attachment)
    else { return XCTFail("port reservation failed") }
    XCTAssertTrue(harness.table.activate(second, operation: operation))
    XCTAssertFalse(harness.table.abandon(second))
  }

  func testOperationCancellationChecksWholeTokenAndGenerationAcrossReuse() {
    let harness = ChannelCallHarness(capacity: 1)
    guard let (_, oldOperation) = harness.open(11, key: 21) else {
      return XCTFail("first open failed")
    }
    guard let cancelled = harness.table.cancelOperation(oldOperation) else {
      return XCTFail("cancellation failed")
    }
    XCTAssertEqual(cancelled.transaction, 11)
    XCTAssertEqual(cancelled.key, 21)
    XCTAssertEqual(cancelled.operation, oldOperation)
    XCTAssertEqual(cancelled.response.bytesAddress, 11 << 8)
    XCTAssertNil(harness.table.cancelOperation(oldOperation))

    guard let (_, newOperation) = harness.open(12, key: 22) else {
      return XCTFail("slot reuse failed")
    }
    XCTAssertNotEqual(oldOperation.attachment, newOperation.attachment)
    XCTAssertNil(harness.table.cancelOperation(oldOperation))
    XCTAssertEqual(harness.table.cancelOperation(newOperation)?.transaction, 12)
    XCTAssertEqual(harness.table.count, 0)
  }

  func testExpiryAndPeerCloseReturnIndependentOperations() {
    let harness = ChannelCallHarness()
    guard let _ = harness.open(1, deadline: 10, key: 5),
      let _ = harness.open(2, key: 6),
      let _ = harness.open(3, key: 6),
      let _ = harness.open(4, key: 7)
    else { return XCTFail("opens failed") }

    XCTAssertNil(harness.table.takeExpired(now: 9))
    XCTAssertEqual(harness.table.takeExpired(now: 10)?.transaction, 1)
    XCTAssertNil(harness.table.takeExpired(now: 11))

    var keys: Set<UInt64> = []
    while let pending = harness.table.takePeerClosed() { keys.insert(pending.transaction) }
    XCTAssertEqual(keys, [2, 3, 4])
    XCTAssertNil(harness.table.takePeerClosed())
    XCTAssertEqual(harness.table.count, 0)
  }

  /// Begin/activate/match is the hot asynchronous-call path. Matching must
  /// stay constant as the bounded endpoint table accumulates unrelated live
  /// transactions; linear scans would make the later batches diverge.
  func testCallTableCostDoesNotGrowWithUnrelatedCalls() {
    let capacity = 256
    let harness = ChannelCallHarness(capacity: capacity, portCapacity: capacity + 1)
    let decoys = capacity / 2
    var transaction: UInt64 = 1
    for _ in 0..<decoys {
      guard let _ = harness.open(transaction) else { return XCTFail("decoy open failed") }
      transaction &+= 1
    }
    let iterations = 2000
    let batch = 100
    var times: [UInt64] = []
    var failures = 0
    var start = ChannelCallHarness.nanoseconds()
    for iteration in 0..<iterations {
      let live = transaction
      transaction &+= 1
      guard let (_, operation) = harness.open(live, object: live &+ 1000) else {
        failures &+= 1
        continue
      }
      guard case .matched(let pending) = harness.table.matchResponse(transaction: live, now: 0),
        pending.operation == operation
      else {
        failures &+= 1
        continue
      }
      let finished = harness.port.finish(
        operation, at: UInt64(iteration), result: { PortPacket() })
      if finished != 1 { failures &+= 1 }
      if harness.port.take() == nil { failures &+= 1 }
      if (iteration + 1) % batch == 0 {
        let end = ChannelCallHarness.nanoseconds()
        times.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(failures, 0)
    XCTAssertEqual(times.count, iterations / batch)
    guard let (first, last) = steadyEnds(times) else { return }
    let perOperation = Double(last) / Double(batch)
    print("channel call table: \(perOperation) ns per begin+match+completion")
    print("channel call table batch times (ns per \(batch)): \(times)")
    XCTAssertLessThanOrEqual(
      last, first * 3,
      "cost grew from \(first) to \(last) ns per batch with \(decoys) unrelated live calls")
    XCTAssertLessThan(perOperation, 200_000)
  }
}

private extension ChannelCallHarness {
  static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }
}
