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

  /// A scoped requeue pairs its body result with exact wake/move evidence.
  /// The arbitrary body completes before publication, while the target owner
  /// sample remains a publication-edge decision rather than a pre-body sample.
  func testScopedRequeueReturnsEvidenceAndPublishesAfterBody() throws {
    let fixture = try XCTUnwrap(AddressBlockingFixture(bucketCount: 4, sleeperCount: 4))
    var machine = AddressBlockingTestMachine()
    let source = WaitAddress(frame: 90, offset: 8)
    let target = WaitAddress(frame: 91, offset: 16)
    var tickets: [SleepTicket] = []
    for slot in 0..<3 {
      guard
        case .blocked(let ticket) = fixture.queue.pointee.arm(
          slot: slot, key: source, width: 4, expected: 0, deadline: .max,
          load: { 0 }, now: { 0 }, change: { machine.publishAddressChange($0) })
      else { return XCTFail("source waiter \(slot) was not admitted") }
      tickets.append(ticket)
    }
    machine.changes.removeAll()
    var ownerSamples = 0
    var bodySawNoPublication = false
    let machineRead = machine

    let result: BlockingScopedAddressRequeueResult<Int> =
      fixture.queue.pointee.withRequeueBlocking(
        from: source, wake: 1, to: target, move: 1, machine: &machine,
        newOwner: {
          ownerSamples += 1
          return 91
        }
      ) {
        bodySawNoPublication = machineRead.changes.isEmpty && ownerSamples == 0
        return 42
      }

    guard case .requeued(let value, woken: let woken, moved: let moved) = consume result
    else { return XCTFail("scoped requeue did not preserve exact evidence") }
    XCTAssertEqual(value, 42)
    XCTAssertEqual(woken, 1)
    XCTAssertEqual(moved, 1)
    XCTAssertTrue(bodySawNoPublication)
    XCTAssertEqual(ownerSamples, 1)

    guard machine.changes.count == 2 else {
      return XCTFail("scoped requeue published \(machine.changes.count) edges, not ready+move")
    }
    if case .ready(let ticket, from: let from, owner: _, reason: let reason) = machine.changes[0] {
      XCTAssertEqual(ticket, tickets[0])
      XCTAssertTrue(from.same(source))
      XCTAssertEqual(reason, .woken)
    } else {
      XCTFail("first scoped requeue edge was not exact ready evidence")
    }
    if case .move(
      let ticket, from: let from, to: let to, oldOwner: 0, newOwner: 91) = machine.changes[1]
    {
      XCTAssertEqual(ticket, tickets[1])
      XCTAssertTrue(from.same(source))
      XCTAssertTrue(to.same(target))
    } else {
      XCTFail("second scoped requeue edge was not exact move evidence")
    }

    // The waiter beyond both counts remains asleep on the source key.
    machine.changes.removeAll()
    XCTAssertTrue(
      fixture.queue.pointee.finish(tickets[2], reason: .timeout) {
        machine.publishAddressChange($0)
      })
  }

  /// A statically invalid requeue key shape is exact upfront refusal: no body
  /// runs and the queue publishes nothing. Distinctness is part of the static
  /// shape because the operation itself always rejects source == target.
  func testScopedRequeueInvalidKeysRunNoBody() throws {
    let fixture = try XCTUnwrap(AddressBlockingFixture())
    var machine = AddressBlockingTestMachine()
    let key = WaitAddress(frame: 92, offset: 0)
    var bodyRuns = 0

    let result: BlockingScopedAddressRequeueResult<Int> =
      fixture.queue.pointee.withRequeueBlocking(
        from: key, wake: 1, to: key, move: 1, machine: &machine
      ) {
        bodyRuns += 1
        return 1
      }
    guard case .invalid = consume result else {
      return XCTFail("same-key scoped requeue was not refused upfront")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertTrue(machine.changes.isEmpty)
  }

  /// Width incompatibility is live-selection evidence, not static key
  /// invalidity. The body result is preserved, no waiter is woken or moved,
  /// and the exact wide waiter remains asleep at the source for a later wake.
  func testScopedRequeueIncompatibleWideTargetIsAtomicEvidence() throws {
    let fixture = try XCTUnwrap(AddressBlockingFixture(bucketCount: 4, sleeperCount: 2))
    var machine = AddressBlockingTestMachine()
    let source = WaitAddress(frame: 93, offset: 8)
    let target32Only = WaitAddress(frame: 94, offset: 20)
    guard
      case .blocked(let ticket) = fixture.queue.pointee.arm(
        slot: 0, key: source, width: 8, expected: 0, deadline: .max,
        load: { 0 }, now: { 0 }, change: { machine.publishAddressChange($0) })
    else { return XCTFail("wide source waiter was not admitted") }
    machine.changes.removeAll()

    let result: BlockingScopedAddressRequeueResult<Int> =
      fixture.queue.pointee.withRequeueBlocking(
        from: source, wake: 0, to: target32Only, move: 1, machine: &machine
      ) { 17 }
    guard case .incompatibleTarget(let value) = consume result else {
      return XCTFail("wide scoped requeue did not report exact refusal evidence")
    }
    XCTAssertEqual(value, 17)
    XCTAssertTrue(machine.changes.isEmpty)
    XCTAssertTrue(
      fixture.queue.pointee.finish(ticket, reason: .timeout) {
        machine.publishAddressChange($0)
      })
  }

  /// A throwing scoped requeue body does not strand the publication: the
  /// deferred requeue still wakes and moves its exact FIFO selection before
  /// the error escapes.
  func testScopedRequeuePublishesAcrossThrow() throws {
    let fixture = try XCTUnwrap(AddressBlockingFixture(bucketCount: 4, sleeperCount: 4))
    var machine = AddressBlockingTestMachine()
    let source = WaitAddress(frame: 95, offset: 0)
    let target = WaitAddress(frame: 96, offset: 0)
    for slot in 0..<2 {
      guard
        case .blocked = fixture.queue.pointee.arm(
          slot: slot, key: source, width: 4, expected: 0, deadline: .max,
          load: { 0 }, now: { 0 }, change: { machine.publishAddressChange($0) })
      else { return XCTFail("source waiter \(slot) was not admitted") }
    }
    machine.changes.removeAll()
    var bodyRuns = 0

    do {
      let throwing: BlockingScopedAddressRequeueResult<Int> =
        try fixture.queue.pointee.withRequeueBlocking(
          from: source, wake: 1, to: target, move: 1, machine: &machine
        ) { () -> Int in
          bodyRuns += 1
          throw ScopedAddressWakeFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped requeue returned normally")
    } catch {
      XCTAssertTrue(error is ScopedAddressWakeFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(machine.readyCount(reason: .woken), 1)
    XCTAssertTrue(machine.changes.contains { change in
      if case .move = change { return true }
      return false
    })
  }

  /// The interrupt-safe scoped requeue keeps the body outside the mask and
  /// uses one mask/restore pair across the complete ordered two-bucket
  /// publication edge, including width validation and scheduler forwarding.
  func testScopedRequeueInterruptsMasksOrderedBucketSectionOnly() throws {
    let fixture = try XCTUnwrap(AddressBlockingFixture(bucketCount: 4, sleeperCount: 2))
    var machine = AddressBlockingTestMachine()
    let source = WaitAddress(frame: 97, offset: 0)
    let target = WaitAddress(frame: 98, offset: 0)
    guard
      case .blocked = fixture.queue.pointee.arm(
        slot: 0, key: source, width: 4, expected: 0, deadline: .max,
        load: { 0 }, now: { 0 }, change: { machine.publishAddressChange($0) })
    else { return XCTFail("source waiter was not admitted") }
    machine.changes.removeAll()
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 66
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let result: BlockingScopedAddressRequeueResult<Int> =
      fixture.queue.pointee.withRequeueBlockingInterrupts(
        from: source, wake: 0, to: target, move: 1, machine: &machine,
        mask: mask, restore: restore
      ) {
        XCTAssertTrue(events.isEmpty)
        return 5
      }
    guard case .requeued(_, woken: 0, moved: 1) = consume result else {
      return XCTFail("masked scoped requeue did not preserve move evidence")
    }
    XCTAssertEqual(events, ["mask", "restore:66"])
    XCTAssertTrue(machine.changes.contains { change in
      if case .move(_, from: let from, to: let to, oldOwner: _, newOwner: _) = change {
        return from.same(source) && to.same(target)
      }
      return false
    })
  }


  /// A scoped physical-address wait runs its consumer body only after the
  /// exact wake edge has won the scheduler race. Here the scheduler answer is
  /// a timeout, but the wake serialized first, so the positive edge is exact
  /// and the body observes publication evidence before it starts.
  func testScopedAddressWaitRunsBodyAfterExactWake() throws {
    let fixture = try XCTUnwrap(AddressBlockingFixture())
    var machine = AddressBlockingTestMachine()
    let machineRead = machine
    let key = WaitAddress(frame: 101, offset: 0)
    machine.onPark = { machine, _ in
      XCTAssertEqual(
        fixture.queue.pointee.wake(key, count: 1) { machine.publishAddressChange($0) }, 1)
      return .timeout
    }
    var bodySawWake = false

    let result: BlockingScopedAddressWaitResult<Int> =
      fixture.queue.pointee.withWaitBlocking(
        slot: 0, key: key, width: 4, expected: 3, machine: &machine,
        load: { 3 }, now: { 0 }
      ) {
        bodySawWake = machineRead.readyCount(reason: .woken) == 1
        return 42
      }
    guard case .woken(let value) = consume result else {
      return XCTFail("scoped address wait did not report its exact wake")
    }
    XCTAssertEqual(value, 42)
    XCTAssertTrue(bodySawWake)
    XCTAssertEqual(machine.readyCount(reason: .timeout), 0)
  }

  /// Timeout and invalid admission are not positive observation evidence.
  /// Neither runs the scoped body; a winning timeout also retracts the exact
  /// ticket, so a later publication finds no waiter.
  func testScopedAddressWaitRefusalsRunNoBody() throws {
    let fixture = try XCTUnwrap(AddressBlockingFixture())
    var machine = AddressBlockingTestMachine()
    machine.end = .timeout
    let key = WaitAddress(frame: 102, offset: 0)
    var bodyRuns = 0

    let timedOut: BlockingScopedAddressWaitResult<Int> =
      fixture.queue.pointee.withWaitBlocking(
        slot: 0, key: key, width: 4, expected: 4, machine: &machine,
        load: { 4 }, now: { 0 }
      ) {
        bodyRuns += 1
        return 1
      }
    guard case .timeout = consume timedOut else {
      return XCTFail("scoped address wait did not preserve timeout evidence")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(machine.readyCount(reason: .timeout), 1)
    XCTAssertEqual(
      fixture.queue.pointee.wake(key, count: 1) { machine.publishAddressChange($0) }, 0)

    machine.changes.removeAll()
    let invalid: BlockingScopedAddressWaitResult<Int> =
      fixture.queue.pointee.withWaitBlocking(
        slot: 0, key: key, width: 3, expected: 4, machine: &machine,
        load: { 4 }, now: { 0 }
      ) {
        bodyRuns += 1
        return 1
      }
    guard case .invalid = consume invalid else {
      return XCTFail("invalid scoped address wait was not preserved")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertTrue(machine.changes.isEmpty)
  }

  /// A scoped object wait supplies the frozen publication word to its body.
  /// Even when the scheduler answer is cancellation after publication already
  /// serialized, the exact signal edge wins and the body cannot observe a
  /// later racy object sample.
  func testScopedObjectWaitBodyReceivesFrozenPublicationWord() throws {
    let fixture = try XCTUnwrap(AddressBlockingFixture())
    var machine = AddressBlockingTestMachine()
    let key = WaitAddress(frame: 103, offset: 0)
    machine.onPark = { machine, _ in
      XCTAssertEqual(
        fixture.queue.pointee.wakeObject(key, signals: 0x2c) {
          machine.publishAddressChange($0)
        },
        1)
      return .cancelled
    }
    var bodySnapshots: [UInt32] = []

    let result: BlockingScopedObjectWaitResult<Int> =
      fixture.queue.pointee.withObjectWaitBlocking(
        slot: 0, key: key, objectMask: 0x4, machine: &machine,
        load: { 0 }, now: { 0 }
      ) { signals in
        bodySnapshots.append(signals)
        return Int(signals) + 1
      }
    guard case .signaled(let value, signals: let signals) = consume result else {
      return XCTFail("scoped object wait did not report exact signal evidence")
    }
    XCTAssertEqual(value, 0x2d)
    XCTAssertEqual(signals, 0x2c)
    XCTAssertEqual(bodySnapshots, [0x2c])
    XCTAssertEqual(machine.readyCount(reason: .cancelled), 0)
  }

  /// Object timeout is refusal evidence, not a satisfying signal. It runs no
  /// body and retracts the exact waiter, so a later matching object
  /// publication is a complete empty publication.
  func testScopedObjectWaitTimeoutRunsNoBodyAndRetracts() throws {
    let fixture = try XCTUnwrap(AddressBlockingFixture())
    var machine = AddressBlockingTestMachine()
    machine.end = .timeout
    let key = WaitAddress(frame: 104, offset: 0)
    var bodyRuns = 0

    let result: BlockingScopedObjectWaitResult<Int> =
      fixture.queue.pointee.withObjectWaitBlocking(
        slot: 0, key: key, objectMask: 0x8, machine: &machine,
        load: { 0 }, now: { 0 }
      ) { _ in
        bodyRuns += 1
        return 1
      }
    guard case .timeout = consume result else {
      return XCTFail("scoped object wait did not preserve timeout evidence")
    }
    XCTAssertEqual(bodyRuns, 0)
    machine.changes.removeAll()
    XCTAssertEqual(
      fixture.queue.pointee.wakeObject(key, signals: 0x8) {
        machine.publishAddressChange($0)
      },
      0)
  }

  /// A throwing scoped object consumer does not synthesize a second signal
  /// publication or hide the one already consumed: exactly the original wake
  /// edge exists when the error escapes.
  func testScopedObjectWaitThrowingBodyDoesNotRepublish() throws {
    let fixture = try XCTUnwrap(AddressBlockingFixture())
    var machine = AddressBlockingTestMachine()
    let key = WaitAddress(frame: 105, offset: 0)
    machine.onPark = { machine, _ in
      XCTAssertEqual(
        fixture.queue.pointee.wakeObject(key, signals: 0x10) {
          machine.publishAddressChange($0)
        },
        1)
      return .woken
    }
    var bodyRuns = 0

    do {
      let throwing: BlockingScopedObjectWaitResult<Int> =
        try fixture.queue.pointee.withObjectWaitBlocking(
          slot: 0, key: key, objectMask: 0x10, machine: &machine,
          load: { 0 }, now: { 0 }
        ) { signals -> Int in
          bodyRuns += 1
          XCTAssertEqual(signals, 0x10)
          throw ScopedAddressWakeFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped object wait returned normally")
    } catch {
      XCTAssertTrue(error is ScopedAddressWakeFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(machine.readyCount(reason: .woken), 1)
  }

  /// Immediate object satisfaction is still a primitive-masked admission
  /// edge, while the consumer body runs after restoration outside the mask.
  func testScopedObjectWaitInterruptsRestoresMaskBeforeBody() throws {
    let fixture = try XCTUnwrap(AddressBlockingFixture())
    var machine = AddressBlockingTestMachine()
    let key = WaitAddress(frame: 106, offset: 0)
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 77
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let result: BlockingScopedObjectWaitResult<Int> =
      fixture.queue.pointee.withObjectWaitBlockingInterrupts(
        slot: 0, key: key, objectMask: 0x8, machine: &machine,
        mask: mask, restore: restore, load: { 0x8 }, now: { 0 }
      ) { signals in
        XCTAssertEqual(events, ["mask", "restore:77"])
        return Int(signals)
      }
    guard case .signaled(let value, signals: 0x8) = consume result else {
      return XCTFail("masked scoped object wait did not preserve satisfaction")
    }
    XCTAssertEqual(value, 0x8)
    XCTAssertEqual(events, ["mask", "restore:77"])
    XCTAssertTrue(machine.parks.isEmpty)
  }

  /// A scoped private sleep treats the monotonic timeout as its positive
  /// completion edge. The body runs after exact ticket retraction and sees
  /// the timeout evidence that won the primitive/scheduler race.
  func testScopedSleepRunsBodyAfterExactTimeoutRetraction() throws {
    let fixture = try XCTUnwrap(AddressBlockingFixture())
    var machine = AddressBlockingTestMachine()
    let machineRead = machine
    machine.end = .timeout
    var bodySawTimeout = false

    let result: BlockingScopedSleepResult<Int> =
      fixture.queue.pointee.withSleepBlocking(
        slot: 0, deadline: 100, machine: &machine, now: { 0 }
      ) {
        bodySawTimeout = machineRead.readyCount(reason: .timeout) == 1
        return 42
      }
    guard case .elapsed(let value) = consume result else {
      return XCTFail("scoped private sleep did not report elapsed completion")
    }
    XCTAssertEqual(value, 42)
    XCTAssertTrue(bodySawTimeout)
    XCTAssertEqual(machine.parks.count, 1)
    XCTAssertEqual(machine.finished, machine.parks)
  }

  /// Cancellation and invalid sleep input are not elapsed-time evidence.
  /// Neither runs the scoped body; a winning cancellation still retracts the
  /// exact ticket through the primitive rather than the scheduler machine.
  func testScopedSleepRefusalsRunNoBody() throws {
    let fixture = try XCTUnwrap(AddressBlockingFixture())
    var machine = AddressBlockingTestMachine()
    machine.end = .cancelled
    var bodyRuns = 0

    let cancelled: BlockingScopedSleepResult<Int> =
      fixture.queue.pointee.withSleepBlocking(
        slot: 0, deadline: 100, machine: &machine, now: { 0 }
      ) {
        bodyRuns += 1
        return 1
      }
    guard case .cancelled = consume cancelled else {
      return XCTFail("scoped private sleep did not preserve cancellation")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(machine.readyCount(reason: .cancelled), 1)

    machine.changes.removeAll()
    let invalid: BlockingScopedSleepResult<Int> =
      fixture.queue.pointee.withSleepBlocking(
        slot: 99, deadline: 100, machine: &machine, now: { 0 }
      ) {
        bodyRuns += 1
        return 1
      }
    guard case .invalid = consume invalid else {
      return XCTFail("invalid scoped private sleep was not preserved")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertTrue(machine.changes.isEmpty)

    guard
      case .blocked(let occupied) = fixture.queue.pointee.armSleep(
        slot: 0, deadline: .max, now: { 0 },
        change: { machine.publishAddressChange($0) })
    else { return XCTFail("could not occupy the fixed sleep slot") }
    machine.changes.removeAll()
    let badState: BlockingScopedSleepResult<Int> =
      fixture.queue.pointee.withSleepBlocking(
        slot: 0, deadline: 100, machine: &machine, now: { 0 }
      ) {
        bodyRuns += 1
        return 1
      }
    guard case .badState = consume badState else {
      return XCTFail("occupied scoped private sleep did not preserve bad state")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertTrue(machine.changes.isEmpty)
    XCTAssertTrue(machine.parks.isEmpty)
    XCTAssertTrue(
      fixture.queue.pointee.finish(occupied, reason: .cancelled) {
        machine.publishAddressChange($0)
      })
  }

  /// A private sleep has no valid address publication. If the machine
  /// nevertheless answers woken, that is scheduler-contract evidence rather
  /// than permission to run elapsed-time consumer work.
  func testScopedSleepMachineWakeEvidenceRunsNoBody() throws {
    let fixture = try XCTUnwrap(AddressBlockingFixture())
    var machine = AddressBlockingTestMachine()
    machine.end = .woken
    var bodyRuns = 0

    let result: BlockingScopedSleepResult<Int> =
      fixture.queue.pointee.withSleepBlocking(
        slot: 0, deadline: 100, machine: &machine, now: { 0 }
      ) {
        bodyRuns += 1
        return 1
      }
    guard case .woken = consume result else {
      return XCTFail("scoped private sleep did not preserve machine wake evidence")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(machine.readyCount(reason: .timeout), 0)
    XCTAssertEqual(machine.finished, machine.parks)
  }

  /// A throwing elapsed-time body cannot manufacture another sleep ticket.
  /// The original deadline retraction remains exactly once, and the fixed
  /// sleeper slot is reusable after the error escapes.
  func testScopedSleepThrowingBodyDoesNotReinsertTicket() throws {
    let fixture = try XCTUnwrap(AddressBlockingFixture())
    var machine = AddressBlockingTestMachine()
    machine.end = .timeout
    var bodyRuns = 0

    do {
      let throwing: BlockingScopedSleepResult<Int> =
        try fixture.queue.pointee.withSleepBlocking(
          slot: 0, deadline: 100, machine: &machine, now: { 0 }
        ) { () -> Int in
          bodyRuns += 1
          throw ScopedAddressWakeFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped private sleep returned normally")
    } catch {
      XCTAssertTrue(error is ScopedAddressWakeFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(machine.readyCount(reason: .timeout), 1)

    guard
      case .blocked(let successor) = fixture.queue.pointee.armSleep(
        slot: 0, deadline: .max, now: { 0 },
        change: { machine.publishAddressChange($0) })
    else { return XCTFail("scoped sleep did not leave its fixed slot reusable") }
    XCTAssertTrue(
      fixture.queue.pointee.finish(successor, reason: .cancelled) {
        machine.publishAddressChange($0)
      })
  }

  /// Immediate deadline expiry is still the primitive's exact masked
  /// admission edge, while the elapsed-time body runs after restoration
  /// outside the architecture mask and without scheduler parking.
  func testScopedSleepInterruptsRestoresMaskBeforeBody() throws {
    let fixture = try XCTUnwrap(AddressBlockingFixture())
    var machine = AddressBlockingTestMachine()
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 81
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let result: BlockingScopedSleepResult<Int> =
      fixture.queue.pointee.withSleepBlockingInterrupts(
        slot: 0, deadline: 10, machine: &machine,
        mask: mask, restore: restore, now: { 20 }
      ) {
        events.append("body")
        return 9
      }
    guard case .elapsed(let value) = consume result else {
      return XCTFail("masked scoped private sleep lost immediate expiry")
    }
    XCTAssertEqual(value, 9)
    XCTAssertEqual(events, ["mask", "restore:81", "body"])
    XCTAssertTrue(machine.parks.isEmpty)
    XCTAssertTrue(machine.changes.isEmpty)
  }

}
