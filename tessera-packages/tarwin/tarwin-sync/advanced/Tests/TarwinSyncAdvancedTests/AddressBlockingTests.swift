import XCTest

@testable import TarwinSync
@testable import TarwinSyncAdvanced

private struct ScopedAddressWakeFailure: Error {}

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
  /// A scoped address wake pairs the body result with exact woken-count
  /// evidence on normal return. The body runs before publication, and the
  /// queued waiter's exact ready edge reaches the scheduler machine inside
  /// the publication's bucket critical section before the scoped result
  /// escapes.
  func testScopedWakeReturnsEvidenceAndPublishesAfterBody() throws {
    let fixture = try XCTUnwrap(AddressBlockingFixture())
    var machine = AddressBlockingTestMachine()
    let key = WaitAddress(frame: 81, offset: 0)

    machine.onPark = { machine, _ in
      var machine = machine
      var bodySawQueuedWaiter = false
      // The body must not touch the machine through the same variable the
      // inout publication uses; the machine is a class, so a second reference
      // is the same object without an overlapping access.
      let machineRead = machine
      let result: BlockingScopedAddressWakeResult<Int> =
        fixture.queue.pointee.withWakeBlocking(key, count: 1, machine: &machine) {
          bodySawQueuedWaiter = machineRead.readyCount(reason: .woken) == 0
          return 42
        }
      if case .woken(let value, count: let woken) = consume result {
        XCTAssertTrue(bodySawQueuedWaiter)
        XCTAssertEqual(value, 42)
        XCTAssertEqual(woken, 1)
      } else {
        XCTFail("scoped address wake did not preserve woken evidence")
      }
      XCTAssertEqual(machine.readyCount(reason: .woken), 1)
      return .woken
    }

    XCTAssertEqual(
      fixture.queue.pointee.waitBlocking(
        slot: 0, key: key, width: 4, expected: 3, machine: &machine,
        load: { 3 }, now: { 0 }),
      .woken)
  }

  /// An invalid wake key is exact upfront refusal: no body runs and the
  /// queue is never mutated, because key validity does not depend on the
  /// body.
  func testScopedWakeInvalidKeyRunsNoBody() throws {
    let fixture = try XCTUnwrap(AddressBlockingFixture())
    var machine = AddressBlockingTestMachine()
    // Offset 2 is not naturally aligned for the 32-bit wake width.
    let key = WaitAddress(frame: 82, offset: 2)
    var bodyRuns = 0

    let result: BlockingScopedAddressWakeResult<Int> =
      fixture.queue.pointee.withWakeBlocking(key, count: 1, machine: &machine) {
        bodyRuns += 1
        return 1
      }
    guard case .invalid = consume result else {
      return XCTFail("invalid scoped address wake was not refused")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertTrue(machine.changes.isEmpty)
  }

  /// A throwing scoped publisher still performs its address wake before the
  /// error escapes: the queued waiter's ready edge is published exactly as
  /// on the success path, and no result exists.
  func testScopedWakePublishesAcrossThrow() throws {
    let fixture = try XCTUnwrap(AddressBlockingFixture())
    var machine = AddressBlockingTestMachine()
    let key = WaitAddress(frame: 83, offset: 0)

    machine.onPark = { machine, _ in
      var machine = machine
      var bodyRuns = 0
      do {
        let throwing: BlockingScopedAddressWakeResult<Int> =
          try fixture.queue.pointee.withWakeBlocking(key, count: 1, machine: &machine) { () -> Int in
            bodyRuns += 1
            throw ScopedAddressWakeFailure()
          }
        _ = consume throwing
        XCTFail("throwing scoped address wake returned normally")
      } catch {
        XCTAssertTrue(error is ScopedAddressWakeFailure)
      }
      XCTAssertEqual(bodyRuns, 1)
      XCTAssertEqual(machine.readyCount(reason: .woken), 1)
      return .woken
    }

    XCTAssertEqual(
      fixture.queue.pointee.waitBlocking(
        slot: 0, key: key, width: 4, expected: 3, machine: &machine,
        load: { 3 }, now: { 0 }),
      .woken)
  }

  /// A scoped object-signal publication pairs the body result with the exact
  /// count of level-matched waiters; unrelated bits never release waiters,
  /// so a zero count is exact evidence rather than lost publication.
  func testScopedObjectSignalReturnsExactLevelMatchEvidence() throws {
    let fixture = try XCTUnwrap(AddressBlockingFixture())
    var machine = AddressBlockingTestMachine()
    let key = WaitAddress(frame: 84, offset: 0)

    machine.onPark = { machine, _ in
      var machine = machine
      // Bits outside the armed mask release nothing.
      let unrelated: BlockingScopedObjectSignalResult<Int> =
        fixture.queue.pointee.withObjectSignalBlocking(key, signals: 0x10, machine: &machine) { 7 }
      if case .signaled(let firstValue, woken: let firstWoken) = consume unrelated {
        XCTAssertEqual(firstValue, 7)
        XCTAssertEqual(firstWoken, 0)
      } else {
        XCTFail("unrelated scoped object signal lost its evidence")
      }
      XCTAssertEqual(machine.readyCount(reason: .woken), 0)

      let matching: BlockingScopedObjectSignalResult<Int> =
        fixture.queue.pointee.withObjectSignalBlocking(key, signals: 0x4, machine: &machine) { 8 }
      if case .signaled(let value, woken: let woken) = consume matching {
        XCTAssertEqual(value, 8)
        XCTAssertEqual(woken, 1)
      } else {
        XCTFail("matching scoped object signal lost its evidence")
      }
      XCTAssertEqual(machine.readyCount(reason: .woken), 1)
      return .woken
    }

    XCTAssertEqual(
      fixture.queue.pointee.objectWaitBlocking(
        slot: 0, key: key, objectMask: 0x4, machine: &machine,
        load: { 0 }, now: { 0 }),
      .signaled(0x4))
  }

  /// The interrupt-safe scoped wake keeps the body outside the architecture
  /// mask and uses one mask/restore pair for the publication's bucket
  /// critical section, including its in-gate ready forwarding.
  func testScopedWakeInterruptsMasksBucketSectionOnly() throws {
    let fixture = try XCTUnwrap(AddressBlockingFixture())
    var machine = AddressBlockingTestMachine()
    let key = WaitAddress(frame: 85, offset: 0)
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 55
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    machine.onPark = { machine, _ in
      var machine = machine
      let result: BlockingScopedAddressWakeResult<Int> =
        fixture.queue.pointee.withWakeBlockingInterrupts(
          key, count: 1, machine: &machine, mask: mask, restore: restore
        ) {
          XCTAssertTrue(events.isEmpty)
          return 3
        }
      if case .woken(_, count: 1) = consume result {
        XCTAssertEqual(events, ["mask", "restore:55"])
      } else {
        XCTFail("masked scoped wake did not preserve woken evidence")
      }
      return .woken
    }

    XCTAssertEqual(
      fixture.queue.pointee.waitBlocking(
        slot: 0, key: key, width: 4, expected: 3, machine: &machine,
        load: { 3 }, now: { 0 }),
      .woken)
  }
}
