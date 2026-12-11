import Foundation
import Synchronization
import XCTest

@testable import TarwinSyncAdvanced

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

  func testInvalidOwnerIdentityIsRefused() {
    let rig = ParkerRig()
    XCTAssertEqual(rig.parker.pointee.park(thread: 0, context: 1), .invalid)
    XCTAssertEqual(rig.parker.pointee.park(thread: 1, context: 0), .invalid)
    XCTAssertEqual(rig.parker.pointee.queuedCount(), 0)
  }
}
