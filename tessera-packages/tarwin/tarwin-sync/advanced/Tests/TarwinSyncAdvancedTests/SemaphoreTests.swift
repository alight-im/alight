import Synchronization
import XCTest

@testable import TarwinSync
@testable import TarwinSyncAdvanced

private struct ScopedPermitFailure: Error {}

/// Fixed pinned storage for one counting semaphore. The reference object is
/// only the host test's pinning box; the primitive remains noncopyable and
/// performs no allocation after initialization.
private final class SemaphoreFixture: @unchecked Sendable {
  let state: UnsafeMutablePointer<KernelSemaphoreState>
  let sleepers: UnsafeMutableBufferPointer<WaitQueueSleeper>
  let head: UnsafeMutablePointer<Int>
  let tail: UnsafeMutablePointer<Int>
  let semaphore: KernelSemaphore

  init?(capacity: Int = 8, initial: UInt64 = 0, maximum: UInt64 = 8) {
    let state = UnsafeMutablePointer<KernelSemaphoreState>.allocate(capacity: 1)
    let sleepers = UnsafeMutableBufferPointer<WaitQueueSleeper>.allocate(capacity: capacity)
    let head = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let tail = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    state.initialize(to: KernelSemaphoreState())
    sleepers.initialize(repeating: WaitQueueSleeper())
    head.initialize(to: -1)
    tail.initialize(to: -1)
    guard let queue = KernelWaitQueue(sleepers: sleepers, head: head, tail: tail),
      let semaphore = KernelSemaphore(
        state: state, queue: consume queue,
        initialPermits: initial, maximumPermits: maximum)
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
    self.semaphore = semaphore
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

/// Sendable host-test storage for one semaphore admission result produced on
/// a contending thread. The primitive itself remains fixed noncopyable storage.
private final class SemaphoreWaitResultBox: @unchecked Sendable {
  private let lock = NSLock()
  private var value: SemaphoreWaitResult?

  func store(_ result: SemaphoreWaitResult) {
    lock.lock()
    value = result
    lock.unlock()
  }

  func load() -> SemaphoreWaitResult? {
    lock.lock()
    let result = value
    lock.unlock()
    return result
  }
}

/// Sendable host-test storage for handing a started thread back to the test
/// after a scripted machine edge starts it.
private final class SemaphoreThreadBox: @unchecked Sendable {
  private let lock = NSLock()
  private var thread: Thread?

  func store(_ value: Thread) {
    lock.lock()
    thread = value
    lock.unlock()
  }

  func load() -> Thread? {
    lock.lock()
    let value = thread
    lock.unlock()
    return value
  }
}

private final class SemaphoreMachine: WaitQueueBlockingMachine, @unchecked Sendable {
  var events: [String] = []
  var waitEnds: [BlockingParkEnd] = []
  var waitParks: [WaitTicket] = []
  var wakes: [WaitWake] = []
  var onParkWait: ((SemaphoreMachine, WaitTicket) -> BlockingParkEnd)?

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

final class SemaphoreTests: XCTestCase {
  func testInvalidCapacityShapesAndThreadZeroAreRefused() throws {
    XCTAssertNil(SemaphoreFixture(initial: 0, maximum: 0))
    XCTAssertNil(SemaphoreFixture(initial: 2, maximum: 1))
    let fixture = try XCTUnwrap(SemaphoreFixture(initial: 1, maximum: 1))
    XCTAssertEqual(fixture.semaphore.wait(thread: 0, context: 1), .invalid)
    XCTAssertEqual(fixture.semaphore.permitCount(), 1)
  }

  func testImmediateAccountingDirectGrantAndMaximumValidation() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(initial: 2, maximum: 4))
    XCTAssertEqual(fixture.semaphore.wait(thread: 1, context: 101), .acquired)
    XCTAssertTrue(fixture.semaphore.tryWait())
    XCTAssertFalse(fixture.semaphore.tryWait())
    XCTAssertEqual(fixture.semaphore.permitCount(), 0)

    guard case .queued = fixture.semaphore.wait(thread: 2, context: 202) else {
      return XCTFail("empty semaphore did not queue")
    }
    XCTAssertEqual(fixture.semaphore.permitCount(), 0)
    XCTAssertEqual(fixture.semaphore.queuedCount(), 1)
    XCTAssertEqual(fixture.semaphore.signal(count: 0), .invalid)

    var wakes: [WaitWake] = []
    XCTAssertEqual(
      fixture.semaphore.signal(count: 2) { wake in wakes.append(wake) },
      .signaled(grants: 1, freePermits: 1))
    XCTAssertEqual(wakes.count, 1)
    XCTAssertEqual(wakes[0].thread, 2)
    XCTAssertEqual(wakes[0].context, 202)
    XCTAssertEqual(fixture.semaphore.queuedCount(), 0)
    XCTAssertTrue(fixture.semaphore.tryWait())
    XCTAssertEqual(fixture.semaphore.permitCount(), 0)
  }

  func testOverflowIsNonDestructiveAndDoesNotPartiallyGrant() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(initial: 0, maximum: 2))
    guard case .queued = fixture.semaphore.wait(thread: 1, context: 10) else {
      return XCTFail("waiter did not queue")
    }
    // One direct grant plus three free permits would take the count above
    // capacity two. The primitive must not grant the direct half and then
    // report overflow for the rest.
    var wakes: [WaitWake] = []
    XCTAssertEqual(
      fixture.semaphore.signal(count: 4) { wake in wakes.append(wake) },
      .atMaximum)
    XCTAssertTrue(wakes.isEmpty)
    XCTAssertEqual(fixture.semaphore.permitCount(), 0)
    XCTAssertEqual(fixture.semaphore.queuedCount(), 1)

    XCTAssertEqual(
      fixture.semaphore.signal(count: 2) { wake in wakes.append(wake) },
      .signaled(grants: 1, freePermits: 1))
    XCTAssertEqual(wakes.map(\.thread), [1])
    XCTAssertEqual(fixture.semaphore.permitCount(), 1)
  }

  func testCancelledMiddleWaiterDoesNotDisturbFifoGrantOrder() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(initial: 0, maximum: 3))
    var tickets: [SemaphoreTicket] = []
    for thread in UInt64(1)...3 {
      guard case .queued(let ticket) = fixture.semaphore.wait(
        thread: thread, context: thread * 100)
      else { return XCTFail("waiter did not queue") }
      tickets.append(ticket)
    }
    XCTAssertTrue(fixture.semaphore.cancel(tickets[1]))
    var wakes: [WaitWake] = []
    XCTAssertEqual(
      fixture.semaphore.signal(count: 2) { wake in wakes.append(wake) },
      .signaled(grants: 2, freePermits: 0))
    XCTAssertEqual(wakes.map(\.thread), [1, 3])
    XCTAssertEqual(wakes.map(\.context), [100, 300])
    XCTAssertEqual(fixture.semaphore.queuedCount(), 0)
  }

  func testCancellationBeforeGrantAndGrantBeforeCancellationAreExact() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(initial: 0, maximum: 2))
    guard case .queued(let first) = fixture.semaphore.wait(thread: 1, context: 10) else {
      return XCTFail("first waiter did not queue")
    }
    XCTAssertTrue(fixture.semaphore.cancel(first))
    XCTAssertEqual(fixture.semaphore.queuedCount(), 0)
    XCTAssertEqual(fixture.semaphore.signal(), .signaled(grants: 0, freePermits: 1))
    XCTAssertTrue(fixture.semaphore.tryWait())

    guard case .queued(let second) = fixture.semaphore.wait(thread: 2, context: 20) else {
      return XCTFail("second waiter did not queue")
    }
    XCTAssertEqual(fixture.semaphore.signal(), .signaled(grants: 1, freePermits: 0))
    XCTAssertFalse(fixture.semaphore.cancel(second))
    XCTAssertEqual(fixture.semaphore.permitCount(), 0)
    XCTAssertFalse(fixture.semaphore.tryWait())
  }

  func testSignalUsesExactFifoOrderAtFixedStorageScale() throws {
    let queuedThreads = 128
    let fixture = try XCTUnwrap(
      SemaphoreFixture(capacity: queuedThreads, initial: 0, maximum: 256))
    for index in 0..<queuedThreads {
      let thread = UInt64(index + 1)
      guard case .queued = fixture.semaphore.wait(
        thread: thread, context: UInt64(1_000 + index))
      else { return XCTFail("waiter \(thread) did not queue") }
    }
    XCTAssertEqual(fixture.semaphore.queuedCount(), queuedThreads)

    var firstWakes: [WaitWake] = []
    XCTAssertEqual(
      fixture.semaphore.signal(count: 64) { wake in firstWakes.append(wake) },
      .signaled(grants: 64, freePermits: 0))
    XCTAssertEqual(firstWakes.map(\.thread), (1...64).map { UInt64($0) })
    XCTAssertEqual(fixture.semaphore.queuedCount(), 64)

    var secondWakes: [WaitWake] = []
    XCTAssertEqual(
      fixture.semaphore.signal(count: 128) { wake in secondWakes.append(wake) },
      .signaled(grants: 64, freePermits: 64))
    XCTAssertEqual(secondWakes.map(\.thread), (65...128).map { UInt64($0) })
    XCTAssertEqual(fixture.semaphore.queuedCount(), 0)
    XCTAssertEqual(fixture.semaphore.permitCount(), 64)
    for _ in 0..<64 { XCTAssertTrue(fixture.semaphore.tryWait()) }
    XCTAssertFalse(fixture.semaphore.tryWait())
  }

  func testInterruptFormsMaskExactlyTheirPrimitiveEdges() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(initial: 1, maximum: 2))
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 77
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    XCTAssertEqual(
      fixture.semaphore.waitInterrupts(
        thread: 1, context: 10, mask: mask, restore: restore),
      .acquired)
    guard case .queued(let ticket) = fixture.semaphore.waitInterrupts(
      thread: 2, context: 20, mask: mask, restore: restore)
    else { return XCTFail("second waiter did not queue") }
    XCTAssertEqual(
      fixture.semaphore.signalInterrupts(count: 2, mask: mask, restore: restore),
      .signaled(grants: 1, freePermits: 1))
    XCTAssertFalse(fixture.semaphore.cancelInterrupts(ticket, mask: mask, restore: restore))
    XCTAssertEqual(fixture.semaphore.permitCountInterrupts(mask: mask, restore: restore), 1)
    XCTAssertEqual(fixture.semaphore.queuedCountInterrupts(mask: mask, restore: restore), 0)
    XCTAssertTrue(fixture.semaphore.tryWaitInterrupts(mask: mask, restore: restore))
    XCTAssertEqual(events, [
      "mask", "restore:77",
      "mask", "restore:77",
      "mask", "restore:77",
      "mask", "restore:77",
      "mask", "restore:77",
      "mask", "restore:77",
      "mask", "restore:77",
    ])
  }

  func testBlockingTimeoutRetractsTicketAndFullStorageIsReported() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(capacity: 1, initial: 0, maximum: 2))
    var machine = SemaphoreMachine()
    machine.waitEnds = [.timeout]
    XCTAssertEqual(
      fixture.semaphore.waitBlocking(
        thread: 1, context: 10, deadline: 12, machine: &machine),
      .timeout)
    XCTAssertEqual(machine.waitParks.count, 1)
    XCTAssertEqual(fixture.semaphore.queuedCount(), 0)

    guard case .queued = fixture.semaphore.wait(thread: 2, context: 20) else {
      return XCTFail("fixture waiter did not queue")
    }
    machine.waitEnds = []
    XCTAssertEqual(
      fixture.semaphore.waitBlocking(thread: 3, context: 30, machine: &machine),
      .full)
    XCTAssertEqual(machine.waitParks.count, 1)
  }

  func testBlockingGrantBeforeTimeoutIsAcquisitionAndWakeIsForwarded() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(initial: 0, maximum: 2))
    var machine = SemaphoreMachine()
    machine.onParkWait = { machine, _ in
      XCTAssertEqual(
        fixture.semaphore.signal { wake in machine.wakeWait(wake) },
        .signaled(grants: 1, freePermits: 0))
      return .timeout
    }
    XCTAssertEqual(
      fixture.semaphore.waitBlocking(
        thread: 1, context: 10, deadline: 12, machine: &machine),
      .acquired)
    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertEqual(machine.wakes[0].thread, 1)
    XCTAssertEqual(machine.wakes[0].context, 10)
    XCTAssertEqual(fixture.semaphore.queuedCount(), 0)
    XCTAssertEqual(fixture.semaphore.permitCount(), 0)
  }

  func testBlockingSignalWakesLargeFifoBatchInOrder() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(capacity: 32, initial: 0, maximum: 64))
    for index in 0..<32 {
      guard case .queued = fixture.semaphore.wait(
        thread: UInt64(index + 1), context: UInt64(500 + index))
      else { return XCTFail("waiter did not queue") }
    }
    var machine = SemaphoreMachine()
    XCTAssertEqual(
      fixture.semaphore.signalBlocking(count: 40, machine: &machine),
      .signaled(grants: 32, freePermits: 8))
    XCTAssertEqual(machine.wakes.count, 32)
    XCTAssertEqual(machine.wakes.map(\.thread), (1...32).map { UInt64($0) })
    XCTAssertEqual(machine.wakes.map(\.context), (500...531).map { UInt64($0) })
    XCTAssertTrue(machine.waitParks.isEmpty)
  }

  /// The caller-shaped pause belongs to the short internal state gate, not to
  /// permit waiting. Starting the contender only after signal publication is
  /// already inside that gate makes the race exact: its admission can make
  /// progress only through the shaped spinlock retry.
  func testStateGatePauseShapesContentionOnly() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(initial: 1, maximum: 2))
    var fastPauses = 0
    XCTAssertEqual(
      fixture.semaphore.wait(
        pause: { fastPauses += 1 },
        thread: 9, context: 90),
      .acquired)
    XCTAssertEqual(fastPauses, 0)
    guard case .queued = fixture.semaphore.wait(thread: 1, context: 10) else {
      return XCTFail("first waiter did not queue")
    }

    let pauses = Atomic<Int>(0)
    let result = SemaphoreWaitResultBox()
    let contender = Thread {
      result.store(fixture.semaphore.wait(
        pause: { pauses.wrappingAdd(1, ordering: .relaxed) },
        thread: 2, context: 20))
    }
    var observedPauseInsideGate = false
    XCTAssertEqual(
      fixture.semaphore.signal { _ in
        contender.start()
        var spins = 0
        while pauses.load(ordering: .relaxed) == 0, spins < 200_000_000 {
          spins += 1
        }
        observedPauseInsideGate = pauses.load(ordering: .relaxed) != 0
      },
      .signaled(grants: 1, freePermits: 0))
    while !contender.isFinished { Thread.sleep(forTimeInterval: 0.001) }

    XCTAssertTrue(observedPauseInsideGate)
    XCTAssertGreaterThan(pauses.load(ordering: .relaxed), 0)
    guard case .queued(let contenderTicket) = try XCTUnwrap(result.load()) else {
      return XCTFail("gate contender did not queue")
    }
    XCTAssertTrue(fixture.semaphore.cancel(contenderTicket))
  }

  /// Blocking timeout resolution re-enters the same primitive gate after the
  /// machine resumes. An auxiliary direct grant holds that gate in its wake
  /// publication until the timeout path's pause is observed, making the race
  /// deterministic without turning permit waiting itself into spin waiting.
  func testBlockingCancellationForwardsPauseToStateGate() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(capacity: 3, initial: 0, maximum: 2))
    guard case .queued = fixture.semaphore.wait(thread: 3, context: 30) else {
      return XCTFail("auxiliary waiter did not queue")
    }

    let pauses = Atomic<Int>(0)
    let holderInsideGate = Atomic<Int>(0)
    let observedPauseInsideGate = Atomic<Int>(0)
    let holderBox = SemaphoreThreadBox()
    var machine = SemaphoreMachine()
    machine.waitEnds = [.timeout]
    machine.onParkWait = { _, _ in
      let holder = Thread {
        _ = fixture.semaphore.signal { _ in
          holderInsideGate.store(1, ordering: .relaxed)
          var spins = 0
          while pauses.load(ordering: .relaxed) == 0, spins < 200_000_000 {
            spins += 1
          }
          if pauses.load(ordering: .relaxed) != 0 {
            observedPauseInsideGate.store(1, ordering: .relaxed)
          }
        }
      }
      holderBox.store(holder)
      holder.start()
      var spins = 0
      while holderInsideGate.load(ordering: .relaxed) == 0, spins < 10_000_000 {
        spins += 1
      }
      return .timeout
    }

    XCTAssertEqual(
      fixture.semaphore.waitBlocking(
        thread: 2, context: 20,
        pause: { pauses.wrappingAdd(1, ordering: .relaxed) },
        machine: &machine),
      .timeout)
    let holder = try XCTUnwrap(holderBox.load())
    while !holder.isFinished { Thread.sleep(forTimeInterval: 0.001) }

    XCTAssertEqual(holderInsideGate.load(ordering: .relaxed), 1)
    XCTAssertEqual(observedPauseInsideGate.load(ordering: .relaxed), 1)
    XCTAssertGreaterThan(pauses.load(ordering: .relaxed), 0)
    XCTAssertEqual(fixture.semaphore.queuedCount(), 0)
    XCTAssertEqual(fixture.semaphore.permitCount(), 0)
  }

  /// A scoped permit runs its body exactly once while holding the permit
  /// and republishes exactly one permit across normal or throwing return.
  /// The permit count the acquisition consumed is therefore exactly
  /// restored before the result or error escapes.
  func testScopedPermitReturnsValueAndRepublishesAcrossThrow() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(initial: 1, maximum: 2))
    var machine = SemaphoreMachine()

    let result: BlockingScopedPermitResult<Int> = fixture.semaphore.withPermitBlocking(
      thread: 1, context: 101, machine: &machine
    ) {
      XCTAssertEqual(fixture.semaphore.permitCount(), 0)
      return 31
    }
    switch consume result {
    case .completed(let value):
      XCTAssertEqual(value, 31)
    default:
      XCTFail("uncontended scoped permit acquisition did not complete")
    }
    XCTAssertTrue(machine.waitParks.isEmpty)
    XCTAssertEqual(fixture.semaphore.permitCount(), 1)

    var bodyRuns = 0
    do {
      let throwing: BlockingScopedPermitResult<Int> = try fixture.semaphore.withPermitBlocking(
        thread: 1, context: 101, machine: &machine
      ) { () -> Int in
        bodyRuns += 1
        throw ScopedPermitFailure()
      }
      _ = consume throwing
      XCTFail("throwing scoped permit body returned normally")
    } catch {
      XCTAssertTrue(error is ScopedPermitFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(fixture.semaphore.permitCount(), 1)
    XCTAssertTrue(fixture.semaphore.tryWait())
    XCTAssertEqual(fixture.semaphore.permitCount(), 0)
  }

  /// Scoped refusal is the primitive's exact blocking-admission evidence.
  /// A deadline winning before grant removes the queued ticket and leaves
  /// no permit behind; invalid thread zero and full fixed storage never run
  /// the body and consume nothing.
  func testScopedPermitRefusalsRunNoBodyAndAcquireNothing() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(capacity: 1, initial: 0, maximum: 2))
    var machine = SemaphoreMachine()
    machine.waitEnds = [.timeout]
    var bodyRuns = 0

    let timedOut: BlockingScopedPermitResult<Int> = fixture.semaphore.withPermitBlocking(
      thread: 1, context: 10, deadline: 12, machine: &machine
    ) {
      bodyRuns += 1
      return 1
    }
    guard case .timeout = consume timedOut else {
      return XCTFail("scoped permit did not preserve timeout evidence")
    }
    XCTAssertEqual(machine.waitParks.count, 1)
    XCTAssertEqual(fixture.semaphore.queuedCount(), 0)
    XCTAssertEqual(fixture.semaphore.permitCount(), 0)

    let invalid: BlockingScopedPermitResult<Int> = fixture.semaphore.withPermitBlocking(
      thread: 0, context: 10, machine: &machine
    ) {
      bodyRuns += 1
      return 1
    }
    guard case .invalid = consume invalid else {
      return XCTFail("thread zero was not refused")
    }

    guard case .queued = fixture.semaphore.wait(thread: 7, context: 70) else {
      return XCTFail("fixture waiter did not queue")
    }
    machine.waitEnds = []
    let full: BlockingScopedPermitResult<Int> = fixture.semaphore.withPermitBlocking(
      thread: 2, context: 20, machine: &machine
    ) {
      bodyRuns += 1
      return 1
    }
    guard case .full = consume full else {
      return XCTFail("exhausted fixed storage was not reported")
    }
    XCTAssertEqual(machine.waitParks.count, 1)
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(fixture.semaphore.queuedCount(), 1)
    XCTAssertEqual(fixture.semaphore.permitCount(), 0)
  }

  /// The deferred publication is an ordinary exact FIFO grant edge: a
  /// waiter queued while the body held the permit receives the direct
  /// transfer, and the scheduler machine sees its frozen wake evidence
  /// before the scoped result returns.
  func testScopedPermitReleaseTransfersDirectlyToQueuedWaiter() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(capacity: 2, initial: 1, maximum: 2))
    var machine = SemaphoreMachine()

    let result: BlockingScopedPermitResult<Int> = fixture.semaphore.withPermitBlocking(
      thread: 1, context: 10, machine: &machine
    ) {
      guard case .queued = fixture.semaphore.wait(thread: 2, context: 20) else {
        XCTFail("waiter did not queue inside the scoped section")
        return 0
      }
      return 5
    }
    guard case .completed(let value) = consume result else {
      return XCTFail("scoped permit acquisition did not complete")
    }
    XCTAssertEqual(value, 5)
    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertEqual(machine.wakes[0].thread, 2)
    XCTAssertEqual(machine.wakes[0].context, 20)
    XCTAssertEqual(fixture.semaphore.queuedCount(), 0)
    // The permit was transferred to the waiter, not published as free
    // storage: nothing remains for a later consumer until that grant is
    // itself republished.
    XCTAssertEqual(fixture.semaphore.permitCount(), 0)
    XCTAssertFalse(fixture.semaphore.tryWait())
  }

  /// The interrupt-safe scoped form masks exactly the primitive gate
  /// sections of admission and the deferred publication. The body itself
  /// runs outside every architecture-masked interval.
  func testScopedPermitInterruptFormMasksPrimitiveEdgesOnly() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(initial: 1, maximum: 2))
    var machine = SemaphoreMachine()
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 77
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let result: BlockingScopedPermitResult<Int> = fixture.semaphore.withPermitBlockingInterrupts(
      thread: 1, context: 10, machine: &machine,
      mask: mask, restore: restore
    ) {
      XCTAssertEqual(events, ["mask", "restore:77"])
      return 9
    }
    guard case .completed(let value) = consume result else {
      return XCTFail("scoped permit acquisition did not complete")
    }
    XCTAssertEqual(value, 9)
    XCTAssertEqual(events, [
      "mask", "restore:77",
      "mask", "restore:77",
    ])
    XCTAssertEqual(fixture.semaphore.permitCount(), 1)
  }

  /// Grant-before-timeout linearization is preserved through the scoped
  /// form: when the direct transfer wins before the deadline resume, the
  /// admission is an acquisition, the body runs and the deferred
  /// publication still republishes exactly one permit. Nothing about the
  /// racing scheduler edge leaks into the section's counting.
  func testScopedPermitGrantBeforeTimeoutRunsBodyAndRepublishes() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(capacity: 2, initial: 0, maximum: 2))
    var machine = SemaphoreMachine()
    machine.onParkWait = { machine, _ in
      XCTAssertEqual(
        fixture.semaphore.signal { wake in machine.wakeWait(wake) },
        .signaled(grants: 1, freePermits: 0))
      return .timeout
    }

    var bodyRuns = 0
    let result: BlockingScopedPermitResult<Int> = fixture.semaphore.withPermitBlocking(
      thread: 1, context: 10, deadline: 12, machine: &machine
    ) {
      bodyRuns += 1
      return 7
    }
    guard case .completed(let value) = consume result else {
      return XCTFail("grant-before-timeout acquisition did not complete")
    }
    XCTAssertEqual(value, 7)
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertEqual(machine.wakes[0].thread, 1)
    // The transferred permit was held through the body and republished as
    // free storage because no waiter remained at the release edge.
    XCTAssertEqual(fixture.semaphore.permitCount(), 1)
    XCTAssertEqual(fixture.semaphore.queuedCount(), 0)
  }

  /// A scoped nonblocking permit section consumes only an immediately free
  /// permit, runs no body when none exists and republishes a won permit even
  /// though admission never named a thread or parked.
  func testScopedTryPermitCompletionAndUnavailableEvidence() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(initial: 1, maximum: 2))
    var machine = SemaphoreMachine()

    let result: BlockingScopedSemaphoreTryPermitResult<Int> =
      fixture.semaphore.withTryPermitBlocking(machine: &machine) {
        XCTAssertEqual(fixture.semaphore.permitCount(), 0)
        return 21
      }
    guard case .completed(let value) = consume result else {
      return XCTFail("uncontended scoped try permit acquisition did not complete")
    }
    XCTAssertEqual(value, 21)
    XCTAssertTrue(machine.waitParks.isEmpty)
    XCTAssertTrue(machine.wakes.isEmpty)
    XCTAssertEqual(fixture.semaphore.permitCount(), 1)

    XCTAssertEqual(fixture.semaphore.tryWait(), true)
    var bodyRuns = 0
    let unavailable: BlockingScopedSemaphoreTryPermitResult<Int> =
      fixture.semaphore.withTryPermitBlocking(machine: &machine) {
        bodyRuns += 1
        return 0
      }
    guard case .unavailable = consume unavailable else {
      return XCTFail("empty scoped try permit acquisition was not exact refusal")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(fixture.semaphore.permitCount(), 0)
    XCTAssertEqual(fixture.semaphore.queuedCount(), 0)
  }

  /// The deferred release of a throwing try scope is real semaphore
  /// publication: a waiter that queued behind the held permit receives the
  /// direct FIFO grant through the scheduler machine before the error escapes.
  func testScopedTryPermitThrowingBodyPublishesQueuedGrant() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(initial: 1, maximum: 2))
    var machine = SemaphoreMachine()

    do {
      let result: BlockingScopedSemaphoreTryPermitResult<Int> =
        try fixture.semaphore.withTryPermitBlocking(machine: &machine) { () -> Int in
          guard case .queued = fixture.semaphore.wait(thread: 2, context: 202) else {
            return -1
          }
          throw ScopedPermitFailure()
        }
      _ = consume result
      XCTFail("throwing scoped try permit body returned normally")
    } catch {
      XCTAssertTrue(error is ScopedPermitFailure)
    }

    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertEqual(machine.wakes[0].thread, 2)
    XCTAssertEqual(machine.wakes[0].context, 202)
    XCTAssertEqual(fixture.semaphore.queuedCount(), 0)
    XCTAssertEqual(fixture.semaphore.permitCount(), 0)
  }

  /// Interrupt-safe try scoping masks exactly the empty/free count test and
  /// the deferred publication gate. The body is outside both intervals and
  /// no parking edge exists.
  func testScopedTryPermitInterruptFormMasksPrimitiveEdgesOnly() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(initial: 1, maximum: 2))
    var machine = SemaphoreMachine()
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 71
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let result: BlockingScopedSemaphoreTryPermitResult<Int> =
      fixture.semaphore.withTryPermitBlockingInterrupts(
        machine: &machine, mask: mask, restore: restore
      ) {
        XCTAssertEqual(events, ["mask", "restore:71"])
        return 8
      }
    guard case .completed(let value) = consume result else {
      return XCTFail("interrupt-safe scoped try permit acquisition did not complete")
    }
    XCTAssertEqual(value, 8)
    XCTAssertEqual(events, [
      "mask", "restore:71",
      "mask", "restore:71",
    ])
    XCTAssertEqual(fixture.semaphore.permitCount(), 1)
  }

  /// Scoped permit consumption is the semaphore's producer/consumer shape:
  /// exact acquisition runs the body once and is not republished. A throwing
  /// consumer cannot inflate the producer's count with compensation.
  func testScopedSemaphoreWaitConsumesPermitAndNeverRepublishesOnThrow() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(initial: 1, maximum: 2))
    var machine = SemaphoreMachine()

    let result: BlockingScopedSemaphoreWaitResult<Int> =
      fixture.semaphore.withWaitBlocking(thread: 1, context: 101, machine: &machine) {
        XCTAssertEqual(fixture.semaphore.permitCount(), 0)
        return 41
      }
    guard case .acquired(let value) = consume result else {
      return XCTFail("uncontended scoped semaphore consumption did not acquire")
    }
    XCTAssertEqual(value, 41)
    XCTAssertTrue(machine.waitParks.isEmpty)
    XCTAssertEqual(fixture.semaphore.permitCount(), 0)

    XCTAssertEqual(fixture.semaphore.signal(), .signaled(grants: 0, freePermits: 1))
    var bodyRuns = 0
    do {
      let throwing: BlockingScopedSemaphoreWaitResult<Int> =
        try fixture.semaphore.withWaitBlocking(thread: 1, context: 101, machine: &machine) { () -> Int in
          bodyRuns += 1
          throw ScopedPermitFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped semaphore consumption returned normally")
    } catch {
      XCTAssertTrue(error is ScopedPermitFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(fixture.semaphore.permitCount(), 0)
    XCTAssertFalse(fixture.semaphore.tryWait())
  }

  /// Consumption refusal is exact admission evidence and runs no body:
  /// timeout retracts the queued ticket without consuming a permit, while
  /// invalid input never reaches the count gate.
  func testScopedSemaphoreWaitRefusalsRunNoBodyAndConsumeNothing() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(capacity: 1, initial: 0, maximum: 2))
    var machine = SemaphoreMachine()
    machine.waitEnds = [.timeout]
    var bodyRuns = 0

    let timedOut: BlockingScopedSemaphoreWaitResult<Int> =
      fixture.semaphore.withWaitBlocking(
        thread: 1, context: 10, deadline: 12, machine: &machine
      ) {
        bodyRuns += 1
        return 1
      }
    guard case .timeout = consume timedOut else {
      return XCTFail("scoped semaphore consumption did not preserve timeout evidence")
    }

    let invalid: BlockingScopedSemaphoreWaitResult<Int> =
      fixture.semaphore.withWaitBlocking(thread: 0, context: 10, machine: &machine) {
        bodyRuns += 1
        return 1
      }
    guard case .invalid = consume invalid else {
      return XCTFail("thread zero was not refused")
    }
    XCTAssertEqual(machine.waitParks.count, 1)
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(fixture.semaphore.queuedCount(), 0)
    XCTAssertEqual(fixture.semaphore.permitCount(), 0)
  }

  /// Grant-before-timeout linearization is positive consumption evidence:
  /// the body runs once, but the grant remains consumed because reinserting
  /// it would manufacture supply the producer never published.
  func testScopedSemaphoreWaitGrantBeforeTimeoutConsumesExactlyOnce() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(capacity: 2, initial: 0, maximum: 2))
    var machine = SemaphoreMachine()
    machine.onParkWait = { machine, _ in
      XCTAssertEqual(
        fixture.semaphore.signal { wake in machine.wakeWait(wake) },
        .signaled(grants: 1, freePermits: 0))
      return .timeout
    }

    var bodyRuns = 0
    let result: BlockingScopedSemaphoreWaitResult<Int> =
      fixture.semaphore.withWaitBlocking(
        thread: 1, context: 10, deadline: 12, machine: &machine
      ) {
        bodyRuns += 1
        return 7
      }
    guard case .acquired(let value) = consume result else {
      return XCTFail("grant-before-timeout consumption did not acquire")
    }
    XCTAssertEqual(value, 7)
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertEqual(machine.wakes[0].thread, 1)
    XCTAssertEqual(fixture.semaphore.permitCount(), 0)
    XCTAssertEqual(fixture.semaphore.queuedCount(), 0)
  }

  /// The interrupt-safe consumption form masks only the primitive admission
  /// or cancellation gate. There is no second masked publication edge because
  /// consumption deliberately does not republish the acquired unit.
  func testScopedSemaphoreWaitInterruptFormMasksPrimitiveEdgesOnly() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(initial: 1, maximum: 2))
    var machine = SemaphoreMachine()
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 73
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let result: BlockingScopedSemaphoreWaitResult<Int> =
      fixture.semaphore.withWaitBlockingInterrupts(
        thread: 1, context: 10, machine: &machine,
        mask: mask, restore: restore
      ) {
        XCTAssertEqual(events, ["mask", "restore:73"])
        return 8
      }
    guard case .acquired(let value) = consume result else {
      return XCTFail("interrupt-safe scoped semaphore consumption did not acquire")
    }
    XCTAssertEqual(value, 8)
    XCTAssertEqual(events, ["mask", "restore:73"])
    XCTAssertEqual(fixture.semaphore.permitCount(), 0)
  }

  /// Nonblocking consumption binds the exact empty/free edge to the consuming
  /// body: a free permit is consumed before the body, while empty evidence
  /// runs no body and manufactures no waiter or count mutation.
  func testScopedTryWaitConsumesImmediatelyAndEmptyRunsNoBody() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(initial: 1, maximum: 2))

    let result: KernelSemaphoreScopedTryWaitResult<Int> = fixture.semaphore.withTryWait {
      XCTAssertEqual(fixture.semaphore.permitCount(), 0)
      return 51
    }
    guard case .acquired(let value) = consume result else {
      return XCTFail("immediate scoped semaphore consumption did not acquire")
    }
    XCTAssertEqual(value, 51)
    XCTAssertEqual(fixture.semaphore.permitCount(), 0)

    var bodyRuns = 0
    let empty: KernelSemaphoreScopedTryWaitResult<Int> = fixture.semaphore.withTryWait {
      bodyRuns += 1
      return 0
    }
    guard case .unavailable = consume empty else {
      return XCTFail("empty scoped semaphore consumption was not exact refusal")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(fixture.semaphore.permitCount(), 0)
    XCTAssertEqual(fixture.semaphore.queuedCount(), 0)
  }

  /// A throwing nonblocking consumer cannot compensate-publish its permit:
  /// the unit was consumed exactly once before the body and republication
  /// would inflate producer-owned supply.
  func testScopedTryWaitThrowingBodyDoesNotRepublishPermit() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(initial: 1, maximum: 2))
    var bodyRuns = 0

    do {
      let throwing: KernelSemaphoreScopedTryWaitResult<Int> = try fixture.semaphore.withTryWait { () -> Int in
        bodyRuns += 1
        throw ScopedPermitFailure()
      }
      _ = consume throwing
      XCTFail("throwing scoped nonblocking semaphore consumption returned normally")
    } catch {
      XCTAssertTrue(error is ScopedPermitFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(fixture.semaphore.permitCount(), 0)
    XCTAssertFalse(fixture.semaphore.tryWait())
  }

  /// The interrupt-safe nonblocking consumption scope restores the exact
  /// token after its one count-gate edge and before the arbitrary body.
  func testScopedTryWaitInterruptsRestoresBeforeBody() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(initial: 1, maximum: 2))
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 79
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let result: KernelSemaphoreScopedTryWaitResult<Int> =
      fixture.semaphore.withTryWaitInterrupts(mask: mask, restore: restore) {
        XCTAssertEqual(events, ["mask", "restore:79"])
        return 9
      }
    guard case .acquired(let value) = consume result else {
      return XCTFail("interrupt-safe scoped semaphore consumption did not acquire")
    }
    XCTAssertEqual(value, 9)
    XCTAssertEqual(events, ["mask", "restore:79"])
    XCTAssertEqual(fixture.semaphore.permitCount(), 0)
  }

  /// Nonblocking consumption has no parking, cancellation or compensation
  /// edge. This turnover measures publication followed by scoped immediate
  /// consumption at fixed storage scale.
  func testScopedTryWaitTurnoverBenchmarkAtFixedScale() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(capacity: 64, initial: 0, maximum: 64))

    measure {
      for _ in 0..<4_000 {
        XCTAssertEqual(fixture.semaphore.signal(), .signaled(grants: 0, freePermits: 1))
        let result: KernelSemaphoreScopedTryWaitResult<Int> = fixture.semaphore.withTryWait { 0 }
        guard case .acquired = consume result else {
          XCTFail("scoped nonblocking semaphore consumption turnover did not acquire")
          return
        }
      }
    }
  }

  /// Consumption composition is one exact wait plus the caller body, never a
  /// hidden retry or compensate-publish loop. This fixed turnover measures
  /// publication followed by scoped consumption at fixed storage scale.
  func testScopedSemaphoreWaitTurnoverBenchmarkAtFixedScale() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(capacity: 64, initial: 0, maximum: 64))
    var machine = SemaphoreMachine()

    measure {
      for _ in 0..<4_000 {
        XCTAssertEqual(fixture.semaphore.signal(), .signaled(grants: 0, freePermits: 1))
        let result: BlockingScopedSemaphoreWaitResult<Int> =
          fixture.semaphore.withWaitBlocking(thread: 1, context: 10, machine: &machine) { 0 }
        guard case .acquired = consume result else {
          XCTFail("scoped semaphore consumption turnover did not acquire")
          return
        }
      }
    }
  }

  /// A scoped permit publication pairs the body result with exact batch
  /// evidence on normal return. The body runs before publication, direct
  /// FIFO grants reach the scheduler machine inside the publication edge,
  /// and only the unclaimed remainder becomes free storage.
  func testScopedSignalReturnsEvidenceAndDirectFifoGrants() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(capacity: 4, initial: 0, maximum: 4))
    var machine = SemaphoreMachine()
    for thread in UInt64(1)...UInt64(2) {
      guard case .queued = fixture.semaphore.wait(thread: thread, context: 100 + thread) else {
        return XCTFail("waiter \(thread) did not queue")
      }
    }

    // The machine is a class: a second reference is the same object without
    // overlapping the inout access the publication edge uses.
    let machineRead = machine
    let result: BlockingScopedSemaphoreSignalResult<Int> =
      fixture.semaphore.withSignalBlocking(count: 3, machine: &machine) {
        XCTAssertEqual(fixture.semaphore.permitCount(), 0)
        XCTAssertTrue(machineRead.wakes.isEmpty)
        return 17
      }
    guard case .signaled(let value, grants: let grants, freePermits: let freePermits) = consume result
    else {
      return XCTFail("scoped semaphore signal did not preserve publication evidence")
    }
    XCTAssertEqual(value, 17)
    XCTAssertEqual(grants, 2)
    XCTAssertEqual(freePermits, 1)
    XCTAssertEqual(machine.wakes.map(\.thread), [1, 2])
    XCTAssertEqual(machine.wakes.map(\.context), [101, 102])
    XCTAssertEqual(fixture.semaphore.permitCount(), 1)
    XCTAssertEqual(fixture.semaphore.queuedCount(), 0)
  }

  /// A throwing scoped producer still publishes its complete batch before
  /// the error escapes; a later scope observes the published free permits
  /// rather than any hidden compensation.
  func testScopedSignalPublishesAcrossThrow() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(capacity: 2, initial: 0, maximum: 4))
    var machine = SemaphoreMachine()

    var bodyRuns = 0
    do {
      let throwing: BlockingScopedSemaphoreSignalResult<Int> =
        try fixture.semaphore.withSignalBlocking(count: 2, machine: &machine) { () -> Int in
          bodyRuns += 1
          throw ScopedPermitFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped semaphore signal returned normally")
    } catch {
      XCTAssertTrue(error is ScopedPermitFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(fixture.semaphore.permitCount(), 2)
    XCTAssertTrue(machine.wakes.isEmpty)
  }

  /// Capacity refusal carries the body result because the work happened even
  /// though the complete batch was refused without mutation; a zero count is
  /// upfront invalid input that runs no body.
  func testScopedSignalAtMaximumCarriesBodyAndZeroCountRunsNoBody() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(capacity: 2, initial: 3, maximum: 4))
    var machine = SemaphoreMachine()

    let overflow: BlockingScopedSemaphoreSignalResult<Int> =
      fixture.semaphore.withSignalBlocking(count: 2, machine: &machine) { 9 }
    guard case .atMaximum(let value) = consume overflow else {
      return XCTFail("over-capacity scoped signal did not carry its body result")
    }
    XCTAssertEqual(value, 9)
    // Nothing was granted or published: the batch validation is atomic.
    XCTAssertEqual(fixture.semaphore.permitCount(), 3)
    XCTAssertTrue(machine.wakes.isEmpty)

    var bodyRuns = 0
    let invalid: BlockingScopedSemaphoreSignalResult<Int> =
      fixture.semaphore.withSignalBlocking(count: 0, machine: &machine) {
        bodyRuns += 1
        return 1
      }
    guard case .invalid = consume invalid else {
      return XCTFail("zero-count scoped signal was not refused")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(fixture.semaphore.permitCount(), 3)
  }

  /// The interrupt-safe scoped signal keeps the body outside the architecture
  /// mask and uses one mask/restore pair for the complete state-gate
  /// publication edge, including direct FIFO transfer forwarding.
  func testScopedSignalInterruptsMasksStateGateOnly() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(capacity: 2, initial: 0, maximum: 4))
    var machine = SemaphoreMachine()
    guard case .queued = fixture.semaphore.wait(thread: 1, context: 101) else {
      return XCTFail("waiter did not queue")
    }
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 41
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let result: BlockingScopedSemaphoreSignalResult<Int> =
      fixture.semaphore.withSignalBlockingInterrupts(
        count: 1, machine: &machine, mask: mask, restore: restore
      ) {
        XCTAssertTrue(events.isEmpty)
        return 6
      }
    guard case .signaled(let value, grants: 1, freePermits: 0) = consume result else {
      return XCTFail("masked scoped semaphore signal did not preserve grant evidence")
    }
    XCTAssertEqual(value, 6)
    XCTAssertEqual(events, ["mask", "restore:41"])
    XCTAssertEqual(machine.wakes.map(\.thread), [1])
    XCTAssertEqual(fixture.semaphore.queuedCount(), 0)
  }
}
