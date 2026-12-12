import Dispatch
import Foundation
import TarwinSync
import TarwinSyncAdvanced
import TarwinSyncHosted
import XCTest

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
    XCTAssertEqual(latch.latch.snapshot().queued, 0)
    XCTAssertEqual(latch.latch.snapshot().remaining, 1)

    let event = try XCTUnwrap(HostedEvent(capacity: 2, mode: .autoReset))
    XCTAssertNil(event.waitCurrentThreadBlocking(context: 1, machine: machine))
    XCTAssertEqual(event.event.queuedCount(), 0)

    let barrier = try XCTUnwrap(HostedBarrier(parties: 2))
    XCTAssertNil(barrier.arriveCurrentThreadBlocking(context: 1, machine: machine))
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
}
