import Dispatch
import Foundation
import TarwinSync
import TarwinSyncAdvanced
import TarwinSyncHosted
import XCTest

private final class OwnerResultBox<Value>: @unchecked Sendable {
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

private final class OwnerAsyncResult<Value>: @unchecked Sendable {
  let box = OwnerResultBox<Value>()
  let done = DispatchSemaphore(value: 0)
}

private func runOwnerAsync<Value: Sendable>(
  _ body: @escaping @Sendable () -> Value
) -> OwnerAsyncResult<Value> {
  let result = OwnerAsyncResult<Value>()
  DispatchQueue.global().async {
    result.box.store(body())
    result.done.signal()
  }
  return result
}

private func waitForOwnerCondition(
  _ condition: () -> Bool,
  nanoseconds: UInt64 = 1_000_000_000
) -> Bool {
  let end = HostedBlockingMachine.monotonicNow() + nanoseconds
  while HostedBlockingMachine.monotonicNow() < end {
    if condition() { return true }
    Thread.sleep(forTimeInterval: 0.0001)
  }
  return condition()
}

private func finishOwner<Value>(
  _ result: OwnerAsyncResult<Value>,
  file: StaticString = #filePath,
  line: UInt = #line
) -> Value? {
  guard result.done.wait(timeout: .now() + 2) == .success else {
    XCTFail("host thread did not finish", file: file, line: line)
    return nil
  }
  return result.box.load()
}

final class HostedPrimitiveOwnerTests: XCTestCase {
  /// Construction is the storage-admission boundary: exact positive fixed
  /// storage succeeds for every owner, while zero, undersized or semantically
  /// invalid shapes are refused before any primitive can adopt bad storage.
  func testOwnerConstructionAdmitsStorageAndRejectsInvalidShapes() throws {
    XCTAssertNil(HostedMutex(capacity: 0))
    XCTAssertNotNil(HostedMutex(capacity: 1))
    XCTAssertNil(HostedRwLock(capacity: 0))
    XCTAssertNotNil(HostedRwLock(capacity: 1))
    XCTAssertNil(HostedWaitQueue(capacity: 0))
    XCTAssertNotNil(HostedWaitQueue(capacity: 1))
    XCTAssertNil(HostedCompletion(capacity: 0))
    XCTAssertNotNil(HostedCompletion(capacity: 1))
    XCTAssertNil(HostedEdgeWaitQueue(capacity: 0))
    XCTAssertNotNil(HostedEdgeWaitQueue(capacity: 1))
    XCTAssertNil(HostedThreadParker(capacity: 0))
    XCTAssertNotNil(HostedThreadParker(capacity: 1))
    XCTAssertNil(HostedOnce(capacity: 0))
    XCTAssertNotNil(HostedOnce(capacity: 1))
    XCTAssertNil(HostedCondition(capacity: 0))
    XCTAssertNotNil(HostedCondition(capacity: 1))
    XCTAssertNil(HostedLatch(count: 0))
    XCTAssertNotNil(HostedLatch(count: 1))
    XCTAssertNil(HostedSemaphore(maximumPermits: 0))
    XCTAssertNil(HostedSemaphore(initialPermits: 2, maximumPermits: 1))
    XCTAssertNotNil(HostedSemaphore(initialPermits: 1, maximumPermits: 2))
    XCTAssertNil(HostedBarrier(parties: 0))
    XCTAssertNil(HostedBarrier(parties: 3, capacity: 1))
    XCTAssertNotNil(HostedBarrier(parties: 3))
    XCTAssertNil(HostedEvent(capacity: 0, mode: .manualReset))
    XCTAssertNotNil(HostedEvent(capacity: 1, mode: .manualReset))
    XCTAssertNil(HostedPhaser(partyCapacity: 0))
    XCTAssertNil(HostedPhaser(partyCapacity: 3, capacity: 1))
    XCTAssertNotNil(HostedPhaser(partyCapacity: 3))
    XCTAssertNil(HostedWorkGroup(maximumActive: 0))
    XCTAssertNil(HostedWorkGroup(initialActive: 2, maximumActive: 1))
    XCTAssertNotNil(HostedWorkGroup(initialActive: 1, maximumActive: 2))
    XCTAssertNil(HostedBoundedWordQueue(capacity: 0))
    XCTAssertNil(HostedBoundedWordQueue(capacity: 1, waiterCapacity: 0))
    XCTAssertNotNil(HostedBoundedWordQueue(capacity: 1, waiterCapacity: 1))
    XCTAssertNil(HostedAddressQueue(bucketCount: 0))
    XCTAssertNil(HostedAddressQueue(sleeperCount: 0))
    XCTAssertNil(HostedAddressQueue(pageBytes: 8192))
    XCTAssertNotNil(HostedAddressQueue(bucketCount: 1, sleeperCount: 1, pageBytes: 4096))
    XCTAssertNotNil(HostedAddressQueue(bucketCount: 1, sleeperCount: 1, pageBytes: 16_384))
    XCTAssertNil(HostedMcsSpinLock(capacity: 0))
    XCTAssertNotNil(HostedMcsSpinLock(capacity: 1))
    XCTAssertNil(HostedSpscWordRing(capacity: 1))
    XCTAssertNil(HostedSpscWordRing(capacity: 3))
    XCTAssertNotNil(HostedSpscWordRing(capacity: 2))
    XCTAssertNil(HostedMpscWordRing(capacity: 1))
    XCTAssertNil(HostedMpscWordRing(capacity: 6))
    XCTAssertNotNil(HostedMpscWordRing(capacity: 4))
    XCTAssertNil(HostedMpmcWordRing(capacity: 1))
    XCTAssertNil(HostedMpmcWordRing(capacity: 6))
    XCTAssertNotNil(HostedMpmcWordRing(capacity: 4))
  }

  /// One-party barriers and one-registration phasers semantically need no
  /// waiter, but the pinned slab representation still needs one initialized
  /// queue cell. The owner exposes the allocated storage shape honestly while
  /// the primitive completes immediately.
  func testDegenerateRendezvousShapesAllocateOneCellAndCompleteImmediately() throws {
    let barrierOwner = try XCTUnwrap(HostedBarrier(parties: 1))
    XCTAssertEqual(barrierOwner.capacity, 1)
    XCTAssertEqual(
      barrierOwner.barrier.arrive(thread: 1, context: 1),
      .completed(generation: 0, releases: 0))
    XCTAssertEqual(barrierOwner.barrier.snapshot().generation, 1)

    let phaserOwner = try XCTUnwrap(HostedPhaser(partyCapacity: 1))
    XCTAssertEqual(phaserOwner.capacity, 1)
    guard case .registered(let registration) = phaserOwner.phaser.register() else {
      return XCTFail("single-party phaser registration failed")
    }
    XCTAssertEqual(
      phaserOwner.phaser.arrive(registration, thread: 1, context: 1),
      .completed(generation: 0, releases: 0))
    XCTAssertEqual(phaserOwner.phaser.snapshot().generation, 1)
  }

  /// The semaphore owner supplies storage to the complete scheduler
  /// composition: a real parked host thread receives the direct FIFO grant
  /// rather than an unclaimed free permit.
  func testHostedSemaphoreOwnerDirectGrantReachesParkedThread() throws {
    let owner = try XCTUnwrap(HostedSemaphore(initialPermits: 0, maximumPermits: 2))
    let machine = HostedBlockingMachine()
    let waiter = runOwnerAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(11))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return owner.semaphore.waitBlocking(thread: 11, context: 111, machine: &machine)
    }

    XCTAssertTrue(waitForOwnerCondition { machine.isParked(thread: 11) })
    var mainMachine = machine
    XCTAssertEqual(
      owner.semaphore.signalBlocking(machine: &mainMachine),
      .signaled(grants: 1, freePermits: 0))
    XCTAssertEqual(finishOwner(waiter), .acquired)
    XCTAssertEqual(owner.semaphore.permitCount(), 0)
  }

  /// A barrier owned by the hosted storage object releases a parked host
  /// participant exactly when its final arrival completes the generation.
  func testHostedBarrierOwnerReleasesParkedParticipant() throws {
    let owner = try XCTUnwrap(HostedBarrier(parties: 2))
    let machine = HostedBlockingMachine()
    let waiter = runOwnerAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(12))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return owner.barrier.arriveBlocking(thread: 12, context: 121, machine: &machine)
    }

    XCTAssertTrue(waitForOwnerCondition { machine.isParked(thread: 12) })
    var mainMachine = machine
    XCTAssertEqual(
      owner.barrier.arriveBlocking(thread: 1, context: 101, machine: &mainMachine),
      .released)
    XCTAssertEqual(finishOwner(waiter), .released)
    let snapshot = owner.barrier.snapshot()
    XCTAssertEqual(snapshot.generation, 1)
    XCTAssertEqual(snapshot.arrived, 0)
  }

  /// Event storage ownership preserves exact auto-reset consumption: the
  /// initially latched token is consumed without parking and is not additive.
  func testHostedEventOwnerConsumesAutoResetTokenExactly() throws {
    let owner = try XCTUnwrap(
      HostedEvent(mode: .autoReset, initiallySignaled: true))
    var machine = HostedBlockingMachine()
    XCTAssertEqual(
      owner.event.waitBlocking(thread: 1, context: 101, machine: &machine), .signaled)
    XCTAssertFalse(owner.event.isSignaled())
    XCTAssertEqual(owner.event.set(), .set(grants: 0, latched: true))
    XCTAssertEqual(owner.event.set(), .alreadySignaled)
    XCTAssertTrue(owner.event.isSignaled())
  }

  /// The phaser owner's registration records and wait storage compose one
  /// generation: an earlier real host participant parks and the final arrival
  /// releases it through the exact primitive edge.
  func testHostedPhaserOwnerCompletesGenerationThroughHostedParking() throws {
    let owner = try XCTUnwrap(HostedPhaser(partyCapacity: 2))
    let machine = HostedBlockingMachine()
    guard case .registered(let first) = owner.phaser.register(),
      case .registered(let second) = owner.phaser.register()
    else {
      return XCTFail("phaser registrations were not admitted")
    }

    let waiter = runOwnerAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(13))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return owner.phaser.arriveBlocking(first, thread: 13, context: 131, machine: &machine)
    }
    XCTAssertTrue(waitForOwnerCondition { machine.isParked(thread: 13) })
    var mainMachine = machine
    XCTAssertEqual(
      owner.phaser.arriveBlocking(second, thread: 1, context: 101, machine: &mainMachine),
      .released)
    XCTAssertEqual(finishOwner(waiter), .released)
    XCTAssertEqual(owner.phaser.snapshot().generation, 1)
  }

  /// Work-group ownership keeps count mutation and drain release in one
  /// primitive edge: the final completion wakes the real parked host waiter.
  func testHostedWorkGroupOwnerDrainReleasesParkedWaiter() throws {
    let owner = try XCTUnwrap(
      HostedWorkGroup(initialActive: 2, maximumActive: 4))
    let machine = HostedBlockingMachine()
    let waiter = runOwnerAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(14))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return owner.group.waitBlocking(thread: 14, context: 141, machine: &machine)
    }

    XCTAssertTrue(waitForOwnerCondition { machine.isParked(thread: 14) })
    var mainMachine = machine
    XCTAssertEqual(
      owner.group.doneBlocking(count: 1, machine: &mainMachine), .active(remaining: 1))
    XCTAssertEqual(
      owner.group.doneBlocking(count: 1, machine: &mainMachine), .inactive(releases: 1))
    XCTAssertEqual(finishOwner(waiter), .inactive)
    XCTAssertEqual(owner.group.snapshot().active, 0)
  }

  /// The bounded queue owner keeps payload, retention, publication bytes and
  /// both edge queues alive for one direct transfer to a real consumer.
  func testHostedBoundedWordQueueOwnerDirectlyTransfersWord() throws {
    let owner = try XCTUnwrap(HostedBoundedWordQueue(capacity: 2, waiterCapacity: 2))
    let machine = HostedBlockingMachine()
    let consumer = runOwnerAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(15))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return owner.queue.dequeueBlocking(thread: 15, context: 151, machine: &machine)
    }

    XCTAssertTrue(waitForOwnerCondition { machine.isParked(thread: 15) })
    var mainMachine = machine
    XCTAssertEqual(owner.queue.tryEnqueueBlocking(61, machine: &mainMachine), .transferred)
    XCTAssertEqual(finishOwner(consumer), .value(61))
    XCTAssertEqual(owner.queue.snapshot().occupancy, 0)
  }

  /// Address-table identity belongs to the owner's pinned bucket storage.
  /// A ticket issued by that table is recognized exactly, cancellation is
  /// exactly-once, and a second finish of the same ticket is stale evidence.
  func testHostedAddressQueueOwnerPinsTicketIdentityAndExactlyOnceFinish() throws {
    let owner = try XCTUnwrap(HostedAddressQueue(bucketCount: 2, sleeperCount: 2))
    let key = WaitAddress(frame: 71, offset: 0)
    var changes: [AddressChange] = []
    let armed = owner.queue.pointee.arm(
      slot: 0, key: key, width: 4, expected: 0x20,
      deadline: .max, load: { 0x20 }, now: { 0 },
      change: { changes.append($0) })
    guard case .blocked(let ticket) = armed else {
      return XCTFail("address wait was not admitted")
    }
    XCTAssertTrue(owner.queue.pointee.issued(ticket))
    XCTAssertEqual(changes, [.block(ticket, key: key, owner: 0)])
    XCTAssertTrue(owner.queue.pointee.finish(ticket, reason: .cancelled) { change in
      changes.append(change)
    })
    XCTAssertFalse(owner.queue.pointee.finish(ticket, reason: .cancelled) { _ in })
    XCTAssertEqual(changes.last, .ready(ticket, from: key, owner: 0, reason: .cancelled))
  }

  /// The mutex owner supplies storage to the complete hosted blocking
  /// composition: handoff published before the waiter's park remains exact
  /// early evidence and the host thread resumes owning the lock.
  func testHostedMutexOwnerComposesRealBlockingHandoff() throws {
    let owner = try XCTUnwrap(HostedMutex(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertEqual(
      owner.mutex.lock(thread: 1, context: 101, precedence: 1, ownerRunning: false),
      .acquired)

    let waiter = runOwnerAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(16))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      let end = owner.mutex.lockBlocking(
        thread: 16, context: 161, precedence: 8,
        ownerRunning: false, machine: &machine)
      if end == .acquired { _ = owner.mutex.unlock(thread: 16) }
      return end
    }

    XCTAssertTrue(waitForOwnerCondition { machine.isParked(thread: 16) })
    var mainMachine = machine
    guard case .handedOff = owner.mutex.unlockBlocking(thread: 1, machine: &mainMachine)
    else {
      return XCTFail("mutex release did not transfer ownership")
    }
    XCTAssertEqual(finishOwner(waiter), .acquired)
    XCTAssertEqual(machine.parkedThreadCount, 0)
  }
}
