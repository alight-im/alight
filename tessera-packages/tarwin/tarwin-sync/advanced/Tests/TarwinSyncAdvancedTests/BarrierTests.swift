import Dispatch
import Foundation
import Synchronization
import XCTest

@testable import TarwinSync
@testable import TarwinSyncAdvanced

private struct ScopedBarrierFailure: Error {}

/// Fixed pinned storage for one reusable barrier. The reference object is
/// only the host test's pinning box; the primitive remains noncopyable and
/// performs no allocation after initialization.
private final class BarrierFixture: @unchecked Sendable {
  let state: UnsafeMutablePointer<KernelBarrierState>
  let sleepers: UnsafeMutableBufferPointer<WaitQueueSleeper>
  let head: UnsafeMutablePointer<Int>
  let tail: UnsafeMutablePointer<Int>
  let barrier: KernelBarrier

  init?(capacity: Int = 8, parties: UInt64 = 4) {
    let state = UnsafeMutablePointer<KernelBarrierState>.allocate(capacity: 1)
    let sleepers = UnsafeMutableBufferPointer<WaitQueueSleeper>.allocate(capacity: capacity)
    let head = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let tail = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    state.initialize(to: KernelBarrierState())
    sleepers.initialize(repeating: WaitQueueSleeper())
    head.initialize(to: -1)
    tail.initialize(to: -1)
    guard let queue = KernelWaitQueue(sleepers: sleepers, head: head, tail: tail),
      let barrier = KernelBarrier(state: state, queue: consume queue, parties: parties)
    else {
      state.deinitialize(count: 1)
      state.deallocate()
      sleepers.deinitialize()
      sleepers.deallocate()
      head.deinitialize(count: 1)
      head.deallocate()
      tail.deinitialize(count: 1)
      tail.deallocate()
      return nil
    }
    self.state = state
    self.sleepers = sleepers
    self.head = head
    self.tail = tail
    self.barrier = barrier
  }

  deinit {
    state.deinitialize(count: 1)
    state.deallocate()
    sleepers.deinitialize()
    sleepers.deallocate()
    head.deinitialize(count: 1)
    head.deallocate()
    tail.deinitialize(count: 1)
    tail.deallocate()
  }
}

private final class BarrierMachine: WaitQueueBlockingMachine, @unchecked Sendable {
  var events: [String] = []
  var waitEnds: [BlockingParkEnd] = []
  var waitParks: [WaitTicket] = []
  var wakes: [WaitWake] = []
  var onParkWait: ((BarrierMachine, WaitTicket) -> BlockingParkEnd)?

  func parkWait(_ ticket: WaitTicket, deadline: UInt64) -> BlockingParkEnd {
    events.append("park")
    waitParks.append(ticket)
    if let onParkWait { return onParkWait(self, ticket) }
    return waitEnds.isEmpty ? .woken : waitEnds.removeFirst()
  }

  func wakeWait(_ wake: WaitWake) {
    events.append("wake\(wake.thread)")
    wakes.append(wake)
  }
}

private final class ArrivalResults: @unchecked Sendable {
  private let lock = NSLock()
  private var completed = 0
  private var queued = 0
  private var other = 0

  func record(_ result: BarrierArriveResult) {
    lock.lock()
    switch result {
    case .completed: completed += 1
    case .queued: queued += 1
    case .full, .invalid: other += 1
    }
    lock.unlock()
  }

  func counts() -> (completed: Int, queued: Int, other: Int) {
    lock.lock()
    defer { lock.unlock() }
    return (completed, queued, other)
  }
}

private final class BarrierArriveResultBox: @unchecked Sendable {
  private let lock = NSLock()
  private var value: BarrierArriveResult?

  func store(_ result: BarrierArriveResult) {
    lock.lock()
    value = result
    lock.unlock()
  }

  func load() -> BarrierArriveResult? {
    lock.lock()
    defer { lock.unlock() }
    return value
  }
}

private final class BarrierBoolBox: @unchecked Sendable {
  private let lock = NSLock()
  private var value = false

  func store(_ result: Bool) {
    lock.lock()
    value = result
    lock.unlock()
  }

  func load() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return value
  }
}

final class BarrierTests: XCTestCase {
  func testInvalidPartyCountAndThreadZeroAreRefused() throws {
    XCTAssertNil(BarrierFixture(parties: 0))
    let fixture = try XCTUnwrap(BarrierFixture(parties: 2))
    XCTAssertEqual(fixture.barrier.arrive(thread: 0, context: 10), .invalid)
    XCTAssertEqual(
      fixture.barrier.snapshot(),
      KernelBarrierSnapshot(generation: 0, parties: 2, arrived: 0, queued: 0))
  }

  func testSinglePartyCompletesWithoutConsumingWaiterStorage() throws {
    let fixture = try XCTUnwrap(BarrierFixture(capacity: 1, parties: 1))
    var wakes: [WaitWake] = []
    XCTAssertEqual(
      fixture.barrier.arrive(thread: 1, context: 10, release: { wakes.append($0) }),
      .completed(generation: 0, releases: 0))
    XCTAssertTrue(wakes.isEmpty)
    XCTAssertEqual(
      fixture.barrier.snapshot(),
      KernelBarrierSnapshot(generation: 1, parties: 1, arrived: 0, queued: 0))
  }

  func testCompletionReleasesExactFifoBatchAndBarrierReusesGenerations() throws {
    let fixture = try XCTUnwrap(BarrierFixture(capacity: 3, parties: 4))
    for thread in UInt64(1)...UInt64(3) {
      guard case .queued = fixture.barrier.arrive(
        thread: thread, context: 100 + thread)
      else { return XCTFail("arrival \(thread) did not queue") }
    }
    XCTAssertEqual(
      fixture.barrier.snapshot(),
      KernelBarrierSnapshot(generation: 0, parties: 4, arrived: 3, queued: 3))

    var wakes: [WaitWake] = []
    XCTAssertEqual(
      fixture.barrier.arrive(thread: 4, context: 104, release: { wakes.append($0) }),
      .completed(generation: 0, releases: 3))
    XCTAssertEqual(wakes.map(\.thread), [1, 2, 3])
    XCTAssertEqual(wakes.map(\.context), [101, 102, 103])
    XCTAssertEqual(
      fixture.barrier.snapshot(),
      KernelBarrierSnapshot(generation: 1, parties: 4, arrived: 0, queued: 0))

    guard case .queued = fixture.barrier.arrive(thread: 5, context: 105) else {
      return XCTFail("next-generation arrival did not queue")
    }
    XCTAssertEqual(
      fixture.barrier.snapshot(),
      KernelBarrierSnapshot(generation: 1, parties: 4, arrived: 1, queued: 1))
  }

  func testWinningCancellationRetractsArrivalAndCompletionWinsLateCancellation() throws {
    let fixture = try XCTUnwrap(BarrierFixture(capacity: 2, parties: 3))
    guard case .queued(let first) = fixture.barrier.arrive(thread: 1, context: 101) else {
      return XCTFail("first arrival did not queue")
    }
    XCTAssertTrue(fixture.barrier.cancel(first))
    XCTAssertEqual(
      fixture.barrier.snapshot(),
      KernelBarrierSnapshot(generation: 0, parties: 3, arrived: 0, queued: 0))

    guard case .queued(let second) = fixture.barrier.arrive(thread: 2, context: 102) else {
      return XCTFail("second arrival did not queue")
    }
    guard case .queued = fixture.barrier.arrive(thread: 3, context: 103) else {
      return XCTFail("third arrival did not queue after cancellation retraction")
    }
    XCTAssertEqual(
      fixture.barrier.arrive(thread: 4, context: 104),
      .completed(generation: 0, releases: 2))
    XCTAssertFalse(fixture.barrier.cancel(second))
    XCTAssertFalse(fixture.barrier.cancel(first))
    XCTAssertEqual(
      fixture.barrier.snapshot(),
      KernelBarrierSnapshot(generation: 1, parties: 3, arrived: 0, queued: 0))

    guard case .queued = fixture.barrier.arrive(thread: 5, context: 105) else {
      return XCTFail("fixed slot was not reusable in the next generation")
    }
    XCTAssertEqual(
      fixture.barrier.snapshot(),
      KernelBarrierSnapshot(generation: 1, parties: 3, arrived: 1, queued: 1))
  }

  func testUndersizedStorageIsRejectedAndExactCapacityCompletes() throws {
    XCTAssertNil(BarrierFixture(capacity: 1, parties: 3))
    let fixture = try XCTUnwrap(BarrierFixture(capacity: 2, parties: 3))
    guard case .queued = fixture.barrier.arrive(thread: 1, context: 101) else {
      return XCTFail("first arrival did not queue")
    }
    guard case .queued = fixture.barrier.arrive(thread: 2, context: 102) else {
      return XCTFail("second arrival did not queue in exact fixed storage")
    }
    XCTAssertEqual(
      fixture.barrier.snapshot(),
      KernelBarrierSnapshot(generation: 0, parties: 3, arrived: 2, queued: 2))
    XCTAssertEqual(
      fixture.barrier.arrive(thread: 3, context: 103),
      .completed(generation: 0, releases: 2))
    XCTAssertEqual(fixture.barrier.snapshot().generation, 1)
  }

  func testStaleCancelledTicketCannotRetractReusedSlot() throws {
    let fixture = try XCTUnwrap(BarrierFixture(capacity: 1, parties: 2))
    guard case .queued(let cancelled) = fixture.barrier.arrive(thread: 1, context: 101) else {
      return XCTFail("first arrival did not queue")
    }
    XCTAssertTrue(fixture.barrier.cancel(cancelled))
    guard case .queued(let replacement) = fixture.barrier.arrive(thread: 2, context: 102) else {
      return XCTFail("cancelled fixed slot was not reusable")
    }
    XCTAssertEqual(replacement.slot, cancelled.slot)
    XCTAssertFalse(fixture.barrier.cancel(cancelled))
    XCTAssertEqual(
      fixture.barrier.snapshot(),
      KernelBarrierSnapshot(generation: 0, parties: 2, arrived: 1, queued: 1))

    var wakes: [WaitWake] = []
    XCTAssertEqual(
      fixture.barrier.arrive(thread: 3, context: 103, release: { wakes.append($0) }),
      .completed(generation: 0, releases: 1))
    XCTAssertEqual(wakes.map(\.thread), [2])
  }

  func testStaleCompletedTicketCannotRetractSuccessorGenerationSlotReuse() throws {
    let fixture = try XCTUnwrap(BarrierFixture(capacity: 1, parties: 2))
    guard case .queued(let completedTicket) = fixture.barrier.arrive(thread: 1, context: 101) else {
      return XCTFail("first-generation arrival did not queue")
    }
    XCTAssertEqual(
      fixture.barrier.arrive(thread: 2, context: 102),
      .completed(generation: 0, releases: 1))

    guard case .queued(let successor) = fixture.barrier.arrive(thread: 3, context: 103) else {
      return XCTFail("successor-generation arrival did not reuse fixed storage")
    }
    XCTAssertEqual(successor.slot, completedTicket.slot)
    XCTAssertFalse(fixture.barrier.cancel(completedTicket))
    XCTAssertEqual(
      fixture.barrier.snapshot(),
      KernelBarrierSnapshot(generation: 1, parties: 2, arrived: 1, queued: 1))

    var wakes: [WaitWake] = []
    XCTAssertEqual(
      fixture.barrier.arrive(thread: 4, context: 104, release: { wakes.append($0) }),
      .completed(generation: 1, releases: 1))
    XCTAssertEqual(wakes.map(\.thread), [3])
  }

  /// The caller-shaped pause belongs to the short outer gate, not to
  /// rendezvous waiting. Completion's release publication is inside that gate,
  /// so contenders started there can make progress only through the shaped
  /// spinlock retry. The same edge exercises both arrival and cancellation
  /// gate admission without making waiting itself a spin.
  func testStateGatePauseShapesArrivalAndCancellationContentionOnly() throws {
    let fixture = try XCTUnwrap(BarrierFixture(capacity: 1, parties: 2))
    var fastPauses = 0
    guard case .queued(let completedTicket) = fixture.barrier.arrive(
      pause: { fastPauses += 1 },
      thread: 1, context: 101)
    else { return XCTFail("first arrival did not queue") }
    XCTAssertEqual(fastPauses, 0)

    let arrivalPauses = Atomic<Int>(0)
    let cancelPauses = Atomic<Int>(0)
    let arrivalResult = BarrierArriveResultBox()
    let cancelResult = BarrierBoolBox()
    let arriver = Thread {
      arrivalResult.store(fixture.barrier.arrive(
        pause: { arrivalPauses.wrappingAdd(1, ordering: .relaxed) },
        thread: 3, context: 103))
    }
    let canceller = Thread {
      cancelResult.store(fixture.barrier.cancel(
        pause: { cancelPauses.wrappingAdd(1, ordering: .relaxed) },
        completedTicket))
    }
    var observedArrivalPauseInsideGate = false
    var observedCancelPauseInsideGate = false

    XCTAssertEqual(
      fixture.barrier.arrive(thread: 2, context: 102, release: { _ in
        arriver.start()
        canceller.start()
        var spins = 0
        while (arrivalPauses.load(ordering: .relaxed) == 0
          || cancelPauses.load(ordering: .relaxed) == 0), spins < 200_000_000
        {
          spins += 1
        }
        observedArrivalPauseInsideGate = arrivalPauses.load(ordering: .relaxed) != 0
        observedCancelPauseInsideGate = cancelPauses.load(ordering: .relaxed) != 0
      }),
      .completed(generation: 0, releases: 1))
    while !arriver.isFinished || !canceller.isFinished {
      Thread.sleep(forTimeInterval: 0.001)
    }

    XCTAssertTrue(observedArrivalPauseInsideGate)
    XCTAssertTrue(observedCancelPauseInsideGate)
    XCTAssertGreaterThan(arrivalPauses.load(ordering: .relaxed), 0)
    XCTAssertGreaterThan(cancelPauses.load(ordering: .relaxed), 0)
    XCTAssertFalse(cancelResult.load())
    guard case .queued(let successor) = try XCTUnwrap(arrivalResult.load()) else {
      return XCTFail("gate contender did not enter the successor generation")
    }
    XCTAssertTrue(fixture.barrier.cancel(successor))
    XCTAssertEqual(
      fixture.barrier.snapshot(),
      KernelBarrierSnapshot(generation: 1, parties: 2, arrived: 0, queued: 0))
  }

  func testInterruptFormsMaskExactlyTheOuterCompositionEdges() throws {
    let fixture = try XCTUnwrap(BarrierFixture(capacity: 1, parties: 2))
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 91
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    guard case .queued(let ticket) = fixture.barrier.arriveInterrupts(
      thread: 1, context: 101, mask: mask, restore: restore)
    else { return XCTFail("first masked arrival did not queue") }
    XCTAssertEqual(
      fixture.barrier.arriveInterrupts(
        thread: 2, context: 102, mask: mask, restore: restore),
      .completed(generation: 0, releases: 1))
    XCTAssertFalse(fixture.barrier.cancelInterrupts(ticket, mask: mask, restore: restore))
    XCTAssertEqual(
      fixture.barrier.snapshotInterrupts(mask: mask, restore: restore),
      KernelBarrierSnapshot(generation: 1, parties: 2, arrived: 0, queued: 0))
    XCTAssertEqual(events, [
      "mask", "restore:91",
      "mask", "restore:91",
      "mask", "restore:91",
      "mask", "restore:91",
    ])
  }

  func testBlockingTimeoutAndCancellationRetractArrivals() throws {
    let fixture = try XCTUnwrap(BarrierFixture(capacity: 1, parties: 2))
    var machine = BarrierMachine()
    machine.waitEnds = [.timeout]
    XCTAssertEqual(
      fixture.barrier.arriveBlocking(
        thread: 1, context: 101, deadline: 44, machine: &machine),
      .timeout)
    XCTAssertEqual(machine.waitParks.count, 1)
    XCTAssertEqual(
      fixture.barrier.snapshot(),
      KernelBarrierSnapshot(generation: 0, parties: 2, arrived: 0, queued: 0))

    machine.waitEnds = [.cancelled]
    XCTAssertEqual(
      fixture.barrier.arriveBlocking(thread: 4, context: 104, machine: &machine),
      .cancelled)
    XCTAssertEqual(machine.waitParks.count, 2)
    XCTAssertEqual(
      fixture.barrier.snapshot(),
      KernelBarrierSnapshot(generation: 0, parties: 2, arrived: 0, queued: 0))
    XCTAssertEqual(machine.waitParks.count, 2)
  }

  func testBlockingCompletionBeforeTimeoutIsReleaseAndWakeIsForwarded() throws {
    let fixture = try XCTUnwrap(BarrierFixture(capacity: 1, parties: 2))
    var machine = BarrierMachine()
    machine.onParkWait = { machine, _ in
      var releases: [WaitWake] = []
      XCTAssertEqual(
        fixture.barrier.arrive(thread: 2, context: 102, release: { releases.append($0) }),
        .completed(generation: 0, releases: 1))
      for release in releases { machine.wakeWait(release) }
      return .timeout
    }
    XCTAssertEqual(
      fixture.barrier.arriveBlocking(
        thread: 1, context: 101, deadline: 44, machine: &machine),
      .released)
    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertEqual(machine.wakes[0].thread, 1)
    XCTAssertEqual(machine.wakes[0].context, 101)
    XCTAssertEqual(
      fixture.barrier.snapshot(),
      KernelBarrierSnapshot(generation: 1, parties: 2, arrived: 0, queued: 0))
  }

  func testBlockingInterruptTimeoutMasksAdmissionAndCancellationButNotPark() throws {
    let fixture = try XCTUnwrap(BarrierFixture(capacity: 1, parties: 2))
    var machine = BarrierMachine()
    machine.waitEnds = [.timeout]
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 55
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    XCTAssertEqual(
      fixture.barrier.arriveBlockingInterrupts(
        thread: 1, context: 101, deadline: 44, machine: &machine,
        mask: mask, restore: restore),
      .timeout)
    XCTAssertEqual(machine.events, ["park"])
    XCTAssertEqual(
      fixture.barrier.snapshot(),
      KernelBarrierSnapshot(generation: 0, parties: 2, arrived: 0, queued: 0))
    XCTAssertEqual(events, [
      "mask", "restore:55",
      "mask", "restore:55",
    ])
  }

  func testBlockingFinalArrivalReleasesWithoutParkingAndInterruptMaskingIsExact() throws {
    let fixture = try XCTUnwrap(BarrierFixture(capacity: 1, parties: 2))
    guard case .queued = fixture.barrier.arrive(thread: 1, context: 101) else {
      return XCTFail("first arrival did not queue")
    }
    var machine = BarrierMachine()
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 77
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    XCTAssertEqual(
      fixture.barrier.arriveBlockingInterrupts(
        thread: 2, context: 102, machine: &machine,
        mask: mask, restore: restore),
      .released)
    XCTAssertTrue(machine.waitParks.isEmpty)
    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertEqual(machine.wakes[0].thread, 1)
    XCTAssertEqual(events, ["mask", "restore:77"])
  }

  func testConcurrentArrivalsCommitExactlyOneCompletionAtScale() throws {
    let parties = 128
    let fixture = try XCTUnwrap(BarrierFixture(capacity: parties - 1, parties: UInt64(parties)))
    let results = ArrivalResults()
    DispatchQueue.concurrentPerform(iterations: parties) { index in
      let thread = UInt64(index + 1)
      results.record(fixture.barrier.arrive(thread: thread, context: 1_000 + thread))
    }
    let counts = results.counts()
    XCTAssertEqual(counts.completed, 1)
    XCTAssertEqual(counts.queued, parties - 1)
    XCTAssertEqual(counts.other, 0)
    XCTAssertEqual(
      fixture.barrier.snapshot(),
      KernelBarrierSnapshot(
        generation: 1, parties: UInt64(parties), arrived: 0, queued: 0))
  }

  func testFixedStorageTurnoverAcrossManyGenerationsAtScale() throws {
    let parties = 65
    let generations = 64
    let fixture = try XCTUnwrap(BarrierFixture(capacity: parties - 1, parties: UInt64(parties)))
    for generation in UInt64(0)..<UInt64(generations) {
      for index in 1..<parties {
        let thread = UInt64(index)
        guard case .queued = fixture.barrier.arrive(
          thread: thread, context: 10_000 + thread)
        else { return XCTFail("generation \(generation) arrival \(index) did not queue") }
      }
      var wakes: [WaitWake] = []
      XCTAssertEqual(
        fixture.barrier.arrive(
          thread: UInt64(parties), context: 20_000,
          release: { wakes.append($0) }),
        .completed(generation: generation, releases: UInt32(parties - 1)))
      XCTAssertEqual(wakes.count, parties - 1)
      XCTAssertEqual(wakes.map(\.thread), (1..<parties).map { UInt64($0) })
      XCTAssertEqual(
        fixture.barrier.snapshot(),
        KernelBarrierSnapshot(
          generation: generation + 1, parties: UInt64(parties), arrived: 0, queued: 0))
    }
  }

  /// A scoped arrival runs its body before the party edge and pairs a normal
  /// result with exact release evidence. The completing arrival never parks;
  /// the older queued party is released through the machine before the scoped
  /// result escapes.
  func testScopedArrivalCompletesGenerationAndForwardsRelease() throws {
    let fixture = try XCTUnwrap(BarrierFixture(capacity: 1, parties: 2))
    guard case .queued = fixture.barrier.arrive(thread: 1, context: 101) else {
      return XCTFail("first arrival did not queue")
    }
    var machine = BarrierMachine()

    let result: BlockingScopedBarrierArrivalResult<Int> =
      fixture.barrier.withArrivalBlocking(thread: 2, context: 102, machine: &machine) {
        XCTAssertEqual(fixture.barrier.snapshot().arrived, 1)
        return 42
      }
    guard case .released(let value) = consume result else {
      return XCTFail("scoped completing arrival was not released")
    }
    XCTAssertEqual(value, 42)
    XCTAssertTrue(machine.waitParks.isEmpty)
    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertEqual(machine.wakes[0].thread, 1)
    XCTAssertEqual(machine.wakes[0].context, 101)
    XCTAssertEqual(
      fixture.barrier.snapshot(),
      KernelBarrierSnapshot(generation: 1, parties: 2, arrived: 0, queued: 0))
  }

  /// Timeout evidence is paired with the body result because the body had
  /// already run when its arrival was admitted. Retraction is exact: the
  /// timed-out party does not remain counted toward the generation.
  func testScopedArrivalTimeoutCarriesBodyResultAndRetractsParty() throws {
    let fixture = try XCTUnwrap(BarrierFixture(capacity: 1, parties: 2))
    var machine = BarrierMachine()
    machine.waitEnds = [.timeout]

    let result: BlockingScopedBarrierArrivalResult<Int> =
      fixture.barrier.withArrivalBlocking(
        thread: 1, context: 101, deadline: 44, machine: &machine
      ) {
        XCTAssertEqual(fixture.barrier.snapshot().arrived, 0)
        return 7
      }
    guard case .timeout(let value) = consume result else {
      return XCTFail("scoped arrival did not preserve timeout evidence")
    }
    XCTAssertEqual(value, 7)
    XCTAssertEqual(machine.waitParks.count, 1)
    XCTAssertEqual(
      fixture.barrier.snapshot(),
      KernelBarrierSnapshot(generation: 0, parties: 2, arrived: 0, queued: 0))

    var invalidBodyRuns = 0
    let invalid: BlockingScopedBarrierArrivalResult<Int> =
      fixture.barrier.withArrivalBlocking(thread: 0, context: 1, machine: &machine) {
        invalidBodyRuns += 1
        return 1
      }
    guard case .invalid = consume invalid else {
      return XCTFail("zero-thread scoped arrival was not invalid")
    }
    XCTAssertEqual(invalidBodyRuns, 0)
    XCTAssertEqual(fixture.barrier.snapshot().arrived, 0)
  }

  /// A throwing participant still arrives before its error escapes. In a
  /// one-party barrier that deferred arrival is the completing edge, so the
  /// generation cannot be stranded by producer failure.
  func testScopedArrivalPublishesAcrossThrow() throws {
    let fixture = try XCTUnwrap(BarrierFixture(capacity: 1, parties: 1))
    var machine = BarrierMachine()
    var bodyRuns = 0

    do {
      let throwing: BlockingScopedBarrierArrivalResult<Int> =
        try fixture.barrier.withArrivalBlocking(thread: 1, context: 101, machine: &machine) { () -> Int in
          bodyRuns += 1
          throw ScopedBarrierFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped barrier body returned normally")
    } catch {
      XCTAssertTrue(error is ScopedBarrierFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertTrue(machine.waitParks.isEmpty)
    XCTAssertEqual(
      fixture.barrier.snapshot(),
      KernelBarrierSnapshot(generation: 1, parties: 1, arrived: 0, queued: 0))
  }

  /// The interrupt-safe scoped form keeps the arbitrary body outside the
  /// architecture mask. Both normal and throwing one-party completion use
  /// exactly one mask pair for the primitive arrival edge and never park.
  func testScopedArrivalInterruptsMaskPrimitiveEdgesOnly() throws {
    let fixture = try XCTUnwrap(BarrierFixture(capacity: 1, parties: 1))
    var machine = BarrierMachine()
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 91
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let result: BlockingScopedBarrierArrivalResult<Int> =
      fixture.barrier.withArrivalBlockingInterrupts(
        thread: 1, context: 101, machine: &machine,
        mask: mask, restore: restore
      ) {
        XCTAssertTrue(events.isEmpty)
        return 13
      }
    guard case .released(let value) = consume result else {
      return XCTFail("masked scoped arrival did not complete")
    }
    XCTAssertEqual(value, 13)
    XCTAssertEqual(events, ["mask", "restore:91"])

    do {
      let throwing: BlockingScopedBarrierArrivalResult<Void> =
        try fixture.barrier.withArrivalBlockingInterrupts(
          thread: 1, context: 102, machine: &machine,
          mask: mask, restore: restore
        ) {
          XCTAssertEqual(events, ["mask", "restore:91"])
          throw ScopedBarrierFailure()
        }
      _ = consume throwing
      XCTFail("throwing masked scoped arrival returned normally")
    } catch {
      XCTAssertTrue(error is ScopedBarrierFailure)
    }
    XCTAssertEqual(events, [
      "mask", "restore:91",
      "mask", "restore:91",
    ])
    XCTAssertTrue(machine.waitParks.isEmpty)
    XCTAssertEqual(fixture.barrier.snapshot().generation, 2)
  }
}
