import Foundation
import Synchronization
import XCTest

@testable import TarwinSyncAdvanced

private struct ScopedUnparkFailure: Error {}
private struct ScopedParkFailure: Error {}

private final class ParkerRig: @unchecked Sendable {
  let sleepers: UnsafeMutableBufferPointer<EdgeWaitSleeper>
  let head: UnsafeMutablePointer<Int>
  let tail: UnsafeMutablePointer<Int>
  let parker: UnsafeMutablePointer<ThreadParker>

  init(capacity: Int = 1) {
    sleepers = .allocate(capacity: capacity)
    for i in sleepers.indices { (sleepers.baseAddress! + i).initialize(to: EdgeWaitSleeper()) }
    head = .allocate(capacity: 1)
    tail = .allocate(capacity: 1)
    head.initialize(to: -1)
    tail.initialize(to: -1)
    parker = .allocate(capacity: 1)
    parker.initialize(
      to: ThreadParker(
        queue: KernelEdgeWaitQueue(sleepers: sleepers, head: head, tail: tail)!))
  }

  deinit {
    parker.deinitialize(count: 1)
    parker.deallocate()
    head.deallocate()
    tail.deallocate()
    sleepers.deallocate()
  }
}


private final class ParkValueBox<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Value?

  func store(_ newValue: Value) {
    lock.lock()
    value = newValue
    lock.unlock()
  }

  func load() -> Value? {
    lock.lock()
    defer { lock.unlock() }
    return value
  }
}

private final class ThreadParkerMachine: ThreadParkerBlockingMachine, @unchecked Sendable {
  var end: BlockingParkEnd = .woken
  var parks: [ParkTicket] = []
  var deadlines: [UInt64] = []
  var wakes: [ParkWake] = []
  var onPark: ((ThreadParkerMachine, ParkTicket) -> BlockingParkEnd)?
  var onWake: ((ThreadParkerMachine, ParkWake) -> Void)?

  func parkThreadParker(_ ticket: ParkTicket, deadline: UInt64) -> BlockingParkEnd {
    parks.append(ticket)
    deadlines.append(deadline)
    if let onPark { return onPark(self, ticket) }
    return end
  }

  func wakeThreadParker(_ wake: ParkWake) {
    wakes.append(wake)
    onWake?(self, wake)
  }
}

final class ThreadParkerTests: XCTestCase {
  private func queuedTicket(_ admission: ParkAdmission) -> ParkTicket? {
    if case .queued(let ticket) = admission { return ticket }
    return nil
  }

  func testUnparkBeforeParkIsConsumedWithoutSleeping() throws {
    let rig = ParkerRig()
    var wakes: [EdgeWake] = []
    let first = rig.parker.pointee.unpark { wakes.append($0) }
    XCTAssertFalse(first.tokenWasPresent)
    XCTAssertEqual(first.woken, 0)
    XCTAssertTrue(rig.parker.pointee.hasToken())
    XCTAssertEqual(rig.parker.pointee.park(thread: 7, context: 8), .notified)
    XCTAssertFalse(rig.parker.pointee.hasToken())

    // The token was consumed: the next park really queues.
    XCTAssertNotNil(queuedTicket(rig.parker.pointee.park(thread: 7, context: 8)))
    XCTAssertEqual(rig.parker.pointee.queuedCount(), 1)
  }

  func testUnparksCoalesceToOneToken() throws {
    let rig = ParkerRig()
    _ = rig.parker.pointee.unpark { _ in }
    let second = rig.parker.pointee.unpark { _ in }
    XCTAssertTrue(second.tokenWasPresent)
    XCTAssertEqual(second.woken, 0)
    XCTAssertEqual(rig.parker.pointee.park(thread: 7, context: 8), .notified)
    XCTAssertNotNil(queuedTicket(rig.parker.pointee.park(thread: 7, context: 8)))
  }

  func testQueuedParkIsWokenAndConsumesItsTokenOnResume() throws {
    let rig = ParkerRig()
    let ticket = try XCTUnwrap(queuedTicket(rig.parker.pointee.park(thread: 7, context: 8)))
    var wakes: [EdgeWake] = []
    let outcome = rig.parker.pointee.unpark { wakes.append($0) }
    XCTAssertEqual(outcome.woken, 1)
    XCTAssertEqual(wakes.count, 1)
    XCTAssertEqual(wakes[0].ticket.slot, ticket.slot)
    XCTAssertEqual(wakes[0].thread, 7)
    XCTAssertEqual(wakes[0].context, 8)
    let consumption = rig.parker.pointee.consumeWake(ticket)
    XCTAssertEqual(consumption.edge, .consumed(wakes[0].snapshot))
    XCTAssertTrue(consumption.tokenConsumed)
    XCTAssertFalse(rig.parker.pointee.hasToken())

    // Consuming the completion makes the one-slot parker reusable; the old
    // ticket cannot consume or kill the successor wait.
    let successor = try XCTUnwrap(queuedTicket(rig.parker.pointee.park(thread: 7, context: 8)))
    XCTAssertEqual(rig.parker.pointee.consumeWake(successor).edge, .notWoken)
    XCTAssertEqual(rig.parker.pointee.finish(successor, as: .cancelled), .ended(tokenLeft: false))
    XCTAssertEqual(rig.parker.pointee.finish(ticket, as: .timeout), .stale)
  }

  /// The edge queue makes wake completion consumption idempotent, but that
  /// idempotence must not reach beyond the wake it belongs to: a repeated
  /// consume has no authority over a token published for the next park.
  func testDuplicateWakeConsumptionCannotStealSuccessorUnparkToken() throws {
    let rig = ParkerRig()
    let ticket = try XCTUnwrap(queuedTicket(rig.parker.pointee.park(thread: 7, context: 8)))
    var wakes: [EdgeWake] = []
    XCTAssertEqual(rig.parker.pointee.unpark { wakes.append($0) }.woken, 1)
    let first = rig.parker.pointee.consumeWake(ticket)
    XCTAssertEqual(first.edge, .consumed(wakes[0].snapshot))
    XCTAssertTrue(first.tokenConsumed)

    // Before the owner arms its successor park, an independent unpark is a
    // token for that successor. Repeating the completed wake's consumption
    // must report the old edge without consuming this new notification.
    _ = rig.parker.pointee.unpark { _ in }
    XCTAssertTrue(rig.parker.pointee.hasToken())
    let duplicate = rig.parker.pointee.consumeWake(ticket)
    XCTAssertEqual(duplicate.edge, .alreadyConsumed)
    XCTAssertFalse(duplicate.tokenConsumed)
    XCTAssertTrue(rig.parker.pointee.hasToken())
    XCTAssertEqual(rig.parker.pointee.park(thread: 7, context: 8), .notified)
    XCTAssertFalse(rig.parker.pointee.hasToken())
  }

  func testTimeoutWinningBeforeUnparkLeavesNoToken() throws {
    let rig = ParkerRig()
    let ticket = try XCTUnwrap(queuedTicket(rig.parker.pointee.park(thread: 7, context: 8)))
    XCTAssertEqual(rig.parker.pointee.finish(ticket, as: .timeout), .ended(tokenLeft: false))
    XCTAssertEqual(rig.parker.pointee.finish(ticket, as: .timeout), .stale)
  }

  func testUnparkAfterCancellationIsConsumedByNextPark() throws {
    let rig = ParkerRig()
    let ticket = try XCTUnwrap(queuedTicket(rig.parker.pointee.park(thread: 7, context: 8)))

    // A notification that arrives only after cancellation completed belongs
    // to the next park, never retroactively to the completed one. This is the
    // same token-preservation rule as an unpark publication whose wake loses
    // the queue race to cancellation.
    XCTAssertEqual(rig.parker.pointee.finish(ticket, as: .cancelled), .ended(tokenLeft: false))
    _ = rig.parker.pointee.unpark { _ in }
    XCTAssertEqual(rig.parker.pointee.park(thread: 7, context: 8), .notified)
  }

  func testTimeoutLosingToWakeObservesNotification() throws {
    let rig = ParkerRig()
    let ticket = try XCTUnwrap(queuedTicket(rig.parker.pointee.park(thread: 7, context: 8)))
    var wakes: [EdgeWake] = []
    XCTAssertEqual(rig.parker.pointee.unpark { wakes.append($0) }.woken, 1)
    XCTAssertEqual(rig.parker.pointee.finish(ticket, as: .timeout), .notified(tokenConsumed: true))
    XCTAssertFalse(rig.parker.pointee.hasToken())
    let consumption = rig.parker.pointee.consumeWake(ticket)
    XCTAssertEqual(consumption.edge, .consumed(wakes[0].snapshot))
    XCTAssertFalse(consumption.tokenConsumed)
  }

  /// A losing timer can consume the wake's token before the owner performs
  /// the edge queue's owner-side consumption. The fixed slot is still occupied
  /// in that interval, so an independent unpark cannot queue behind it and
  /// remains a token for the successor park. Owner-side consumption must
  /// release only the edge slot; consuming that successor token would erase a
  /// notification and make the next park sleep despite the unpark.
  func testConsumptionAfterLosingTimeoutDoesNotStealSuccessorUnparkToken() throws {
    let rig = ParkerRig()
    let ticket = try XCTUnwrap(queuedTicket(rig.parker.pointee.park(thread: 7, context: 8)))
    var wakes: [EdgeWake] = []
    XCTAssertEqual(rig.parker.pointee.unpark { wakes.append($0) }.woken, 1)
    XCTAssertEqual(rig.parker.pointee.finish(ticket, as: .timeout), .notified(tokenConsumed: true))
    XCTAssertFalse(rig.parker.pointee.hasToken())

    let successorPublication = rig.parker.pointee.unpark { _ in }
    XCTAssertFalse(successorPublication.tokenWasPresent)
    XCTAssertEqual(successorPublication.woken, 0)
    XCTAssertTrue(rig.parker.pointee.hasToken())

    let consumption = rig.parker.pointee.consumeWake(ticket)
    XCTAssertEqual(consumption.edge, .consumed(wakes[0].snapshot))
    XCTAssertFalse(consumption.tokenConsumed)
    XCTAssertTrue(rig.parker.pointee.hasToken())
    XCTAssertEqual(rig.parker.pointee.park(thread: 7, context: 8), .notified)
    XCTAssertFalse(rig.parker.pointee.hasToken())
  }

  func testParkTimedOutBeforeInsertionHasNoTicket() {
    let rig = ParkerRig()
    XCTAssertEqual(
      rig.parker.pointee.parkTimed(thread: 7, context: 8, deadline: 20, now: { 20 }),
      .timedOut)
    XCTAssertEqual(rig.parker.pointee.queuedCount(), 0)
  }

  func testParkDeadlineDuringArmingRetractsWithoutConsumingFutureUnpark() {
    let rig = ParkerRig()
    var clock: UInt64 = 10
    XCTAssertEqual(
      rig.parker.pointee.parkTimed(
        thread: 7, context: 8, deadline: 12,
        now: {
          defer { clock = 12 }
          return clock
        }),
      .timedOut)
    XCTAssertEqual(rig.parker.pointee.queuedCount(), 0)

    _ = rig.parker.pointee.unpark { _ in }
    XCTAssertEqual(rig.parker.pointee.park(thread: 7, context: 8), .notified)
  }

  func testParkTimedQueuedBeforeDeadlineUsesSameExactlyOnceFinish() throws {
    let rig = ParkerRig()
    let ticket = try XCTUnwrap(queuedTicket(rig.parker.pointee.parkTimed(
      thread: 7, context: 8, deadline: 30, now: { 29 })))
    XCTAssertEqual(rig.parker.pointee.finish(ticket, as: .timeout), .ended(tokenLeft: false))
    XCTAssertEqual(rig.parker.pointee.finish(ticket, as: .cancelled), .stale)
  }

  /// Interrupt-safe parking and unparking preserve the token race exactly
  /// while masking only the edge queue's gate operation.
  func testInterruptParkAndUnparkPreserveTokenRaceAndMaskOrdering() throws {
    let rig = ParkerRig()
    var events: [String] = []
    let admission = rig.parker.pointee.parkInterrupts(
      thread: 7, context: 8,
      mask: {
        events.append("mask")
        return 81
      },
      restore: { events.append("restore:\($0)") })
    let ticket = try XCTUnwrap(queuedTicket(admission))
    XCTAssertEqual(events, ["mask", "restore:81"])

    events.removeAll()
    let outcome = rig.parker.pointee.unparkInterrupts(
      mask: {
        events.append("mask")
        return 82
      },
      restore: { events.append("restore:\($0)") }
    ) { wake in
      events.append("ready:\(wake.thread)")
    }
    XCTAssertEqual(outcome.woken, 1)
    XCTAssertEqual(events, ["mask", "ready:7", "restore:82"])

    events.removeAll()
    let consumption = rig.parker.pointee.consumeWakeInterrupts(
      ticket,
      mask: {
        events.append("mask")
        return 83
      },
      restore: { events.append("restore:\($0)") })
    XCTAssertEqual(consumption.edge, .consumed(1))
    XCTAssertTrue(consumption.tokenConsumed)
    XCTAssertEqual(events, ["mask", "restore:83"])
    XCTAssertFalse(rig.parker.pointee.hasToken())
  }

  /// Timed interrupt parking keeps the deadline edge and exactly-once finish
  /// behavior of the unmasked composition.
  func testInterruptTimedParkAndFinishPreserveDeadlineEdge() throws {
    let rig = ParkerRig()
    var events: [String] = []
    let admission = rig.parker.pointee.parkTimedInterrupts(
      thread: 7, context: 8, deadline: 20,
      mask: {
        events.append("mask")
        return 84
      },
      restore: { events.append("restore:\($0)") },
      now: { 19 })
    let ticket = try XCTUnwrap(queuedTicket(admission))
    XCTAssertEqual(events, ["mask", "restore:84"])

    events.removeAll()
    XCTAssertEqual(
      rig.parker.pointee.finishInterrupts(
        ticket, as: .timeout,
        mask: {
          events.append("mask")
          return 85
        },
        restore: { events.append("restore:\($0)") }),
      .ended(tokenLeft: false))
    XCTAssertEqual(events, ["mask", "restore:85"])
  }

  /// The caller-shaped pause is not parking policy. An uncontended admission
  /// is silent, while a second unpark that has already published its coalesced
  /// token invokes it only when the first unpark's in-gate ready publication
  /// makes the edge queue gate contended.
  func testGatePauseShapesUnparkPublicationContentionOnly() throws {
    let rig = ParkerRig()
    var fastPauses = 0
    let ticket = try XCTUnwrap(queuedTicket(rig.parker.pointee.park(
      pause: { fastPauses += 1 }, thread: 7, context: 8)))
    XCTAssertEqual(fastPauses, 0)

    let unparkPauses = Atomic<Int>(0)
    let contenderOutcome = ParkValueBox<ParkUnparkOutcome>()
    let contender = Thread {
      contenderOutcome.store(rig.parker.pointee.unpark(
        pause: { unparkPauses.wrappingAdd(1, ordering: .relaxed) }) { _ in })
    }

    var observedPauseInsideGate = false
    var wakes: [EdgeWake] = []
    let outcome = rig.parker.pointee.unpark { wake in
      wakes.append(wake)
      contender.start()
      var spins = 0
      while unparkPauses.load(ordering: .relaxed) == 0, spins < 200_000_000 {
        spins += 1
      }
      observedPauseInsideGate = unparkPauses.load(ordering: .relaxed) != 0
    }
    while !contender.isFinished {
      Thread.sleep(forTimeInterval: 0.001)
    }

    XCTAssertEqual(outcome.woken, 1)
    XCTAssertEqual(wakes.count, 1)
    XCTAssertTrue(observedPauseInsideGate)
    XCTAssertGreaterThan(unparkPauses.load(ordering: .relaxed), 0)
    let second = try XCTUnwrap(contenderOutcome.load())
    XCTAssertTrue(second.tokenWasPresent)
    XCTAssertEqual(second.woken, 0)
    let consumption = rig.parker.pointee.consumeWake(ticket)
    XCTAssertEqual(consumption.edge, .consumed(wakes[0].snapshot))
    XCTAssertTrue(consumption.tokenConsumed)
    XCTAssertFalse(rig.parker.pointee.hasToken())
  }

  /// Timeout resolution is another state-moving user of the same edge queue
  /// gate. Holding that gate inside wake publication proves the hint shapes
  /// the retraction attempt without changing the already-woken exact race.
  func testGatePauseShapesFinishContentionWithoutChangingWakeRace() throws {
    let rig = ParkerRig()
    let ticket = try XCTUnwrap(queuedTicket(rig.parker.pointee.park(thread: 7, context: 8)))

    let finishPauses = Atomic<Int>(0)
    let finishResult = ParkValueBox<ParkFinish>()
    let finisher = Thread {
      finishResult.store(rig.parker.pointee.finish(
        pause: { finishPauses.wrappingAdd(1, ordering: .relaxed) },
        ticket, as: .timeout))
    }

    var observedPauseInsideGate = false
    XCTAssertEqual(
      rig.parker.pointee.unpark { _ in
        finisher.start()
        var spins = 0
        while finishPauses.load(ordering: .relaxed) == 0, spins < 200_000_000 {
          spins += 1
        }
        observedPauseInsideGate = finishPauses.load(ordering: .relaxed) != 0
      }.woken,
      1)
    while !finisher.isFinished {
      Thread.sleep(forTimeInterval: 0.001)
    }

    XCTAssertTrue(observedPauseInsideGate)
    XCTAssertGreaterThan(finishPauses.load(ordering: .relaxed), 0)
    XCTAssertEqual(finishResult.load(), .notified(tokenConsumed: true))
    XCTAssertFalse(rig.parker.pointee.hasToken())
  }

  /// The scheduler boundary receives the parker's opaque ticket rather than
  /// the edge ticket beneath it, and a winning machine wake makes the adapter
  /// consume both the edge slot and the exact-generation token before return.
  func testBlockingWakeConsumesExactTicketEdgeAndToken() throws {
    let rig = ParkerRig()
    var machine = ThreadParkerMachine()
    machine.onPark = { machine, _ in
      _ = rig.parker.pointee.unpark { wake in
        machine.wakeThreadParker(ParkWake(wake))
      }
      return .woken
    }

    let result = rig.parker.pointee.parkBlocking(
      thread: 7, context: 8, deadline: 4_321, machine: &machine)

    XCTAssertEqual(result, .notified)
    XCTAssertEqual(machine.parks.count, 1)
    XCTAssertEqual(machine.deadlines, [4_321])
    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertEqual(machine.wakes[0].ticket, machine.parks[0])
    XCTAssertEqual(machine.wakes[0].thread, 7)
    XCTAssertEqual(machine.wakes[0].context, 8)
    XCTAssertEqual(machine.wakes[0].publicationGeneration, 1)
    XCTAssertEqual(rig.parker.pointee.queuedCount(), 0)
    XCTAssertFalse(rig.parker.pointee.hasToken())
  }

  /// Wake forwarding is an exact translation at the primitive boundary: the
  /// scheduler never sees the underlying edge ticket, but equality of the
  /// opaque parker ticket remains sufficient to match fixed-slot reuse.
  func testUnparkBlockingForwardsOpaqueExactTicketEvidence() throws {
    let rig = ParkerRig()
    var machine = ThreadParkerMachine()
    let ticket = try XCTUnwrap(queuedTicket(rig.parker.pointee.park(thread: 7, context: 8)))

    let outcome = rig.parker.pointee.unparkBlocking(machine: &machine)

    XCTAssertEqual(outcome.woken, 1)
    XCTAssertFalse(outcome.tokenWasPresent)
    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertEqual(machine.wakes[0].ticket, ticket)
    XCTAssertEqual(machine.wakes[0].thread, 7)
    XCTAssertEqual(machine.wakes[0].context, 8)
    XCTAssertEqual(machine.wakes[0].publicationGeneration, 1)
    let consumption = rig.parker.pointee.consumeWake(ticket)
    XCTAssertEqual(consumption.edge, .consumed(1))
    XCTAssertTrue(consumption.tokenConsumed)
  }

  func testBlockingTimeoutWinningRetractsTicketWithoutConsumingLaterToken() throws {
    let rig = ParkerRig()
    var machine = ThreadParkerMachine()
    machine.end = .timeout

    XCTAssertEqual(
      rig.parker.pointee.parkBlocking(thread: 7, context: 8, machine: &machine),
      .timeout)
    XCTAssertEqual(machine.parks.count, 1)
    XCTAssertEqual(rig.parker.pointee.queuedCount(), 0)

    // A publication after the winning timeout belongs to the successor park.
    _ = rig.parker.pointee.unpark { _ in }
    XCTAssertEqual(rig.parker.pointee.park(thread: 7, context: 8), .notified)
  }

  /// Cancellation that loses to unpark still leaves owner-side edge
  /// consumption to the adapter. Without that second half the one-slot parker
  /// would remain permanently occupied even though the notification token had
  /// already been consumed by terminal resolution.
  func testBlockingCancellationLosingToUnparkConsumesEdgeSlot() throws {
    let rig = ParkerRig()
    var machine = ThreadParkerMachine()
    machine.onPark = { machine, _ in
      _ = rig.parker.pointee.unpark { wake in
        machine.wakeThreadParker(ParkWake(wake))
      }
      return .cancelled
    }

    XCTAssertEqual(
      rig.parker.pointee.parkBlocking(thread: 7, context: 8, machine: &machine),
      .notified)
    XCTAssertEqual(rig.parker.pointee.queuedCount(), 0)
    XCTAssertFalse(rig.parker.pointee.hasToken())

    let successor = try XCTUnwrap(queuedTicket(rig.parker.pointee.park(thread: 7, context: 8)))
    XCTAssertEqual(rig.parker.pointee.finish(successor, as: .timeout), .ended(tokenLeft: false))
  }

  func testTimedBlockingPreCommitDeadlineNeverReachesMachine() {
    let rig = ParkerRig()
    var machine = ThreadParkerMachine()

    XCTAssertEqual(
      rig.parker.pointee.parkTimedBlocking(
        thread: 7, context: 8, deadline: 10, machine: &machine, now: { 11 }),
      .timeout)
    XCTAssertTrue(machine.parks.isEmpty)
    XCTAssertEqual(rig.parker.pointee.queuedCount(), 0)
  }

  /// Interrupt-safe blocking composition masks only primitive admission and
  /// terminal re-entry; scheduler parking remains outside the machine token's
  /// lifetime exactly as in the other synchronization adapters.
  func testInterruptBlockingMasksAdmissionAndTimeoutResolutionSeparately() throws {
    let rig = ParkerRig()
    var machine = ThreadParkerMachine()
    machine.end = .timeout
    var events: [String] = []

    let result = rig.parker.pointee.parkBlockingInterrupts(
      thread: 7, context: 8, machine: &machine,
      mask: {
        events.append("mask")
        return 91
      },
      restore: { events.append("restore:\($0)") })

    XCTAssertEqual(result, .timeout)
    XCTAssertEqual(events, ["mask", "restore:91", "mask", "restore:91"])
    XCTAssertEqual(machine.parks.count, 1)
    XCTAssertEqual(rig.parker.pointee.queuedCount(), 0)
  }

  func testBlockingUnparkBeforeParkSkipsMachine() {
    let rig = ParkerRig()
    var machine = ThreadParkerMachine()
    _ = rig.parker.pointee.unpark { _ in }

    XCTAssertEqual(
      rig.parker.pointee.parkBlocking(thread: 7, context: 8, machine: &machine),
      .notified)
    XCTAssertTrue(machine.parks.isEmpty)
    XCTAssertFalse(rig.parker.pointee.hasToken())
  }

  /// Interrupt-safe unpark forwarding keeps exact scheduler publication
  /// inside the same mask lifetime as the edge queue's FIFO wake.
  func testUnparkBlockingInterruptsKeepsSchedulerPublicationInsideMask() throws {
    let rig = ParkerRig()
    var machine = ThreadParkerMachine()
    let ticket = try XCTUnwrap(queuedTicket(rig.parker.pointee.park(thread: 7, context: 8)))
    var events: [String] = []
    machine.onWake = { _, _ in events.append("machine") }

    let outcome = rig.parker.pointee.unparkBlockingInterrupts(
      machine: &machine,
      mask: {
        events.append("mask")
        return 92
      },
      restore: { events.append("restore:\($0)") })

    XCTAssertEqual(outcome.woken, 1)
    XCTAssertEqual(machine.wakes.map(\.ticket), [ticket])
    XCTAssertEqual(events, ["mask", "machine", "restore:92"])
    XCTAssertEqual(rig.parker.pointee.consumeWake(ticket).edge, .consumed(1))
  }

  func testInvalidOwnerIdentityIsRefused() {
    let rig = ParkerRig()
    XCTAssertEqual(rig.parker.pointee.park(thread: 0, context: 1), .invalid)
    XCTAssertEqual(rig.parker.pointee.park(thread: 1, context: 0), .invalid)
    XCTAssertEqual(rig.parker.pointee.queuedCount(), 0)
  }

  /// A scoped unpark pairs the body result with exact publication evidence
  /// on normal return. The body runs before publication, and a queued owner's
  /// exact ticket evidence reaches the scheduler machine before the scoped
  /// result escapes.
  func testScopedUnparkReturnsOutcomeAndForwardsExactTicketWake() throws {
    let rig = ParkerRig()
    var machine = ThreadParkerMachine()
    let ticket = try XCTUnwrap(queuedTicket(rig.parker.pointee.park(thread: 7, context: 8)))

    let result: BlockingScopedUnparkResult<Int> =
      rig.parker.pointee.withUnparkBlocking(machine: &machine) {
        XCTAssertFalse(rig.parker.pointee.hasToken())
        XCTAssertEqual(rig.parker.pointee.queuedCount(), 1)
        return 41
      }
    guard case .unparked(let value, outcome: let outcome) = consume result else {
      return XCTFail("scoped unpark did not preserve publication evidence")
    }
    XCTAssertEqual(value, 41)
    XCTAssertFalse(outcome.tokenWasPresent)
    XCTAssertEqual(outcome.woken, 1)
    XCTAssertEqual(machine.wakes.map(\.ticket), [ticket])
    XCTAssertEqual(machine.wakes.map(\.thread), [7])
    XCTAssertEqual(machine.wakes.map(\.context), [8])
    XCTAssertTrue(rig.parker.pointee.hasToken())
    let consumption = rig.parker.pointee.consumeWake(ticket)
    XCTAssertTrue(consumption.tokenConsumed)
    XCTAssertFalse(rig.parker.pointee.hasToken())
  }

  /// A scoped unpark with no queued owner still publishes its token, which
  /// the owner's next park consumes without sleeping. A second scoped unpark
  /// before that park reports exact coalescing evidence rather than a second
  /// token.
  func testScopedUnparkPublishesTokenForNextParkAndCoalescingIsExact() throws {
    let rig = ParkerRig()
    var machine = ThreadParkerMachine()

    let first: BlockingScopedUnparkResult<Int> =
      rig.parker.pointee.withUnparkBlocking(machine: &machine) { 5 }
    guard case .unparked(_, outcome: let firstOutcome) = consume first else {
      return XCTFail("first scoped unpark lost its evidence")
    }
    XCTAssertFalse(firstOutcome.tokenWasPresent)
    XCTAssertEqual(firstOutcome.woken, 0)
    XCTAssertTrue(machine.wakes.isEmpty)

    let second: BlockingScopedUnparkResult<Int> =
      rig.parker.pointee.withUnparkBlocking(machine: &machine) { 6 }
    guard case .unparked(let secondValue, outcome: let secondOutcome) = consume second else {
      return XCTFail("second scoped unpark lost its evidence")
    }
    XCTAssertEqual(secondValue, 6)
    XCTAssertTrue(secondOutcome.tokenWasPresent)
    XCTAssertEqual(secondOutcome.woken, 0)

    XCTAssertEqual(rig.parker.pointee.park(thread: 7, context: 8), .notified)
    XCTAssertFalse(rig.parker.pointee.hasToken())
    XCTAssertNotNil(queuedTicket(rig.parker.pointee.park(thread: 7, context: 8)))
  }

  /// A throwing scoped producer still publishes its unpark token before the
  /// error escapes: the parked owner is woken through the scheduler machine
  /// exactly as on the success path, and no result exists.
  func testScopedUnparkPublishesAcrossThrow() throws {
    let rig = ParkerRig()
    var machine = ThreadParkerMachine()
    let ticket = try XCTUnwrap(queuedTicket(rig.parker.pointee.park(thread: 7, context: 8)))

    var bodyRuns = 0
    do {
      let throwing: BlockingScopedUnparkResult<Int> =
        try rig.parker.pointee.withUnparkBlocking(machine: &machine) { () -> Int in
          bodyRuns += 1
          throw ScopedUnparkFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped unpark returned normally")
    } catch {
      XCTAssertTrue(error is ScopedUnparkFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(machine.wakes.map(\.ticket), [ticket])
    XCTAssertTrue(rig.parker.pointee.hasToken())

    // The deferred publication is a real unpark: owner-side consumption finds
    // exactly one token, and the successor park queues normally.
    let consumption = rig.parker.pointee.consumeWake(ticket)
    XCTAssertTrue(consumption.tokenConsumed)
    XCTAssertFalse(rig.parker.pointee.hasToken())
    XCTAssertNotNil(queuedTicket(rig.parker.pointee.park(thread: 7, context: 8)))
  }

  /// The interrupt-safe scoped unpark keeps the body outside the architecture
  /// mask and uses one mask/restore pair for the deferred publication's
  /// queue-gated wake. The throwing path uses the same masked publication
  /// edge before its error escapes.
  func testScopedUnparkInterruptsMasksPublicationOnly() throws {
    let rig = ParkerRig()
    var machine = ThreadParkerMachine()
    let ticket = try XCTUnwrap(queuedTicket(rig.parker.pointee.park(thread: 7, context: 8)))
    var events: [String] = []
    machine.onWake = { _, _ in events.append("machine") }
    func mask() -> UInt64 {
      events.append("mask")
      return 77
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let result: BlockingScopedUnparkResult<Int> =
      rig.parker.pointee.withUnparkBlockingInterrupts(
        machine: &machine, mask: mask, restore: restore
      ) {
        XCTAssertTrue(events.isEmpty)
        return 12
      }
    guard case .unparked(let value, outcome: let outcome) = consume result else {
      return XCTFail("masked scoped unpark did not preserve publication evidence")
    }
    XCTAssertEqual(value, 12)
    XCTAssertEqual(outcome.woken, 1)
    XCTAssertEqual(events, ["mask", "machine", "restore:77"])
    XCTAssertEqual(machine.wakes.map(\.ticket), [ticket])

    events.removeAll()
    machine.onWake = nil
    _ = rig.parker.pointee.consumeWake(ticket)
    do {
      let throwing: BlockingScopedUnparkResult<Void> =
        try rig.parker.pointee.withUnparkBlockingInterrupts(
          machine: &machine, mask: mask, restore: restore
        ) {
          XCTAssertTrue(events.isEmpty)
          throw ScopedUnparkFailure()
        }
      _ = consume throwing
      XCTFail("throwing masked scoped unpark returned normally")
    } catch {
      XCTAssertTrue(error is ScopedUnparkFailure)
    }
    // No owner is queued now, but the deferred publication still enters the
    // same masked queue-gated wake edge; only the scheduler forwarding is
    // absent. The body itself remained unmasked.
    XCTAssertEqual(events, ["mask", "restore:77"])
    XCTAssertTrue(rig.parker.pointee.hasToken())
  }

  /// A scoped park over a real queued admission runs its body only after the
  /// exact ticket wake has completed both halves of owner-side consumption:
  /// the fixed edge slot is reusable and the exact-generation token is gone.
  func testScopedParkRunsBodyAfterExactTicketAndTokenConsumption() throws {
    let rig = ParkerRig()
    var machine = ThreadParkerMachine()
    machine.onPark = { machine, _ in
      _ = rig.parker.pointee.unpark { wake in
        machine.wakeThreadParker(ParkWake(wake))
      }
      return .woken
    }

    var bodyRuns = 0
    let result: BlockingScopedThreadParkResult<Int> =
      rig.parker.pointee.withParkBlocking(thread: 7, context: 8, machine: &machine) {
        bodyRuns += 1
        XCTAssertEqual(rig.parker.pointee.queuedCount(), 0)
        XCTAssertFalse(rig.parker.pointee.hasToken())
        return 33
      }
    guard case .notified(let value) = consume result else {
      return XCTFail("scoped park did not preserve notification evidence")
    }
    XCTAssertEqual(value, 33)
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(machine.parks.count, 1)
    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertEqual(machine.wakes[0].ticket, machine.parks[0])
    XCTAssertFalse(rig.parker.pointee.hasToken())

    // Owner-side edge consumption completed before the body: a successor can
    // use the one-slot parker immediately and remains an ordinary queued wait.
    let successor = try XCTUnwrap(queuedTicket(rig.parker.pointee.park(thread: 7, context: 8)))
    XCTAssertEqual(rig.parker.pointee.finish(successor, as: .cancelled), .ended(tokenLeft: false))
  }

  /// A token already present at admission is consumed before the scoped body
  /// as well, even though that fast path never reaches the scheduler machine.
  func testScopedParkFastTokenConsumesBeforeBodyWithoutMachinePark() {
    let rig = ParkerRig()
    var machine = ThreadParkerMachine()
    _ = rig.parker.pointee.unpark { _ in }

    var bodyRuns = 0
    let result: BlockingScopedThreadParkResult<Int> =
      rig.parker.pointee.withParkBlocking(thread: 7, context: 8, machine: &machine) {
        bodyRuns += 1
        XCTAssertFalse(rig.parker.pointee.hasToken())
        return 18
      }
    guard case .notified(let value) = consume result else {
      return XCTFail("fast-token scoped park did not report notification")
    }
    XCTAssertEqual(value, 18)
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertTrue(machine.parks.isEmpty)
    XCTAssertEqual(rig.parker.pointee.queuedCount(), 0)
  }

  /// Timeout, cancellation, fixed-storage exhaustion and invalid identity are
  /// exact refusals of the observation scope: none owns a notification, so
  /// none runs consumer work.
  func testScopedParkRefusalsRunNoBody() throws {
    do {
      let rig = ParkerRig()
      var machine = ThreadParkerMachine()
      machine.end = .timeout
      var bodyRuns = 0
      let result: BlockingScopedThreadParkResult<Int> =
        rig.parker.pointee.withParkBlocking(thread: 7, context: 8, machine: &machine) {
          bodyRuns += 1
          return 1
        }
      guard case .timeout = consume result else {
        return XCTFail("winning timeout was not preserved")
      }
      XCTAssertEqual(bodyRuns, 0)
      XCTAssertEqual(rig.parker.pointee.queuedCount(), 0)
    }

    do {
      let rig = ParkerRig()
      var machine = ThreadParkerMachine()
      machine.end = .cancelled
      var bodyRuns = 0
      let result: BlockingScopedThreadParkResult<Int> =
        rig.parker.pointee.withParkBlocking(thread: 7, context: 8, machine: &machine) {
          bodyRuns += 1
          return 1
        }
      guard case .cancelled = consume result else {
        return XCTFail("winning cancellation was not preserved")
      }
      XCTAssertEqual(bodyRuns, 0)
      XCTAssertEqual(rig.parker.pointee.queuedCount(), 0)
    }

    do {
      let rig = ParkerRig()
      var machine = ThreadParkerMachine()
      let occupant = try XCTUnwrap(queuedTicket(rig.parker.pointee.park(thread: 7, context: 8)))
      var bodyRuns = 0
      let result: BlockingScopedThreadParkResult<Int> =
        rig.parker.pointee.withParkBlocking(thread: 7, context: 8, machine: &machine) {
          bodyRuns += 1
          return 1
        }
      guard case .full = consume result else {
        return XCTFail("fixed-storage exhaustion was not preserved")
      }
      XCTAssertEqual(bodyRuns, 0)
      XCTAssertTrue(machine.parks.isEmpty)
      XCTAssertEqual(rig.parker.pointee.finish(occupant, as: .cancelled), .ended(tokenLeft: false))
    }

    do {
      let rig = ParkerRig()
      var machine = ThreadParkerMachine()
      var bodyRuns = 0
      let result: BlockingScopedThreadParkResult<Int> =
        rig.parker.pointee.withParkBlocking(thread: 0, context: 8, machine: &machine) {
          bodyRuns += 1
          return 1
        }
      guard case .invalid = consume result else {
        return XCTFail("invalid owner identity was not preserved")
      }
      XCTAssertEqual(bodyRuns, 0)
      XCTAssertTrue(machine.parks.isEmpty)
      XCTAssertEqual(rig.parker.pointee.queuedCount(), 0)
    }
  }

  /// A throwing consumer escapes after notification has already been consumed
  /// exactly once. The scope does not fabricate a replacement token: the next
  /// park must really queue instead of observing a phantom unpark.
  func testScopedParkThrowDoesNotRepublishConsumedToken() throws {
    let rig = ParkerRig()
    var machine = ThreadParkerMachine()
    machine.onPark = { machine, _ in
      _ = rig.parker.pointee.unpark { wake in
        machine.wakeThreadParker(ParkWake(wake))
      }
      return .woken
    }

    var bodyRuns = 0
    do {
      let throwing: BlockingScopedThreadParkResult<Int> =
        try rig.parker.pointee.withParkBlocking(thread: 7, context: 8, machine: &machine) { () -> Int in
          bodyRuns += 1
          throw ScopedParkFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped park returned normally")
    } catch {
      XCTAssertTrue(error is ScopedParkFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(rig.parker.pointee.queuedCount(), 0)
    XCTAssertFalse(rig.parker.pointee.hasToken())

    let successor = try XCTUnwrap(queuedTicket(rig.parker.pointee.park(thread: 7, context: 8)))
    XCTAssertEqual(rig.parker.pointee.finish(successor, as: .timeout), .ended(tokenLeft: false))
  }

  /// Timed observation preserves the primitive's distinct pre-commit clock
  /// edge: an already-expired deadline never reaches the machine and runs no
  /// body. The interrupt form uses the same refusal without parking.
  func testScopedTimedParkPreCommitTimeoutRunsNoBody() {
    do {
      let rig = ParkerRig()
      var machine = ThreadParkerMachine()
      var bodyRuns = 0
      let result: BlockingScopedThreadParkResult<Int> =
        rig.parker.pointee.withTimedParkBlocking(
          thread: 7, context: 8, deadline: 10, machine: &machine, now: { 11 }
        ) {
          bodyRuns += 1
          return 1
        }
      guard case .timeout = consume result else {
        return XCTFail("pre-commit timeout was not preserved")
      }
      XCTAssertEqual(bodyRuns, 0)
      XCTAssertTrue(machine.parks.isEmpty)
      XCTAssertEqual(rig.parker.pointee.queuedCount(), 0)
    }

    do {
      let rig = ParkerRig()
      var machine = ThreadParkerMachine()
      var bodyRuns = 0
      let result: BlockingScopedThreadParkResult<Int> =
        rig.parker.pointee.withTimedParkBlockingInterrupts(
          thread: 7, context: 8, deadline: 10, machine: &machine,
          mask: { 1 }, restore: { _ in }, now: { 11 }
        ) {
          bodyRuns += 1
          return 1
        }
      guard case .timeout = consume result else {
        return XCTFail("masked pre-commit timeout was not preserved")
      }
      XCTAssertEqual(bodyRuns, 0)
      XCTAssertTrue(machine.parks.isEmpty)
      XCTAssertEqual(rig.parker.pointee.queuedCount(), 0)
    }
  }

  /// Interrupt-safe scoped parking masks admission and owner-side consumption
  /// as primitive edges, while both scheduler parking and the consumer body
  /// remain outside the architecture mask.
  func testScopedParkInterruptsMasksPrimitiveEdgesButNotBody() {
    let rig = ParkerRig()
    var machine = ThreadParkerMachine()
    machine.onPark = { machine, _ in
      _ = rig.parker.pointee.unpark { wake in
        machine.wakeThreadParker(ParkWake(wake))
      }
      return .woken
    }
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 94
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    var bodyEvents: [String] = []
    let result: BlockingScopedThreadParkResult<Int> =
      rig.parker.pointee.withParkBlockingInterrupts(
        thread: 7, context: 8, machine: &machine, mask: mask, restore: restore
      ) {
        bodyEvents = events
        events.append("body")
        return 52
      }
    guard case .notified(let value) = consume result else {
      return XCTFail("masked scoped park did not report notification")
    }
    XCTAssertEqual(value, 52)
    XCTAssertEqual(bodyEvents, ["mask", "restore:94", "mask", "restore:94"])
    XCTAssertEqual(events, ["mask", "restore:94", "mask", "restore:94", "body"])
    XCTAssertEqual(machine.parks.count, 1)
    XCTAssertFalse(rig.parker.pointee.hasToken())
  }

  /// Nonblocking parking is exact token consumption rather than a queued
  /// admission: empty evidence leaves the edge queue untouched, while a
  /// present token is consumed exactly once and cannot be observed again.
  func testTryParkConsumesOnlyPresentTokenWithoutQueueing() throws {
    let rig = ParkerRig()
    var pauses = 0
    XCTAssertFalse(rig.parker.pointee.tryPark(pause: { pauses += 1 }))
    XCTAssertEqual(rig.parker.pointee.queuedCount(), 0)

    _ = rig.parker.pointee.unpark { _ in }
    XCTAssertTrue(rig.parker.pointee.tryPark(pause: { pauses += 1 }))
    XCTAssertFalse(rig.parker.pointee.hasToken())
    XCTAssertFalse(rig.parker.pointee.tryPark(pause: { pauses += 1 }))
    XCTAssertEqual(pauses, 0)
    XCTAssertEqual(rig.parker.pointee.queuedCount(), 0)

    // No hidden ticket or retained notification was manufactured: an ordinary
    // park after the consumed token really commits to the fixed edge queue.
    let ticket = try XCTUnwrap(queuedTicket(rig.parker.pointee.park(thread: 7, context: 8)))
    XCTAssertEqual(rig.parker.pointee.finish(ticket, as: .cancelled), .ended(tokenLeft: false))
  }

  /// Coalesced unparks remain one consumable notification for nonblocking
  /// admission exactly as they do for the blocking fast path.
  func testTryParkObservesCoalescedUnparksExactlyOnce() throws {
    let rig = ParkerRig()
    _ = rig.parker.pointee.unpark { _ in }
    let second = rig.parker.pointee.unpark { _ in }
    XCTAssertTrue(second.tokenWasPresent)

    XCTAssertTrue(rig.parker.pointee.tryPark())
    XCTAssertFalse(rig.parker.pointee.tryPark())
    let ticket = try XCTUnwrap(queuedTicket(rig.parker.pointee.park(thread: 7, context: 8)))
    XCTAssertEqual(rig.parker.pointee.finish(ticket, as: .timeout), .ended(tokenLeft: false))
  }

  /// A scoped nonblocking observation consumes the token before consumer
  /// work starts. Empty evidence is not conservative retry advice: it runs no
  /// body and leaves both the token protocol and edge queue unmutated.
  func testScopedTryParkConsumesBeforeBodyAndRefusalRunsNoBody() {
    let rig = ParkerRig()
    _ = rig.parker.pointee.unpark { _ in }

    var bodyRuns = 0
    let result: ThreadParkScopedTryParkResult<Int> =
      rig.parker.pointee.withTryPark {
        bodyRuns += 1
        XCTAssertFalse(rig.parker.pointee.hasToken())
        return 27
      }
    guard case .notified(let value) = consume result else {
      return XCTFail("scoped nonblocking park did not report notification")
    }
    XCTAssertEqual(value, 27)
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(rig.parker.pointee.queuedCount(), 0)

    let refusal: ThreadParkScopedTryParkResult<Int> =
      rig.parker.pointee.withTryPark {
        bodyRuns += 1
        return 28
      }
    guard case .unavailable = consume refusal else {
      return XCTFail("empty scoped nonblocking park was not exact refusal evidence")
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(rig.parker.pointee.queuedCount(), 0)
  }

  /// A throwing scoped consumer owns the notification it already consumed.
  /// The scope does not fabricate a replacement token, so the next ordinary
  /// park must queue rather than observe phantom unpark evidence.
  func testScopedTryParkThrowDoesNotRepublishConsumedToken() throws {
    let rig = ParkerRig()
    _ = rig.parker.pointee.unpark { _ in }

    var bodyRuns = 0
    do {
      let throwing: ThreadParkScopedTryParkResult<Int> =
        try rig.parker.pointee.withTryPark { () -> Int in
          bodyRuns += 1
          throw ScopedParkFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped nonblocking park returned normally")
    } catch {
      XCTAssertTrue(error is ScopedParkFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertFalse(rig.parker.pointee.hasToken())
    XCTAssertEqual(rig.parker.pointee.queuedCount(), 0)

    let ticket = try XCTUnwrap(queuedTicket(rig.parker.pointee.park(thread: 7, context: 8)))
    XCTAssertEqual(rig.parker.pointee.finish(ticket, as: .cancelled), .ended(tokenLeft: false))
  }
}
