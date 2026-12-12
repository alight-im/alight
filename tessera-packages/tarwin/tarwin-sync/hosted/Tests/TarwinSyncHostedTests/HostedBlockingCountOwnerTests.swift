import Dispatch
import Foundation
import TarwinSync
import TarwinSyncAdvanced
import TarwinSyncHosted
import XCTest

private struct CountOwnerScopedFailure: Error {}

private final class CountOwnerResultBox<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Value?

  func store(_ value: Value) {
    lock.lock()
    stored = value
    lock.unlock()
  }

  func load() -> Value? {
    lock.lock()
    defer { lock.unlock() }
    return stored
  }
}

private final class CountOwnerAsync<Value>: @unchecked Sendable {
  let box = CountOwnerResultBox<Value>()
  let done = DispatchSemaphore(value: 0)
}

private func runCountOwnerAsync<Value: Sendable>(
  _ body: @escaping @Sendable () -> Value
) -> CountOwnerAsync<Value> {
  let result = CountOwnerAsync<Value>()
  DispatchQueue.global().async {
    result.box.store(body())
    result.done.signal()
  }
  return result
}

private func waitForCountOwner(_ condition: () -> Bool, nanoseconds: UInt64 = 1_000_000_000) -> Bool {
  let end = HostedBlockingMachine.monotonicNow() + nanoseconds
  while HostedBlockingMachine.monotonicNow() < end {
    if condition() { return true }
    Thread.sleep(forTimeInterval: 0.0001)
  }
  return condition()
}

private func finishCountOwner<Value>(_ result: CountOwnerAsync<Value>) -> Value? {
  guard result.done.wait(timeout: .now() + 2) == .success else {
    XCTFail("host thread did not finish")
    return nil
  }
  return result.box.load()
}

final class HostedBlockingCountOwnerTests: XCTestCase {
  /// Every current-thread form answers nil before touching primitive state
  /// when the calling host thread owns no machine binding. Direct primitive
  /// use of the same objects remains possible unchanged.
  func testUnboundFormsDoNotMutate() throws {
    let machine = HostedBlockingMachine()

    let semaphore = try XCTUnwrap(HostedSemaphore(capacity: 2, maximumPermits: 4))
    XCTAssertNil(semaphore.waitCurrentThreadBlocking(context: 1, machine: machine))
    XCTAssertEqual(semaphore.semaphore.permitCount(), 0)
    XCTAssertEqual(semaphore.semaphore.queuedCount(), 0)

    let latch = try XCTUnwrap(HostedLatch(capacity: 2, count: 1))
    XCTAssertNil(latch.waitCurrentThreadBlocking(context: 1, machine: machine))
    var unboundLatchBodyRuns = 0
    let unboundLatch: HostedBlockingScopedLatchWaitResult<Int> =
      latch.withWaitCurrentThreadBlocking(context: 1, machine: machine) {
        unboundLatchBodyRuns += 1
        return 1
      }
    guard case .unbound = consume unboundLatch else {
      return XCTFail("unbound scoped latch wait did not answer unbound")
    }
    XCTAssertEqual(unboundLatchBodyRuns, 0)
    XCTAssertEqual(latch.latch.snapshot().queued, 0)
    XCTAssertEqual(latch.latch.snapshot().remaining, 1)

    let event = try XCTUnwrap(HostedEvent(capacity: 2, mode: .autoReset))
    XCTAssertNil(event.waitCurrentThreadBlocking(context: 1, machine: machine))
    var unboundEventBodyRuns = 0
    let unboundEvent: HostedBlockingScopedEventWaitResult<Int> =
      event.withWaitCurrentThreadBlocking(context: 1, machine: machine) {
        unboundEventBodyRuns += 1
        return 1
      }
    guard case .unbound = consume unboundEvent else {
      return XCTFail("unbound scoped event wait did not answer unbound")
    }
    XCTAssertEqual(unboundEventBodyRuns, 0)
    XCTAssertEqual(event.event.queuedCount(), 0)

    let barrier = try XCTUnwrap(HostedBarrier(parties: 2))
    XCTAssertNil(barrier.arriveCurrentThreadBlocking(context: 1, machine: machine))
    XCTAssertEqual(barrier.barrier.snapshot().arrived, 0)

    var scopedBodyRuns = 0
    let scoped: HostedBlockingScopedBarrierArrivalResult<Int> =
      barrier.withArrivalCurrentThreadBlocking(context: 1, machine: machine) {
        scopedBodyRuns += 1
        return 1
      }
    guard case .unbound = consume scoped else {
      return XCTFail("unbound scoped barrier arrival was not refused")
    }
    XCTAssertEqual(scopedBodyRuns, 0)
    XCTAssertEqual(barrier.barrier.snapshot().arrived, 0)
  }

  /// A semaphore wait through the bound form parks on the exact bound
  /// identity, and a signal transfers the permit directly to that waiter:
  /// the resumption is the acquisition with no free-permit detour.
  func testSemaphoreBoundWaitAndSignal() throws {
    let semaphore = try XCTUnwrap(HostedSemaphore(capacity: 2, maximumPermits: 4))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let waiter = runCountOwnerAsync {
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return semaphore.waitCurrentThreadBlocking(context: 21, machine: machine)
    }

    XCTAssertTrue(waitForCountOwner { machine.isParked(thread: 2) })
    var boundary = machine
    XCTAssertEqual(
      semaphore.semaphore.signalBlocking(machine: &boundary),
      .signaled(grants: 1, freePermits: 0))
    XCTAssertEqual(finishCountOwner(waiter), .acquired)

    // The permit was consumed by the transfer: a fresh bound wait with no
    // further signal times out rather than acquiring.
    let end = semaphore.waitCurrentThreadBlocking(
      context: 11,
      deadline: HostedBlockingMachine.monotonicNow() + 20_000_000,
      machine: machine)
    XCTAssertEqual(end, .timeout)
  }

  /// A latch wait through the bound form is released by the opening
  /// count-down, and the permanently open latch completes later bound waits
  /// without parking.
  func testLatchBoundWaitAndOpen() throws {
    let latch = try XCTUnwrap(HostedLatch(capacity: 2, count: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let waiter = runCountOwnerAsync {
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return latch.waitCurrentThreadBlocking(context: 21, machine: machine)
    }

    XCTAssertTrue(waitForCountOwner { machine.isParked(thread: 2) })
    var boundary = machine
    XCTAssertEqual(latch.latch.countDownBlocking(machine: &boundary), .counted(remaining: 1))
    XCTAssertTrue(machine.isParked(thread: 2))
    XCTAssertEqual(latch.latch.countDownBlocking(machine: &boundary), .opened(releases: 1))
    XCTAssertEqual(finishCountOwner(waiter), .open)

    XCTAssertEqual(
      latch.waitCurrentThreadBlocking(context: 11, machine: machine), .open)
  }

  /// The bound scoped latch-observation form parks on the exact bound
  /// identity and runs its body only after the real permanent open edge.
  func testLatchBoundScopedObservationRunsAfterOpen() throws {
    let latch = try XCTUnwrap(HostedLatch(capacity: 2, count: 1))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let waiter = runCountOwnerAsync {
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      let result: HostedBlockingScopedLatchWaitResult<Int> =
        latch.withWaitCurrentThreadBlocking(context: 21, machine: machine) {
          XCTAssertEqual(latch.latch.snapshot().remaining, 0)
          return 74
        }
      guard case .open(let value) = consume result else { return -1 }
      return value
    }

    XCTAssertTrue(waitForCountOwner { machine.isParked(thread: 2) })
    var boundary = machine
    XCTAssertEqual(latch.latch.countDownBlocking(machine: &boundary), .opened(releases: 1))
    XCTAssertEqual(finishCountOwner(waiter), 74)
  }

  /// An auto-reset event transfers one signal to exactly the oldest bound
  /// waiter; the second signal consumes no waiter and latches nothing.
  func testEventBoundWaitAndSet() throws {
    let event = try XCTUnwrap(HostedEvent(capacity: 2, mode: .autoReset))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let waiter = runCountOwnerAsync {
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return event.waitCurrentThreadBlocking(context: 21, machine: machine)
    }

    XCTAssertTrue(waitForCountOwner { machine.isParked(thread: 2) })
    var boundary = machine
    guard case .set(let grants, let latched) = event.event.setBlocking(machine: &boundary)
    else {
      return XCTFail("signal did not transfer")
    }
    XCTAssertEqual(grants, 1)
    XCTAssertFalse(latched)
    XCTAssertEqual(finishCountOwner(waiter), .signaled)
  }

  /// The bound scoped event-observation form parks on the exact bound
  /// identity and runs its body only after the real signal-transfer edge.
  func testEventBoundScopedObservationRunsAfterSignal() throws {
    let event = try XCTUnwrap(HostedEvent(capacity: 2, mode: .autoReset))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let waiter = runCountOwnerAsync {
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      let result: HostedBlockingScopedEventWaitResult<Int> =
        event.withWaitCurrentThreadBlocking(context: 21, machine: machine) {
          XCTAssertFalse(event.event.isSignaled())
          return 75
        }
      guard case .signaled(let value) = consume result else { return -1 }
      return value
    }

    XCTAssertTrue(waitForCountOwner { machine.isParked(thread: 2) })
    var boundary = machine
    XCTAssertEqual(
      event.event.setBlocking(machine: &boundary),
      .set(grants: 1, latched: false))
    XCTAssertEqual(finishCountOwner(waiter), 75)
  }

  /// Barrier arrivals through the bound forms park every party but the
  /// completing one, whose arrival releases the whole generation in exact
  /// FIFO order.
  func testBarrierBoundGenerationRelease() throws {
    let barrier = try XCTUnwrap(HostedBarrier(parties: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let waiter = runCountOwnerAsync {
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return barrier.arriveCurrentThreadBlocking(context: 21, machine: machine)
    }

    XCTAssertTrue(waitForCountOwner { machine.isParked(thread: 2) })
    // The completing arrival never parks: the generation releases at this
    // exact edge and both parties answer released.
    XCTAssertEqual(
      barrier.arriveCurrentThreadBlocking(context: 11, machine: machine),
      .released)
    XCTAssertEqual(finishCountOwner(waiter), .released)
  }

  /// Interrupt-safe bound forms pair every mask with its exact restore token
  /// across semaphore admission, including the post-park retraction edge of
  /// a timeout.
  func testBoundInterruptFormsBalanceOnTimeout() throws {
    let semaphore = try XCTUnwrap(HostedSemaphore(capacity: 2, maximumPermits: 4))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    final class MaskLog: @unchecked Sendable {
      private let lock = NSLock()
      private var events: [String] = []
      private var depth: UInt64 = 0

      func mask() -> UInt64 {
        lock.lock()
        depth += 1
        events.append("mask")
        let token = depth
        lock.unlock()
        return token
      }

      func restore(_ token: UInt64) {
        lock.lock()
        events.append("restore")
        depth -= 1
        lock.unlock()
      }

      func snapshot() -> ([String], UInt64) {
        lock.lock()
        defer { lock.unlock() }
        return (events, depth)
      }
    }

    let log = MaskLog()
    let end = semaphore.waitCurrentThreadBlockingInterrupts(
      context: 11,
      deadline: HostedBlockingMachine.monotonicNow() + 20_000_000,
      machine: machine,
      mask: { log.mask() }, restore: { log.restore($0) })
    XCTAssertEqual(end, .timeout)
    let (events, depth) = log.snapshot()
    XCTAssertEqual(depth, 0)
    XCTAssertEqual(
      events.filter { $0 == "mask" }.count,
      events.filter { $0 == "restore" }.count)
    // Admission and retraction are separate masked edges, so at least two
    // pairs must have occurred.
    XCTAssertGreaterThanOrEqual(events.filter { $0 == "mask" }.count, 2)
  }

  /// An unbound scoped permit form answers `.unbound` before touching
  /// primitive state and never runs the body.
  func testScopedPermitUnboundRunsNoBodyAndDoesNotMutate() throws {
    let machine = HostedBlockingMachine()
    let semaphore = try XCTUnwrap(
      HostedSemaphore(capacity: 2, initialPermits: 1, maximumPermits: 2))
    var bodyRuns = 0

    let result: HostedBlockingScopedPermitResult<Int> = semaphore.withPermitCurrentThreadBlocking(
      context: 1, machine: machine
    ) {
      bodyRuns += 1
      return 1
    }
    guard case .unbound = consume result else {
      return XCTFail("unbound scoped permit was not refused")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(semaphore.semaphore.permitCount(), 1)
    XCTAssertEqual(semaphore.semaphore.queuedCount(), 0)
  }

  /// A bound scoped permit runs the body once while the permit count is
  /// consumed and republishes exactly one permit across normal and throwing
  /// return, so the hosted composition never strands acquired counting
  /// state.
  func testScopedPermitBoundSectionRepublishesAcrossThrow() throws {
    let semaphore = try XCTUnwrap(
      HostedSemaphore(capacity: 2, initialPermits: 1, maximumPermits: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let result: HostedBlockingScopedPermitResult<Int> = semaphore.withPermitCurrentThreadBlocking(
      context: 11, machine: machine
    ) {
      XCTAssertEqual(semaphore.semaphore.permitCount(), 0)
      return 31
    }
    guard case .completed(let value) = consume result else {
      return XCTFail("bound scoped permit did not complete")
    }
    XCTAssertEqual(value, 31)
    XCTAssertEqual(semaphore.semaphore.permitCount(), 1)

    var bodyRuns = 0
    do {
      let throwing: HostedBlockingScopedPermitResult<Int> = try semaphore.withPermitCurrentThreadBlocking(
        context: 11, machine: machine
      ) { () -> Int in
        bodyRuns += 1
        throw CountOwnerScopedFailure()
      }
      _ = consume throwing
      XCTFail("throwing scoped permit body returned normally")
    } catch {
      XCTAssertTrue(error is CountOwnerScopedFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(semaphore.semaphore.permitCount(), 1)
  }

  /// The deferred publication of a bound scoped permit is the primitive's
  /// ordinary exact FIFO grant edge: a waiter parked while the body holds
  /// the permit is resumed by direct transfer before the scoped section
  /// returns.
  func testScopedPermitReleaseTransfersToBoundWaiter() throws {
    let semaphore = try XCTUnwrap(
      HostedSemaphore(capacity: 2, initialPermits: 1, maximumPermits: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let waiterBox = CountOwnerResultBox<CountOwnerAsync<BlockingAcquireEnd?>>()
    let result: HostedBlockingScopedPermitResult<Int> = semaphore.withPermitCurrentThreadBlocking(
      context: 11, machine: machine
    ) { () -> Int in
      let waiter = runCountOwnerAsync {
        XCTAssertTrue(machine.bindCurrentThread(2))
        defer { XCTAssertTrue(machine.unbindCurrentThread()) }
        return semaphore.waitCurrentThreadBlocking(context: 21, machine: machine)
      }
      waiterBox.store(waiter)
      XCTAssertTrue(waitForCountOwner { machine.isParked(thread: 2) })
      return 5
    }
    guard case .completed(let value) = consume result else {
      return XCTFail("bound scoped permit did not complete")
    }
    XCTAssertEqual(value, 5)
    // The scoped release already published the direct transfer before the
    // result returned, so the parked waiter resumes as acquired.
    let waiter = try XCTUnwrap(waiterBox.load())
    XCTAssertEqual(finishCountOwner(waiter), .acquired)
    XCTAssertEqual(semaphore.semaphore.permitCount(), 0)
    XCTAssertEqual(semaphore.semaphore.queuedCount(), 0)
  }

  /// An unbound scoped permit-consumption form answers `.unbound` before
  /// touching primitive state and never runs the body. The initial permit
  /// remains published rather than being silently consumed.
  func testScopedSemaphoreWaitUnboundRunsNoBodyAndDoesNotMutate() throws {
    let machine = HostedBlockingMachine()
    let semaphore = try XCTUnwrap(
      HostedSemaphore(capacity: 2, initialPermits: 1, maximumPermits: 2))
    var bodyRuns = 0

    let result: HostedBlockingScopedSemaphoreWaitResult<Int> =
      semaphore.withWaitCurrentThreadBlocking(context: 1, machine: machine) {
        bodyRuns += 1
        return 1
      }
    guard case .unbound = consume result else {
      return XCTFail("unbound scoped semaphore consumption was not refused")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(semaphore.semaphore.permitCount(), 1)
    XCTAssertEqual(semaphore.semaphore.queuedCount(), 0)
  }

  /// A bound scoped consumption uses the current-thread identity once and
  /// consumes the exact permit without republishing it. A throwing body
  /// cannot manufacture compensation supply; a later acquisition sees the
  /// count still empty.
  func testScopedSemaphoreWaitBoundConsumesAcrossThrow() throws {
    let semaphore = try XCTUnwrap(
      HostedSemaphore(capacity: 2, initialPermits: 1, maximumPermits: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let result: HostedBlockingScopedSemaphoreWaitResult<Int> =
      semaphore.withWaitCurrentThreadBlocking(context: 11, machine: machine) {
        XCTAssertEqual(semaphore.semaphore.permitCount(), 0)
        return 41
      }
    guard case .acquired(let value) = consume result else {
      return XCTFail("bound scoped semaphore consumption did not acquire")
    }
    XCTAssertEqual(value, 41)
    XCTAssertEqual(semaphore.semaphore.permitCount(), 0)

    var boundary = machine
    XCTAssertEqual(
      semaphore.semaphore.signalBlocking(machine: &boundary),
      .signaled(grants: 0, freePermits: 1))
    var bodyRuns = 0
    do {
      let throwing: HostedBlockingScopedSemaphoreWaitResult<Int> =
        try semaphore.withWaitCurrentThreadBlocking(context: 11, machine: machine) { () -> Int in
          bodyRuns += 1
          throw CountOwnerScopedFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped semaphore consumption returned normally")
    } catch {
      XCTAssertTrue(error is CountOwnerScopedFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(semaphore.semaphore.permitCount(), 0)

    let timedOut: HostedBlockingScopedSemaphoreWaitResult<Void> =
      semaphore.withWaitCurrentThreadBlocking(
        context: 11,
        deadline: HostedBlockingMachine.monotonicNow() + 10_000_000,
        machine: machine
      ) {}
    guard case .timeout = consume timedOut else {
      return XCTFail("consumed permit was republished or duplicated")
    }
  }

  /// The hosted interrupt-safe consumption form forwards the caller's mask
  /// pair exactly to the primitive admission edge. The body sees interrupts
  /// restored and, because consumption has no republish edge, no second pair
  /// appears after it.
  func testScopedSemaphoreWaitBoundInterruptMaskBalance() throws {
    let semaphore = try XCTUnwrap(
      HostedSemaphore(capacity: 2, initialPermits: 1, maximumPermits: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 61
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let result: HostedBlockingScopedSemaphoreWaitResult<Int> =
      semaphore.withWaitCurrentThreadBlockingInterrupts(
        context: 11, machine: machine,
        mask: mask, restore: restore
      ) {
        XCTAssertEqual(events, ["mask", "restore:61"])
        return 9
      }
    guard case .acquired(let value) = consume result else {
      return XCTFail("bound interrupt-safe scoped semaphore consumption did not acquire")
    }
    XCTAssertEqual(value, 9)
    XCTAssertEqual(events, ["mask", "restore:61"])
    XCTAssertEqual(semaphore.semaphore.permitCount(), 0)
  }

  /// Concurrent scoped permit sections over a one-permit semaphore are
  /// mutual exclusion with exact conservation: because every section
  /// republishes its permit before returning, the protected non-atomic
  /// counter never observes a torn increment and the final count is the
  /// exact iteration total rather than a race-truncated one.
  func testScopedPermitConcurrentSectionsConservePermits() throws {
    let semaphore = try XCTUnwrap(
      HostedSemaphore(capacity: 8, initialPermits: 1, maximumPermits: 1))
    let machine = HostedBlockingMachine()
    let threads = 4
    let iterations = 150
    let counter = CountOwnerResultBox<Int>()
    counter.store(0)
    let group = DispatchGroup()

    for index in 0..<threads {
      group.enter()
      DispatchQueue.global().async {
        XCTAssertTrue(machine.bindCurrentThread(UInt64(index + 1)))
        for _ in 0..<iterations {
          let deadline = HostedBlockingMachine.monotonicNow() + 5_000_000_000
          let section: HostedBlockingScopedPermitResult<Void> = semaphore.withPermitCurrentThreadBlocking(
            context: UInt64(index), deadline: deadline, machine: machine
          ) {
            // A non-atomic read-modify-write inside the section. Any
            // overlapping pair of sections tears this increment.
            let current = counter.load() ?? 0
            counter.store(current + 1)
          }
          guard case .completed = consume section else {
            XCTFail("scoped permit section did not complete")
            break
          }
        }
        XCTAssertTrue(machine.unbindCurrentThread())
        group.leave()
      }
    }

    XCTAssertEqual(group.wait(timeout: .now() + 30), .success)
    XCTAssertEqual(counter.load(), threads * iterations)
    XCTAssertEqual(semaphore.semaphore.permitCount(), 1)
    XCTAssertEqual(semaphore.semaphore.queuedCount(), 0)
  }

  /// A bound scoped barrier arrival runs its body before the party edge and
  /// publishes that arrival across normal or throwing return. In a one-party
  /// barrier both edges complete immediately, proving that the hosted wrapper
  /// supplied the live bound identity without introducing a second one.
  func testScopedBarrierBoundSectionArrivesAcrossThrow() throws {
    let barrier = try XCTUnwrap(HostedBarrier(parties: 1))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let result: HostedBlockingScopedBarrierArrivalResult<Int> =
      barrier.withArrivalCurrentThreadBlocking(context: 11, machine: machine) {
        XCTAssertEqual(barrier.barrier.snapshot().generation, 0)
        return 21
      }
    guard case .released(let value) = consume result else {
      return XCTFail("bound scoped barrier arrival did not complete")
    }
    XCTAssertEqual(value, 21)
    XCTAssertEqual(barrier.barrier.snapshot().generation, 1)

    var bodyRuns = 0
    do {
      let throwing: HostedBlockingScopedBarrierArrivalResult<Int> =
        try barrier.withArrivalCurrentThreadBlocking(context: 12, machine: machine) { () -> Int in
          bodyRuns += 1
          throw CountOwnerScopedFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped barrier body returned normally")
    } catch {
      XCTAssertTrue(error is CountOwnerScopedFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(barrier.barrier.snapshot().generation, 2)
  }

  /// The hosted interrupt-safe scoped barrier form preserves exact mask
  /// balance. The body is outside the mask, while the one-party completion
  /// edge performs one mask/restore pair and never parks.
  func testScopedBarrierBoundInterruptMaskBalance() throws {
    let barrier = try XCTUnwrap(HostedBarrier(parties: 1))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 44
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let result: HostedBlockingScopedBarrierArrivalResult<Int> =
      barrier.withArrivalCurrentThreadBlockingInterrupts(
        context: 11, machine: machine,
        mask: mask, restore: restore
      ) {
        XCTAssertTrue(events.isEmpty)
        return 6
      }
    guard case .released(let value) = consume result else {
      return XCTFail("bound masked scoped barrier arrival did not complete")
    }
    XCTAssertEqual(value, 6)
    XCTAssertEqual(events, ["mask", "restore:44"])
    XCTAssertEqual(barrier.barrier.snapshot().generation, 1)
  }
}
