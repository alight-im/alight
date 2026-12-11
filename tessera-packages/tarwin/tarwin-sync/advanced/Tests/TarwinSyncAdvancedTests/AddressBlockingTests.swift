import XCTest

@testable import TarwinSync
@testable import TarwinSyncAdvanced

private final class AddressBlockingFixture: @unchecked Sendable {
  let buckets: UnsafeMutableBufferPointer<AddressBucket>
  let sleepers: UnsafeMutableBufferPointer<AddressSleeper>
  let queue: UnsafeMutablePointer<AddressQueue>

  init?(bucketCount: Int = 2, sleeperCount: Int = 2) {
    buckets = .allocate(capacity: bucketCount)
    sleepers = .allocate(capacity: sleeperCount)
    for index in buckets.indices {
      buckets.baseAddress!.advanced(by: index).initialize(to: AddressBucket())
    }
    for index in sleepers.indices {
      sleepers.baseAddress!.advanced(by: index).initialize(to: AddressSleeper())
    }
    queue = .allocate(capacity: 1)
    guard let value = AddressQueue(buckets: buckets, sleepers: sleepers, pageBytes: 4096) else {
      queue.deallocate()
      return nil
    }
    queue.initialize(to: value)
  }

  deinit {
    queue.deinitialize(count: 1)
    queue.deallocate()
    for index in buckets.indices { buckets.baseAddress!.advanced(by: index).deinitialize(count: 1) }
    for index in sleepers.indices { sleepers.baseAddress!.advanced(by: index).deinitialize(count: 1) }
    buckets.deallocate()
    sleepers.deallocate()
  }
}

private final class AddressBlockingTestMachine: AddressBlockingMachine, @unchecked Sendable {
  var end = BlockingParkEnd.woken
  var parks: [SleepTicket] = []
  var finished: [SleepTicket] = []
  var changes: [AddressChange] = []
  var onPark: ((AddressBlockingTestMachine, SleepTicket) -> BlockingParkEnd)?

  func publishAddressChange(_ change: AddressChange) {
    changes.append(change)
  }

  func parkAddress(_ ticket: SleepTicket, deadline: UInt64) -> BlockingParkEnd {
    parks.append(ticket)
    if let onPark { return onPark(self, ticket) }
    return end
  }

  func finishAddressPark(_ ticket: SleepTicket) {
    finished.append(ticket)
  }

  func readyCount(reason: WaitEnd) -> Int {
    changes.reduce(0) { count, change in
      if case .ready(_, from: _, owner: _, reason: let observedReason) = change, observedReason == reason {
        return count + 1
      }
      return count
    }
  }
}

final class AddressBlockingTests: XCTestCase {
  /// The adapter resolves a timeout answer through the queue. When the wake
  /// already removed the exact ticket, primitive order says the wait is woken
  /// even though the scheduler edge that resumed the thread was its timeout.
  func testTimeoutLosingToWakeReportsWoken() throws {
    let fixture = try XCTUnwrap(AddressBlockingFixture())
    var machine = AddressBlockingTestMachine()
    let key = WaitAddress(frame: 71, offset: 0)
    machine.onPark = { machine, _ in
      XCTAssertEqual(
        fixture.queue.pointee.wake(key, count: 1) { machine.publishAddressChange($0) }, 1)
      return .timeout
    }

    XCTAssertEqual(
      fixture.queue.pointee.waitBlocking(
        slot: 0, key: key, width: 4, expected: 3, deadline: 100,
        machine: &machine, load: { 3 }, now: { 0 }),
      .woken)
    XCTAssertEqual(machine.parks.count, 1)
    XCTAssertEqual(machine.finished, machine.parks)
    XCTAssertEqual(machine.readyCount(reason: .woken), 1)
    XCTAssertEqual(machine.readyCount(reason: .timeout), 0)
  }

  /// Cancellation has the same exactly-once race: a wake already serialized
  /// in the bucket wins over the cancellation edge that resumed the waiter.
  func testCancellationLosingToWakeReportsWoken() throws {
    let fixture = try XCTUnwrap(AddressBlockingFixture())
    var machine = AddressBlockingTestMachine()
    let key = WaitAddress(frame: 72, offset: 0)
    machine.onPark = { machine, _ in
      XCTAssertEqual(
        fixture.queue.pointee.wake(key, count: 1) { machine.publishAddressChange($0) }, 1)
      return .cancelled
    }

    XCTAssertEqual(
      fixture.queue.pointee.waitBlocking(
        slot: 0, key: key, width: 4, expected: 4, machine: &machine,
        load: { 4 }, now: { 0 }),
      .woken)
    XCTAssertEqual(machine.readyCount(reason: .woken), 1)
    XCTAssertEqual(machine.readyCount(reason: .cancelled), 0)
  }

  /// When timeout wins, the adapter performs the queue removal itself and a
  /// later wake finds no stale waiter in the fixed slot.
  func testTimeoutWinningRetractsPrimitiveTicket() throws {
    let fixture = try XCTUnwrap(AddressBlockingFixture())
    var machine = AddressBlockingTestMachine()
    machine.end = .timeout
    let key = WaitAddress(frame: 73, offset: 0)

    XCTAssertEqual(
      fixture.queue.pointee.waitBlocking(
        slot: 0, key: key, width: 4, expected: 5, deadline: 100,
        machine: &machine, load: { 5 }, now: { 0 }),
      .timeout)
    XCTAssertEqual(machine.readyCount(reason: .timeout), 1)
    XCTAssertEqual(
      fixture.queue.pointee.wake(key, count: 1) { machine.publishAddressChange($0) }, 0)
    XCTAssertEqual(machine.finished, machine.parks)
  }

  /// Immediate admission failure neither parks nor fabricates a scheduler
  /// block/ready pair.
  func testBadStateDoesNotParkOrPublishBlock() throws {
    let fixture = try XCTUnwrap(AddressBlockingFixture())
    var machine = AddressBlockingTestMachine()
    let key = WaitAddress(frame: 74, offset: 0)

    XCTAssertEqual(
      fixture.queue.pointee.waitBlocking(
        slot: 0, key: key, width: 4, expected: 6, machine: &machine,
        load: { 7 }, now: { 0 }),
      .badState)
    XCTAssertTrue(machine.parks.isEmpty)
    XCTAssertTrue(machine.changes.isEmpty)
    XCTAssertTrue(machine.finished.isEmpty)
  }

  /// Object cancellation that loses to publication still returns the frozen
  /// signal word of that publication rather than timeout evidence or a later
  /// sample.
  func testObjectCancellationLosingToWakeReturnsFrozenSignals() throws {
    let fixture = try XCTUnwrap(AddressBlockingFixture())
    var machine = AddressBlockingTestMachine()
    let key = WaitAddress(frame: 75, offset: 0)
    machine.onPark = { machine, _ in
      XCTAssertEqual(
        fixture.queue.pointee.wakeObject(key, signals: 0x2c) {
          machine.publishAddressChange($0)
        },
        1)
      return .cancelled
    }

    XCTAssertEqual(
      fixture.queue.pointee.objectWaitBlocking(
        slot: 0, key: key, objectMask: 0x4, machine: &machine,
        load: { 0 }, now: { 0 }),
      .signaled(0x2c))
    XCTAssertEqual(machine.readyCount(reason: .woken), 1)
    XCTAssertEqual(machine.readyCount(reason: .cancelled), 0)
  }

  /// Requeue publication reaches the machine as exact queue evidence: the
  /// leading waiter is ready while the moved waiter keeps the same ticket and
  /// receives the target owner transition.
  func testRequeueBlockingPublishesExactMoveEvidence() throws {
    let fixture = try XCTUnwrap(AddressBlockingFixture())
    var machine = AddressBlockingTestMachine()
    let source = WaitAddress(frame: 76, offset: 0)
    let target = WaitAddress(frame: 77, offset: 0)
    machine.end = .cancelled

    XCTAssertEqual(
      fixture.queue.pointee.waitBlocking(
        slot: 0, key: source, width: 4, expected: 8, machine: &machine,
        load: { 8 }, now: { 0 }),
      .cancelled)
    machine.changes.removeAll()
    machine.parks.removeAll()
    machine.finished.removeAll()

    machine.onPark = { machine, _ in
      var machine = machine
      let counts = fixture.queue.pointee.requeueBlocking(
        from: source, wake: 0, to: target, move: 1, machine: &machine, newOwner: { 9 })
      XCTAssertEqual(counts?.woken, 0)
      XCTAssertEqual(counts?.moved, 1)
      return .cancelled
    }
    XCTAssertEqual(
      fixture.queue.pointee.waitBlocking(
        slot: 0, key: source, width: 4, expected: 8, machine: &machine,
        load: { 8 }, now: { 0 }),
      .cancelled)

    guard case .move(let ticket, from: let from, to: let to, oldOwner: 0, newOwner: 9) = machine.changes.first(
      where: { change in
        if case .move = change { return true }
        return false
      })
    else { return XCTFail("requeue did not publish exact move evidence") }
    XCTAssertEqual(from, source)
    XCTAssertEqual(to, target)
    XCTAssertEqual(ticket, machine.parks[0])
  }
}
