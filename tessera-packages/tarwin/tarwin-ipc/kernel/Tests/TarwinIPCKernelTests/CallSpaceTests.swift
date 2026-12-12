import Foundation
import TarwinIPC
import TarwinIPCChannels
import TarwinIPCKernel
import TarwinObject
import XCTest

/// A call space over a host's channel space, with one completion port to
/// reserve the calls' completions in.
final class CallSpaceHarness {
  let host: Host
  let space: UnsafeMutablePointer<KernelCallSpace>
  var port: CompletionPort
  private var storage: [UnsafeMutableRawPointer] = []

  private func slab<T: ~Copyable>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T> {
    let buffer = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
    storage.append(UnsafeMutableRawPointer(buffer.baseAddress!))
    return buffer
  }

  init(channels: Int, tables: Int, callsPerEnd: Int, operations: Int) {
    host = Host(channels: channels, messages: 1, queueBytes: 16)
    space = .allocate(capacity: 1)
    let packets = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: operations)
    packets.initialize(repeating: PortSlot())
    storage.append(UnsafeMutableRawPointer(packets.baseAddress!))
    port = CompletionPort(storage: packets)!
    space.initialize(
      to: KernelCallSpace(
        channels: UnsafePointer(host.channels),
        tables: slab(ChannelCallTable.self, tables), links: slab(KernelCallLink.self, tables),
        heap: slab(Int.self, tables),
        transactions: slab(ServiceTransactionSlot.self, tables * callsPerEnd),
        calls: slab(ChannelCallSlot.self, tables * callsPerEnd),
        bound: slab(Int.self, host.channels.pointee.endCount))!)
  }

  deinit {
    space.deallocate()
    for pointer in storage { pointer.deallocate() }
  }

  var calls: KernelCallSpace { _read { yield space.pointee } }

  static func response(_ transaction: UInt64) -> ChannelCallResponse {
    ChannelCallResponse(
      process: 7, bytesAddress: transaction << 8, byteCapacity: 64, handlesAddress: 0,
      handleCapacity: 0)
  }

  func begin(_ end: Int, _ transaction: UInt64, deadline: UInt64 = .max, now: UInt64 = 0)
    -> KernelCallBegin
  {
    calls.begin(
      end: end, transaction: transaction, deadline: deadline, port: 70, key: transaction,
      response: Self.response(transaction), now: now)
  }

  /// A call taken on and made visible: its completion operation.
  func open(_ end: Int, _ transaction: UInt64, deadline: UInt64 = .max, now: UInt64 = 0)
    -> PortOperation?
  {
    guard case .reserved(let reservation) = begin(end, transaction, deadline: deadline, now: now)
    else { return nil }
    guard
      let operation = port.reserve(
        object: UInt64(end) + 1, key: transaction, kind: 10, attachment: reservation.attachment)
    else {
      calls.abandon(end: end, reservation)
      return nil
    }
    guard calls.activate(end: end, reservation, operation: operation) else { return nil }
    return operation
  }

  /// End a call's completion so the port's slot is free again.
  func finish(_ operation: PortOperation) {
    _ = port.finish(operation, at: 0) { PortPacket() }
    _ = port.take()
  }
}

final class CallSpaceTests: XCTestCase {
  func testAReplyTakesItsCallAndTheEndGivesItsTableBack() {
    let h = CallSpaceHarness(channels: 4, tables: 2, callsPerEnd: 4, operations: 8)
    let operation = h.open(3, 11)
    XCTAssertNotNil(operation)
    XCTAssertEqual(h.calls.count(end: 3), 1)
    XCTAssertEqual(h.calls.boundCount, 1)
    XCTAssertTrue(h.calls.wouldMatch(end: 3, transaction: 11))
    XCTAssertFalse(h.calls.wouldMatch(end: 3, transaction: 12))
    XCTAssertFalse(h.calls.wouldMatch(end: 2, transaction: 11), "the peer's end has no such call")
    XCTAssertEqual(h.calls.match(end: 2, transaction: 11, now: 0), .none)
    guard case .matched(let pending) = h.calls.match(end: 3, transaction: 11, now: 0) else {
      return XCTFail("the reply found no call")
    }
    XCTAssertEqual(pending.operation, operation)
    XCTAssertEqual(pending.response, CallSpaceHarness.response(11))
    XCTAssertEqual(pending.key, 11)
    XCTAssertEqual(h.calls.match(end: 3, transaction: 11, now: 0), .none, "a call ends once")
    XCTAssertEqual(h.calls.count(end: 3), 0)
    XCTAssertEqual(h.calls.boundCount, 0)
  }

  func testEndsKeepTheirCallsApart() {
    let h = CallSpaceHarness(channels: 4, tables: 4, callsPerEnd: 2, operations: 16)
    // The same transaction number on different ends is two calls.
    let first = h.open(0, 5)
    let second = h.open(1, 5)
    XCTAssertNotNil(first)
    XCTAssertNotNil(second)
    XCTAssertNotEqual(first, second)
    XCTAssertEqual(h.begin(0, 5), .invalid, "the transaction is outstanding on this end")
    XCTAssertEqual(h.begin(0, 0), .invalid, "zero names no transaction")
    XCTAssertEqual(h.calls.count(end: 0), 1, "a refused call left nothing behind")
    guard case .matched(let pending) = h.calls.match(end: 1, transaction: 5, now: 0) else {
      return XCTFail("the reply found no call")
    }
    XCTAssertEqual(pending.operation, second)
    XCTAssertTrue(h.calls.wouldMatch(end: 0, transaction: 5))
  }

  func testAnEndAndThePoolRefuseBeyondTheirRoomAndRecover() {
    let h = CallSpaceHarness(channels: 4, tables: 2, callsPerEnd: 2, operations: 16)
    XCTAssertNotNil(h.open(0, 1))
    XCTAssertNotNil(h.open(0, 2))
    XCTAssertEqual(h.begin(0, 3), .noSpace, "the end is full")
    XCTAssertNotNil(h.open(1, 1))
    XCTAssertEqual(h.begin(2, 1), .noSpace, "every table is in use")
    XCTAssertEqual(h.calls.boundCount, 2)
    // A call that ends makes room on its end; an end's last call frees its
    // table for another end.
    XCTAssertNotEqual(h.calls.match(end: 0, transaction: 1, now: 0), .none)
    XCTAssertNotNil(h.open(0, 3))
    XCTAssertNotEqual(h.calls.match(end: 1, transaction: 1, now: 0), .none)
    XCTAssertNotNil(h.open(2, 1))
    XCTAssertEqual(h.calls.boundCount, 2)
  }

  /// Pool storage is measured before validation when a new end needs a
  /// table, but an end's own call bound is measured only after deadline and
  /// duplicate evidence. Validation never consumes either capacity.
  func testValidationPrecedesEndCapacityButNotPoolStorage() {
    let h = CallSpaceHarness(channels: 4, tables: 2, callsPerEnd: 1, operations: 8)
    XCTAssertNotNil(h.open(0, 7))
    XCTAssertEqual(h.begin(0, 7), .invalid, "a duplicate is invalid even when the end is full")
    XCTAssertEqual(
      h.begin(0, 8, deadline: 10, now: 10), .expired,
      "an expired deadline is reported even when the end is full")
    XCTAssertEqual(
      h.begin(0, 7, deadline: 10, now: 10), .expired,
      "deadline evidence precedes duplicate evidence")
    XCTAssertEqual(h.calls.count(end: 0), 1)
    XCTAssertNotNil(h.open(1, 9))
    XCTAssertEqual(h.calls.boundCount, 2)
    XCTAssertEqual(
      h.begin(2, 10, deadline: 10, now: 10), .noSpace,
      "pool storage is measured before validation for a newly bound end")
    XCTAssertEqual(h.calls.count(end: 2), 0)
  }

  func testAReservationThePortHasNoRoomForIsGivenUp() {
    let h = CallSpaceHarness(channels: 2, tables: 1, callsPerEnd: 2, operations: 4)
    guard case .reserved(let reservation) = h.begin(1, 9, deadline: 50) else {
      return XCTFail("the call was refused")
    }
    XCTAssertEqual(h.calls.nextDeadline, 50)
    XCTAssertTrue(h.calls.abandon(end: 1, reservation))
    XCTAssertFalse(h.calls.abandon(end: 1, reservation))
    XCTAssertEqual(h.calls.boundCount, 0)
    XCTAssertEqual(h.calls.nextDeadline, .max)
    XCTAssertNotNil(h.open(0, 9), "the table went back to the pool")
  }

  func testADeadlineAlreadyPassedReservesNothing() {
    let h = CallSpaceHarness(channels: 2, tables: 1, callsPerEnd: 2, operations: 4)
    XCTAssertEqual(h.begin(0, 4, deadline: 10, now: 10), .expired)
    XCTAssertEqual(h.calls.boundCount, 0)
    XCTAssertEqual(h.calls.nextDeadline, .max)
  }

  func testExpiryEndsExactlyTheCallsThatAreDue() {
    let h = CallSpaceHarness(channels: 8, tables: 8, callsPerEnd: 4, operations: 32)
    XCTAssertNotNil(h.open(0, 1, deadline: 300))
    XCTAssertNotNil(h.open(5, 1, deadline: 100))
    XCTAssertNotNil(h.open(5, 2, deadline: 400))
    XCTAssertNotNil(h.open(9, 1, deadline: 200))
    XCTAssertNotNil(h.open(9, 2))
    XCTAssertEqual(h.calls.nextDeadline, 100)
    var ended: [(end: Int, transaction: UInt64)] = []
    let space = UnsafePointer(h.host.channels)
    func collect(_ pending: PendingChannelCall, _: inout ChannelPair, _ header: UnsafePointer<ObjectHeader>) {
      ended.append((space.pointee.end(of: header)!, pending.transaction))
    }
    XCTAssertEqual(h.calls.expire(now: 99, limit: 16, ended: collect), 0)
    XCTAssertEqual(h.calls.expire(now: 250, limit: 16, ended: collect), 2)
    XCTAssertEqual(ended.map(\.end).sorted(), [5, 9])
    XCTAssertTrue(ended.allSatisfy { $0.transaction == 1 })
    XCTAssertEqual(h.calls.nextDeadline, 300)
    XCTAssertEqual(h.calls.match(end: 5, transaction: 1, now: 250), .none, "a late reply is no reply")
    XCTAssertTrue(h.calls.wouldMatch(end: 9, transaction: 2), "a call without a deadline stays")
    // A bounded pass stops at its limit and the rest stays due.
    XCTAssertEqual(h.calls.expire(now: 1_000, limit: 1, ended: collect), 1)
    XCTAssertEqual(h.calls.nextDeadline, 400)
    XCTAssertEqual(h.calls.expire(now: 1_000, limit: 16, ended: collect), 1)
    XCTAssertEqual(h.calls.nextDeadline, .max)
    XCTAssertEqual(h.calls.boundCount, 1)
  }

  func testAReplyAfterTheDeadlineEndsTheCallAsExpired() {
    let h = CallSpaceHarness(channels: 2, tables: 1, callsPerEnd: 2, operations: 4)
    let operation = h.open(0, 6, deadline: 40)
    guard case .expired(let pending) = h.calls.match(end: 0, transaction: 6, now: 40) else {
      return XCTFail("the deadline did not win")
    }
    XCTAssertEqual(pending.operation, operation)
    XCTAssertEqual(h.calls.nextDeadline, .max)
    XCTAssertEqual(h.calls.expire(now: 100, limit: 4) { _, _, _ in XCTFail("it ended twice") }, 0)
  }

  func testCancellationTakesOnlyItsOwnCall() {
    let h = CallSpaceHarness(channels: 2, tables: 2, callsPerEnd: 4, operations: 8)
    let first = h.open(0, 1, deadline: 10)!
    let second = h.open(0, 2, deadline: 20)!
    XCTAssertNil(h.calls.cancel(end: 1, operation: first), "the call is not on that end")
    XCTAssertEqual(h.calls.cancel(end: 0, operation: first)?.transaction, 1)
    XCTAssertNil(h.calls.cancel(end: 0, operation: first))
    XCTAssertEqual(h.calls.nextDeadline, 20)
    XCTAssertEqual(h.calls.match(end: 0, transaction: 1, now: 0), .none, "its reply is discarded")
    XCTAssertEqual(h.calls.cancel(end: 0, operation: second)?.transaction, 2)
    XCTAssertEqual(h.calls.boundCount, 0)
  }

  func testACloseTakesEveryCallOfTheEnd() {
    let h = CallSpaceHarness(channels: 2, tables: 2, callsPerEnd: 4, operations: 8)
    for transaction in 1...3 as ClosedRange<UInt64> {
      XCTAssertNotNil(h.open(2, transaction, deadline: 100 * transaction))
    }
    XCTAssertNotNil(h.open(3, 1, deadline: 50))
    var taken: Set<UInt64> = []
    while let pending = h.calls.takeClosed(end: 2) { taken.insert(pending.transaction) }
    XCTAssertEqual(taken, [1, 2, 3])
    XCTAssertEqual(h.calls.count(end: 2), 0)
    XCTAssertEqual(h.calls.count(end: 3), 1, "the peer's own calls are its own")
    XCTAssertEqual(h.calls.nextDeadline, 50)
  }

  /// Any interleaving of calls beginning and ending keeps every call
  /// findable, ends each once and keeps the earliest deadline exact.
  func testTheSpaceAgreesWithAModelUnderRandomUse() {
    let ends = 24
    let h = CallSpaceHarness(channels: ends / 2, tables: 10, callsPerEnd: 3, operations: 64)
    var generator = SystemRandomNumberGenerator()
    var model: [Int: [UInt64: (deadline: UInt64, operation: PortOperation)]] = [:]
    var now: UInt64 = 1
    func earliest() -> UInt64 {
      model.values.flatMap { $0.values.map(\.deadline) }.min() ?? .max
    }
    for _ in 0..<20_000 {
      let end = Int.random(in: 0..<ends, using: &generator)
      let transaction = UInt64.random(in: 1...4, using: &generator)
      switch Int.random(in: 0..<10, using: &generator) {
      case 0..<5:
        let deadline =
          Bool.random(using: &generator) ? UInt64.max : now + UInt64.random(in: 1...40, using: &generator)
        let known = model[end]?[transaction] != nil
        let full = (model[end]?.count ?? 0) == 3
        let dry = model[end] == nil && model.count == 10
        if let operation = h.open(end, transaction, deadline: deadline, now: now) {
          XCTAssertFalse(known || full || dry)
          model[end, default: [:]][transaction] = (deadline, operation)
        } else {
          XCTAssertTrue(known || full || dry)
        }
      case 5..<7:
        let matched = h.calls.match(end: end, transaction: transaction, now: now)
        if let entry = model[end]?[transaction] {
          switch matched {
          case .matched(let pending), .expired(let pending):
            XCTAssertEqual(pending.operation, entry.operation)
          case .none: XCTFail("a live call was not found")
          }
          h.finish(entry.operation)
          model[end]?[transaction] = nil
        } else {
          XCTAssertEqual(matched, .none)
        }
      case 7:
        if let entry = model[end]?[transaction] {
          XCTAssertEqual(h.calls.cancel(end: end, operation: entry.operation)?.transaction, transaction)
          h.finish(entry.operation)
          model[end]?[transaction] = nil
        }
      case 8:
        now += UInt64.random(in: 0...15, using: &generator)
        var due = 0
        for (end, calls) in model {
          for (transaction, entry) in calls where entry.deadline <= now {
            due += 1
            _ = (end, transaction)
          }
        }
        let space = UnsafePointer(h.host.channels)
        var ended: [(Int, PendingChannelCall)] = []
        XCTAssertEqual(
          h.calls.expire(now: now, limit: .max) { pending, _, header in
            ended.append((space.pointee.end(of: header)!, pending))
          }, due)
        for (end, pending) in ended {
          XCTAssertEqual(model[end]?[pending.transaction]?.operation, pending.operation)
          XCTAssertLessThanOrEqual(pending.deadline, now)
          h.finish(pending.operation)
          model[end]?[pending.transaction] = nil
        }
      default:
        while let pending = h.calls.takeClosed(end: end) {
          XCTAssertEqual(model[end]?[pending.transaction]?.operation, pending.operation)
          h.finish(pending.operation)
          model[end]?[pending.transaction] = nil
        }
        XCTAssertTrue(model[end]?.isEmpty ?? true)
      }
      model = model.filter { !$0.value.isEmpty }
      XCTAssertEqual(h.calls.nextDeadline, earliest())
      XCTAssertEqual(h.calls.boundCount, model.count)
      XCTAssertEqual(h.calls.count(end: end), model[end]?.count ?? 0)
    }
  }
}
