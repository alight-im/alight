import Dispatch
import Foundation
import XCTest

@testable import TarwinSync
@testable import TarwinSyncAdvanced

/// Fixed-storage fixtures put the noncopyable primitives inside reference
/// objects. That is the same layout a scheduler uses in the kernel: primitive
/// storage is pinned, while the machine may be reached across a dispatch edge.
private final class MutexFixture: @unchecked Sendable {
  let waiters: UnsafeMutableBufferPointer<MutexWaiter>
  let state: UnsafeMutablePointer<MutexQueueState>
  let mutex: KernelMutex

  init?(capacity: Int = 4) {
    let waiters = UnsafeMutableBufferPointer<MutexWaiter>.allocate(capacity: capacity)
    let state = UnsafeMutablePointer<MutexQueueState>.allocate(capacity: 1)
    waiters.initialize(repeating: MutexWaiter())
    state.initialize(to: MutexQueueState())
    guard let mutex = KernelMutex(waiters: waiters, state: state) else {
      waiters.deinitialize()
      waiters.deallocate()
      state.deinitialize(count: 1)
      state.deallocate()
      return nil
    }
    self.waiters = waiters
    self.state = state
    self.mutex = mutex
  }

  deinit {
    waiters.deinitialize()
    waiters.deallocate()
    state.deinitialize(count: 1)
    state.deallocate()
  }
}

private final class RwFixture: @unchecked Sendable {
  let state: UnsafeMutablePointer<RwLockState>
  let readers: UnsafeMutableBufferPointer<RwReader>
  let waiters: UnsafeMutableBufferPointer<RwWaiter>
  let lock: KernelRwLock

  init?(capacity: Int = 4) {
    let state = UnsafeMutablePointer<RwLockState>.allocate(capacity: 1)
    let readers = UnsafeMutableBufferPointer<RwReader>.allocate(capacity: capacity)
    let waiters = UnsafeMutableBufferPointer<RwWaiter>.allocate(capacity: capacity)
    state.initialize(to: RwLockState())
    readers.initialize(repeating: RwReader())
    waiters.initialize(repeating: RwWaiter())
    guard let lock = KernelRwLock(state: state, readers: readers, waiters: waiters) else {
      state.deinitialize(count: 1)
      state.deallocate()
      readers.deinitialize()
      readers.deallocate()
      waiters.deinitialize()
      waiters.deallocate()
      return nil
    }
    self.state = state
    self.readers = readers
    self.waiters = waiters
    self.lock = lock
  }

  deinit {
    state.deinitialize(count: 1)
    state.deallocate()
    readers.deinitialize()
    readers.deallocate()
    waiters.deinitialize()
    waiters.deallocate()
  }
}

private final class WaitFixture: @unchecked Sendable {
  let sleepers: UnsafeMutableBufferPointer<WaitQueueSleeper>
  let head: UnsafeMutablePointer<Int>
  let tail: UnsafeMutablePointer<Int>
  let queue: KernelWaitQueue

  init?(capacity: Int = 4) {
    let sleepers = UnsafeMutableBufferPointer<WaitQueueSleeper>.allocate(capacity: capacity)
    let head = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let tail = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    sleepers.initialize(repeating: WaitQueueSleeper())
    head.initialize(to: -1)
    tail.initialize(to: -1)
    guard let queue = KernelWaitQueue(sleepers: sleepers, head: head, tail: tail) else {
      sleepers.deinitialize()
      sleepers.deallocate()
      head.deinitialize(count: 1)
      head.deallocate()
      tail.deinitialize(count: 1)
      tail.deallocate()
      return nil
    }
    self.sleepers = sleepers
    self.head = head
    self.tail = tail
    self.queue = queue
  }

  deinit {
    sleepers.deinitialize()
    sleepers.deallocate()
    head.deinitialize(count: 1)
    head.deallocate()
    tail.deinitialize(count: 1)
    tail.deallocate()
  }
}

private final class CompletionFixture: @unchecked Sendable {
  let sleepers: UnsafeMutableBufferPointer<WaitQueueSleeper>
  let head: UnsafeMutablePointer<Int>
  let tail: UnsafeMutablePointer<Int>
  let completion: KernelCompletion

  init?(capacity: Int = 4) {
    let sleepers = UnsafeMutableBufferPointer<WaitQueueSleeper>.allocate(capacity: capacity)
    let head = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let tail = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    sleepers.initialize(repeating: WaitQueueSleeper())
    head.initialize(to: -1)
    tail.initialize(to: -1)
    guard let queue = KernelWaitQueue(sleepers: sleepers, head: head, tail: tail) else {
      sleepers.deinitialize()
      sleepers.deallocate()
      head.deinitialize(count: 1)
      head.deallocate()
      tail.deinitialize(count: 1)
      tail.deallocate()
      return nil
    }
    self.sleepers = sleepers
    self.head = head
    self.tail = tail
    self.completion = KernelCompletion(queue: consume queue)
  }

  deinit {
    sleepers.deinitialize()
    sleepers.deallocate()
    head.deinitialize(count: 1)
    head.deallocate()
    tail.deinitialize(count: 1)
    tail.deallocate()
  }
}

private final class EdgeFixture: @unchecked Sendable {
  let sleepers: UnsafeMutableBufferPointer<EdgeWaitSleeper>
  let head: UnsafeMutablePointer<Int>
  let tail: UnsafeMutablePointer<Int>
  let queue: UnsafeMutablePointer<KernelEdgeWaitQueue>

  init?(capacity: Int = 4) {
    let sleepers = UnsafeMutableBufferPointer<EdgeWaitSleeper>.allocate(capacity: capacity)
    let head = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let tail = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    sleepers.initialize(repeating: EdgeWaitSleeper())
    head.initialize(to: -1)
    tail.initialize(to: -1)
    let queue = UnsafeMutablePointer<KernelEdgeWaitQueue>.allocate(capacity: 1)
    guard let value = KernelEdgeWaitQueue(sleepers: sleepers, head: head, tail: tail) else {
      sleepers.deinitialize()
      sleepers.deallocate()
      head.deinitialize(count: 1)
      head.deallocate()
      tail.deinitialize(count: 1)
      tail.deallocate()
      queue.deallocate()
      return nil
    }
    queue.initialize(to: consume value)
    self.sleepers = sleepers
    self.head = head
    self.tail = tail
    self.queue = queue
  }

  deinit {
    queue.deinitialize(count: 1)
    queue.deallocate()
    sleepers.deinitialize()
    sleepers.deallocate()
    head.deinitialize(count: 1)
    head.deallocate()
    tail.deinitialize(count: 1)
    tail.deallocate()
  }
}

private final class EventLog: @unchecked Sendable {
  var values: [String] = []
  func append(_ value: String) { values.append(value) }
}

/// Scripted machine. It is intentionally small: every park records the exact
/// primitive ticket it received, then returns the outcome the test arranged.
/// Gates in the race test let the test interpose a real unlock between park
/// admission and the machine's timeout answer.
private final class BlockingMachine:
  MutexBlockingMachine, RwLockBlockingMachine, WaitQueueBlockingMachine,
  EdgeWaitBlockingMachine, @unchecked Sendable
{
  var mutexEnds: [BlockingParkEnd] = [.woken]
  var rwEnds: [BlockingParkEnd] = [.woken]
  var waitEnds: [BlockingParkEnd] = [.woken]
  var edgeEnds: [BlockingParkEnd] = [.woken]

  var mutexParks: [MutexTicket] = []
  var rwParks: [(RwTicket, RwWaitKind)] = []
  var waitParks: [WaitTicket] = []
  var edgeParks: [EdgeWaitTicket] = []

  var mutexDonations: [MutexDonation] = []
  var mutexPublications: [MutexOwnerState] = []
  var mutexWakes: [MutexHandoff] = []
  var rwDonations: [RwDonation] = []
  var rwPublications: [RwOwnerState] = []
  var rwWakes: [RwWake] = []
  var waitWakes: [WaitWake] = []
  var edgeWakes: [EdgeWake] = []
  var events: EventLog?

  var gateMutexPark = false
  let mutexParked = DispatchSemaphore(value: 0)
  let mutexResume = DispatchSemaphore(value: 0)
  var gateEdgePark = false
  let edgeParked = DispatchSemaphore(value: 0)
  let edgeResume = DispatchSemaphore(value: 0)

  private func nextEnd(_ ends: inout [BlockingParkEnd]) -> BlockingParkEnd {
    ends.isEmpty ? .woken : ends.removeFirst()
  }

  func parkMutex(_ ticket: MutexTicket, deadline: UInt64) -> BlockingParkEnd {
    mutexParks.append(ticket)
    events?.append("parkMutex")
    mutexParked.signal()
    if gateMutexPark { mutexResume.wait() }
    return nextEnd(&mutexEnds)
  }

  func wakeMutex(_ handoff: MutexHandoff) { mutexWakes.append(handoff) }
  func donateMutex(_ donation: MutexDonation) {
    mutexDonations.append(donation)
    events?.append("donateMutex")
  }

  func publishMutexInheritance(_ state: MutexOwnerState) {
    mutexPublications.append(state)
    events?.append("publishMutex")
  }

  func parkRw(_ ticket: RwTicket, kind: RwWaitKind, deadline: UInt64) -> BlockingParkEnd {
    rwParks.append((ticket, kind))
    return nextEnd(&rwEnds)
  }

  func wakeRw(_ wake: RwWake) { rwWakes.append(wake) }
  func donateRw(_ donation: RwDonation) { rwDonations.append(donation) }
  func publishRwInheritance(_ state: RwOwnerState) { rwPublications.append(state) }

  func parkWait(_ ticket: WaitTicket, deadline: UInt64) -> BlockingParkEnd {
    waitParks.append(ticket)
    return nextEnd(&waitEnds)
  }

  func wakeWait(_ wake: WaitWake) { waitWakes.append(wake) }

  func parkEdgeWait(_ ticket: EdgeWaitTicket, deadline: UInt64) -> BlockingParkEnd {
    edgeParks.append(ticket)
    edgeParked.signal()
    if gateEdgePark { edgeResume.wait() }
    return nextEnd(&edgeEnds)
  }

  func wakeEdgeWait(_ wake: EdgeWake) { edgeWakes.append(wake) }
}

/// A copyable value-type machine exercises the protocol exactly as a small
/// scheduler-adjacent adapter would use it; the production API must not depend
/// on the machine being a reference object.
private struct StructMutexMachine: MutexBlockingMachine {
  var end: BlockingParkEnd
  var parks = 0
  var donations = 0
  var publications = 0
  var wakes = 0

  mutating func parkMutex(_ ticket: MutexTicket, deadline: UInt64) -> BlockingParkEnd {
    parks += 1
    return end
  }

  mutating func wakeMutex(_ handoff: MutexHandoff) { wakes += 1 }
  mutating func donateMutex(_ donation: MutexDonation) { donations += 1 }
  mutating func publishMutexInheritance(_ state: MutexOwnerState) { publications += 1 }
}

private final class ResultBox<Value>: @unchecked Sendable {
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

final class BlockingLocksTests: XCTestCase {
  func testUncontendedMutexAcquisitionDoesNotPark() throws {
    let fixture = try XCTUnwrap(MutexFixture())
    var machine = BlockingMachine()
    XCTAssertEqual(
      fixture.mutex.lockBlocking(
        thread: 1, context: 101, precedence: 5, ownerRunning: false,
        machine: &machine),
      .acquired)
    XCTAssertTrue(machine.mutexParks.isEmpty)
    XCTAssertTrue(machine.mutexDonations.isEmpty)
    XCTAssertEqual(fixture.mutex.unlockBlocking(thread: 1, machine: &machine), .unlocked)
    XCTAssertTrue(machine.mutexWakes.isEmpty)
  }

  func testMutexTimeoutCancelsExactTicketAndPublishesInheritanceRetreat() throws {
    let fixture = try XCTUnwrap(MutexFixture())
    var machine = BlockingMachine()
    machine.mutexEnds = [.timeout]
    XCTAssertEqual(
      fixture.mutex.lockBlocking(
        thread: 1, context: 101, precedence: 5, ownerRunning: false,
        machine: &machine),
      .acquired)
    XCTAssertEqual(
      fixture.mutex.lockBlocking(
        thread: 2, context: 202, precedence: 9, ownerRunning: false,
        deadline: 77, machine: &machine),
      .timeout)
    XCTAssertEqual(machine.mutexParks.count, 1)
    XCTAssertEqual(machine.mutexDonations, [MutexDonation(owner: 1, context: 202, precedence: 9)])
    XCTAssertEqual(machine.mutexPublications.last?.thread, 1)
    XCTAssertEqual(machine.mutexPublications.last?.inheritedContext, 101)
    XCTAssertEqual(machine.mutexPublications.last?.inheritedPrecedence, 5)
    XCTAssertEqual(fixture.mutex.currentInheritedContext(), 101)
    XCTAssertEqual(fixture.mutex.unlockBlocking(thread: 1, machine: &machine), .unlocked)
    XCTAssertTrue(machine.mutexWakes.isEmpty)
  }

  func testMutexBlockingSupportsAValueTypeMachine() throws {
    let fixture = try XCTUnwrap(MutexFixture())
    var machine = StructMutexMachine(end: .timeout)
    XCTAssertEqual(
      fixture.mutex.lockBlocking(
        thread: 1, context: 101, precedence: 5, ownerRunning: false,
        machine: &machine), .acquired)
    XCTAssertEqual(
      fixture.mutex.lockBlocking(
        thread: 2, context: 202, precedence: 8, ownerRunning: false,
        deadline: 55, machine: &machine), .timeout)
    XCTAssertEqual(machine.parks, 1)
    XCTAssertEqual(machine.donations, 1)
    XCTAssertEqual(machine.publications, 1)
    XCTAssertEqual(machine.wakes, 0)
    XCTAssertEqual(fixture.mutex.unlockBlocking(thread: 1, machine: &machine), .unlocked)
  }

  func testMutexInterruptBlockingMasksPrimitiveEdgesButNotThePark() throws {
    let fixture = try XCTUnwrap(MutexFixture())
    var machine = BlockingMachine()
    machine.mutexEnds = [.timeout]
    let events = EventLog()
    machine.events = events
    var token: UInt64 = 0
    let mask: () -> UInt64 = {
      token += 1
      events.append("mask:\(token)")
      return token
    }
    let restore: (UInt64) -> Void = { value in
      events.append("restore:\(value)")
    }

    XCTAssertEqual(
      fixture.mutex.lockBlockingInterrupts(
        thread: 1, context: 101, precedence: 5, ownerRunning: false,
        machine: &machine, mask: mask, restore: restore), .acquired)
    XCTAssertEqual(
      fixture.mutex.lockBlockingInterrupts(
        thread: 2, context: 202, precedence: 9, ownerRunning: false,
        deadline: 99, machine: &machine, mask: mask, restore: restore), .timeout)

    XCTAssertEqual(events.values, [
      "mask:1", "restore:1",
      "mask:2", "restore:2",
      "donateMutex", "parkMutex",
      "mask:3", "publishMutex", "restore:3",
    ])
    XCTAssertEqual(fixture.mutex.unlock(thread: 1), .unlocked)
  }

  /// This is the decisive ownership race: admission has queued thread 2, but
  /// the owner hands the mutex to it before the parking machine can answer
  /// timeout. Cancellation then must fail and the blocking result must be
  /// `.acquired`, because ownership transfer cannot be revoked.
  func testMutexHandoffWinsAgainstMachineTimeout() throws {
    let fixture = try XCTUnwrap(MutexFixture())
    var machine = BlockingMachine()
    machine.mutexEnds = [.timeout]
    machine.gateMutexPark = true
    XCTAssertEqual(
      fixture.mutex.lockBlocking(
        thread: 1, context: 101, precedence: 5, ownerRunning: false,
        machine: &machine),
      .acquired)

    let result = ResultBox<BlockingAcquireEnd>()
    let group = DispatchGroup()
    let sharedMachine = machine
    DispatchQueue.global().async(group: group) {
      var machine = sharedMachine
      result.store(fixture.mutex.lockBlocking(
        thread: 2, context: 202, precedence: 9, ownerRunning: false,
        deadline: 88, machine: &machine))
    }
    XCTAssertEqual(machine.mutexParked.wait(timeout: .now() + 2), .success)

    guard case .handedOff(let handoff) = fixture.mutex.unlock(thread: 1) else {
      return XCTFail("owner did not hand off to the parked waiter")
    }
    XCTAssertEqual(handoff.thread, 2)
    machine.mutexResume.signal()
    XCTAssertEqual(group.wait(timeout: .now() + 2), .success)
    XCTAssertEqual(result.load(), .acquired)
    XCTAssertEqual(machine.mutexPublications.count, 0)
    XCTAssertEqual(fixture.mutex.unlock(thread: 2), .unlocked)
  }

  func testRwReadTimeoutCancelsAndWriteUnlockForwardsExactWake() throws {
    let fixture = try XCTUnwrap(RwFixture())
    var machine = BlockingMachine()
    machine.rwEnds = [.timeout]
    XCTAssertEqual(
      fixture.lock.writeLockBlocking(
        thread: 1, context: 101, precedence: 4, machine: &machine),
      .acquired)
    XCTAssertEqual(
      fixture.lock.readLockBlocking(
        thread: 2, context: 202, precedence: 8, deadline: 12, machine: &machine),
      .timeout)
    XCTAssertEqual(machine.rwParks.map(\.1), [.read])
    XCTAssertEqual(machine.rwDonations, [RwDonation(owner: 1, context: 202, precedence: 8)])
    XCTAssertEqual(machine.rwPublications.last?.inheritedContext, 101)

    XCTAssertEqual(
      fixture.lock.readLockBlocking(
        thread: 3, context: 303, precedence: 6, machine: &machine),
      .acquired)
    XCTAssertEqual(machine.rwParks.map(\.1), [.read, .read])

    XCTAssertEqual(fixture.lock.unlockWriteBlocking(thread: 1, machine: &machine), .handedOff)
    XCTAssertEqual(machine.rwWakes, [
      RwWake(
        kind: .read, thread: 3, context: 303,
        inheritedContext: 303, inheritedPrecedence: 6)
    ])
    XCTAssertEqual(fixture.lock.unlockReadBlocking(thread: 3, machine: &machine), .unlocked)
  }

  /// The scheduler-boundary downgrade performs no park because ownership is
  /// continuous. It forwards the exact post-conversion inheritance states and
  /// same-edge FIFO reader batch wakes through the machine rather than asking
  /// a composition to interpret raw primitive callbacks.
  func testRwDowngradeBlockingForwardsInheritanceAndReaderWakesWithoutParking() throws {
    let fixture = try XCTUnwrap(RwFixture())
    var machine = BlockingMachine()
    XCTAssertEqual(
      fixture.lock.writeLockBlocking(
        thread: 1, context: 101, precedence: 4, machine: &machine),
      .acquired)
    guard case .queued = fixture.lock.readLock(thread: 2, context: 202, precedence: 5),
      case .queued = fixture.lock.readLock(thread: 3, context: 303, precedence: 6)
    else { return XCTFail("readers did not queue behind writer") }

    XCTAssertEqual(
      fixture.lock.downgradeWriteBlocking(thread: 1, machine: &machine),
      .downgradedWithGrants)
    XCTAssertTrue(machine.rwParks.isEmpty)
    XCTAssertEqual(machine.rwPublications.map(\.thread), [1, 2, 3])
    XCTAssertEqual(machine.rwPublications.map(\.inheritedPrecedence), [4, 5, 6])
    XCTAssertEqual(machine.rwWakes.map(\.thread), [2, 3])
    XCTAssertEqual(machine.rwWakes.map(\.kind), [.read, .read])

    XCTAssertEqual(fixture.lock.unlockReadBlocking(thread: 1, machine: &machine), .unlocked)
    XCTAssertEqual(fixture.lock.unlockReadBlocking(thread: 2, machine: &machine), .unlocked)
    XCTAssertEqual(fixture.lock.unlockReadBlocking(thread: 3, machine: &machine), .unlocked)
  }

  /// A queued writer keeps writer preference across downgrade. The converting
  /// owner becomes a reader, no reader batch is woken early, and releasing
  /// that shared ownership hands exclusive ownership to the waiting writer.
  func testRwDowngradeBlockingPreservesWriterPreference() throws {
    let fixture = try XCTUnwrap(RwFixture())
    var machine = BlockingMachine()
    XCTAssertEqual(
      fixture.lock.writeLockBlocking(
        thread: 1, context: 101, precedence: 4, machine: &machine),
      .acquired)
    guard case .queued = fixture.lock.writeLock(thread: 2, context: 202, precedence: 7),
      case .queued = fixture.lock.readLock(thread: 3, context: 303, precedence: 9)
    else { return XCTFail("waiters did not queue") }

    XCTAssertEqual(
      fixture.lock.downgradeWriteBlocking(thread: 1, machine: &machine),
      .downgraded)
    XCTAssertTrue(machine.rwParks.isEmpty)
    XCTAssertTrue(machine.rwWakes.isEmpty)
    XCTAssertEqual(machine.rwPublications.map(\.thread), [1])
    XCTAssertEqual(machine.rwPublications.last?.inheritedContext, 303)

    XCTAssertEqual(fixture.lock.unlockReadBlocking(thread: 1, machine: &machine), .handedOff)
    XCTAssertEqual(machine.rwWakes.last?.kind, .write)
    XCTAssertEqual(machine.rwWakes.last?.thread, 2)
    XCTAssertEqual(fixture.lock.unlockWriteBlocking(thread: 2, machine: &machine), .handedOff)
    XCTAssertEqual(machine.rwWakes.last?.kind, .read)
    XCTAssertEqual(machine.rwWakes.last?.thread, 3)
    XCTAssertEqual(fixture.lock.unlockReadBlocking(thread: 3, machine: &machine), .unlocked)
  }

  func testRwWriterGrantAndCancellationPreserveWriterPreference() throws {
    let fixture = try XCTUnwrap(RwFixture())
    var machine = BlockingMachine()
    machine.rwEnds = [.timeout, .woken]
    XCTAssertEqual(
      fixture.lock.readLockBlocking(
        thread: 1, context: 101, precedence: 3, machine: &machine), .acquired)
    XCTAssertEqual(
      fixture.lock.writeLockBlocking(
        thread: 2, context: 202, precedence: 7, deadline: 20, machine: &machine), .timeout)
    XCTAssertEqual(
      fixture.lock.writeLockBlocking(
        thread: 3, context: 303, precedence: 8, machine: &machine), .acquired)

    // The `.woken` answer is the scheduler's evidence that the primitive's
    // handoff won. Unlocking the original reader must therefore name writer 3,
    // not the timed-out writer 2 and not a later reader.
    XCTAssertEqual(fixture.lock.unlockReadBlocking(thread: 1, machine: &machine), .handedOff)
    XCTAssertEqual(machine.rwWakes.last?.kind, .write)
    XCTAssertEqual(machine.rwWakes.last?.thread, 3)
    XCTAssertEqual(fixture.lock.unlockWriteBlocking(thread: 3, machine: &machine), .unlocked)
  }

  func testWaitQueueExclusionTimeoutAndWakeForwarding() throws {
    let fixture = try XCTUnwrap(WaitFixture())
    var machine = BlockingMachine()
    machine.waitEnds = [.timeout, .woken]
    XCTAssertEqual(
      fixture.queue.prepareUnlessBlocking(
        thread: 1, context: 10, machine: &machine, exclude: { true }), .excluded)
    XCTAssertTrue(machine.waitParks.isEmpty)

    XCTAssertEqual(
      fixture.queue.prepareUnlessBlocking(
        thread: 2, context: 20, deadline: 9, machine: &machine, exclude: { false }), .timeout)
    XCTAssertEqual(machine.waitParks.count, 1)
    XCTAssertEqual(fixture.queue.queuedCount(), 0)

    XCTAssertEqual(
      fixture.queue.prepareUnlessBlocking(
        thread: 3, context: 30, machine: &machine, exclude: { false }), .woken)
    XCTAssertEqual(fixture.queue.wakeBlocking(count: 1, machine: &machine), 1)
    XCTAssertEqual(machine.waitWakes.map(\.thread), [3])
    XCTAssertEqual(machine.waitWakes.map(\.context), [30])
  }

  func testCompletionTimeoutAndPermanentWakeEdges() throws {
    let fixture = try XCTUnwrap(CompletionFixture())
    var machine = BlockingMachine()
    machine.waitEnds = [.timeout, .woken]

    XCTAssertEqual(
      fixture.completion.waitBlocking(
        thread: 1, context: 10, deadline: 10, machine: &machine), .timeout)
    XCTAssertEqual(machine.waitParks.count, 1)
    XCTAssertEqual(
      fixture.completion.waitBlocking(thread: 2, context: 20, machine: &machine), .complete)
    XCTAssertEqual(fixture.completion.completeBlocking(machine: &machine), 1)
    XCTAssertEqual(machine.waitWakes.map(\.thread), [2])
    XCTAssertEqual(
      fixture.completion.waitBlocking(thread: 3, context: 30, machine: &machine), .complete)
    XCTAssertEqual(machine.waitParks.count, 2)
  }

  func testEdgeBlockingSatisfiedSampleNeverParks() throws {
    let fixture = try XCTUnwrap(EdgeFixture())
    var machine = BlockingMachine()
    XCTAssertEqual(
      fixture.queue.pointee.prepareBlocking(
        thread: 1, context: 10, machine: &machine, sample: { 44 }),
      .satisfied(44))
    XCTAssertTrue(machine.edgeParks.isEmpty)
    XCTAssertEqual(fixture.queue.pointee.queuedCount(), 0)
  }

  func testEdgeBlockingTimeoutWinsAndRetractsTicket() throws {
    let fixture = try XCTUnwrap(EdgeFixture())
    var machine = BlockingMachine()
    machine.edgeEnds = [.timeout]
    XCTAssertEqual(
      fixture.queue.pointee.prepareBlocking(
        thread: 1, context: 10, deadline: 70, machine: &machine, sample: { nil }),
      .timeout)
    XCTAssertEqual(machine.edgeParks.count, 1)
    XCTAssertEqual(fixture.queue.pointee.queuedCount(), 0)

    // Timeout retraction releases fixed storage immediately; a second use of
    // that storage has a new serial and cannot be killed by the old ticket.
    let old = try XCTUnwrap(machine.edgeParks.first)
    machine.edgeEnds = [.timeout]
    XCTAssertEqual(
      fixture.queue.pointee.prepareBlocking(
        thread: 2, context: 20, deadline: 71, machine: &machine, sample: { nil }),
      .timeout)
    XCTAssertNotEqual(machine.edgeParks[1], old)
  }

  /// A timeout return from the scheduler is not proof that timeout won. Here
  /// the edge queue publishes the wake while the machine is still parked; the
  /// late finish observes `.alreadyWoken`, consumes the owner-side completion
  /// and returns the frozen publication snapshot.
  func testEdgeWakeWinsAgainstMachineTimeoutAndConsumesCompletion() throws {
    let fixture = try XCTUnwrap(EdgeFixture())
    let machine = BlockingMachine()
    machine.edgeEnds = [.timeout]
    machine.gateEdgePark = true
    let result = ResultBox<BlockingEdgeWaitEnd>()
    let group = DispatchGroup()
    let sharedMachine = machine
    DispatchQueue.global().async(group: group) {
      var machine = sharedMachine
      result.store(fixture.queue.pointee.prepareBlocking(
        thread: 1, context: 10, deadline: 72, machine: &machine, sample: { nil }))
    }
    XCTAssertEqual(machine.edgeParked.wait(timeout: .now() + 2), .success)

    var wakes: [EdgeWake] = []
    XCTAssertEqual(fixture.queue.pointee.wake(count: 1, snapshot: 0x5A) { wakes.append($0) }, 1)
    XCTAssertEqual(wakes.count, 1)
    machine.edgeResume.signal()
    XCTAssertEqual(group.wait(timeout: .now() + 2), .success)
    XCTAssertEqual(result.load(), .satisfied(0x5A))
    XCTAssertEqual(fixture.queue.pointee.queuedCount(), 0)
    XCTAssertNil(fixture.queue.pointee.wakeSnapshot(wakes[0].ticket))
  }

  func testEdgeBlockingWakeForwardingAndTimedPrecommitTimeout() throws {
    let fixture = try XCTUnwrap(EdgeFixture())
    var machine = BlockingMachine()
    guard case .queued(let ticket) = fixture.queue.pointee.prepare(
      thread: 1, context: 10, sample: { nil })
    else { return XCTFail("edge waiter did not queue") }

    XCTAssertEqual(fixture.queue.pointee.wakeBlocking(count: 1, snapshot: 91, machine: &machine), 1)
    XCTAssertEqual(machine.edgeWakes, [
      EdgeWake(ticket: ticket, thread: 1, context: 10, snapshot: 91)
    ])
    XCTAssertEqual(fixture.queue.pointee.consumeWake(ticket), .consumed(91))

    machine.edgeParks.removeAll()
    XCTAssertEqual(
      fixture.queue.pointee.prepareTimedBlocking(
        thread: 2, context: 20, deadline: 10, machine: &machine,
        now: { 20 }, sample: { nil }),
      .timeout)
    XCTAssertTrue(machine.edgeParks.isEmpty)
    XCTAssertEqual(fixture.queue.pointee.queuedCount(), 0)
  }
}
