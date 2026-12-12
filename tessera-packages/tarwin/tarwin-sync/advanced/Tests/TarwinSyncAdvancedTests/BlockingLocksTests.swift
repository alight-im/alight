import Dispatch
import Foundation
import Synchronization
import XCTest

@testable import TarwinSync
@testable import TarwinSyncAdvanced

private struct BlockingScopedFailure: Error {}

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
  var mutexParkAction: (() -> Void)?
  var waitParkAction: (() -> Void)?
  let mutexParked = DispatchSemaphore(value: 0)
  let mutexResume = DispatchSemaphore(value: 0)
  var gateRwPark = false
  let rwParked = DispatchSemaphore(value: 0)
  let rwResume = DispatchSemaphore(value: 0)
  var gateEdgePark = false
  var edgeParkAction: (() -> Void)?
  let edgeParked = DispatchSemaphore(value: 0)
  let edgeResume = DispatchSemaphore(value: 0)

  private func nextEnd(_ ends: inout [BlockingParkEnd]) -> BlockingParkEnd {
    ends.isEmpty ? .woken : ends.removeFirst()
  }

  func parkMutex(_ ticket: MutexTicket, deadline: UInt64) -> BlockingParkEnd {
    mutexParks.append(ticket)
    events?.append("parkMutex")
    mutexParked.signal()
    mutexParkAction?()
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
    events?.append("parkRw")
    rwParked.signal()
    if gateRwPark { rwResume.wait() }
    return nextEnd(&rwEnds)
  }

  func wakeRw(_ wake: RwWake) {
    rwWakes.append(wake)
    events?.append("wakeRw")
  }

  func donateRw(_ donation: RwDonation) {
    rwDonations.append(donation)
    events?.append("donateRw")
  }

  func publishRwInheritance(_ state: RwOwnerState) {
    rwPublications.append(state)
    events?.append("publishRw")
  }

  func parkWait(_ ticket: WaitTicket, deadline: UInt64) -> BlockingParkEnd {
    waitParks.append(ticket)
    waitParkAction?()
    return nextEnd(&waitEnds)
  }

  func wakeWait(_ wake: WaitWake) { waitWakes.append(wake) }

  func parkEdgeWait(_ ticket: EdgeWaitTicket, deadline: UInt64) -> BlockingParkEnd {
    edgeParks.append(ticket)
    edgeParked.signal()
    edgeParkAction?()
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

  /// The blocking adapter does not replace the mutex's architecture-shaped
  /// adaptive phase. It passes the exact pause closure through before queue
  /// admission, and the scheduler machine still sees only the resulting exact
  /// ticket after that bounded non-sleeping phase.
  func testMutexBlockingPassesArchitecturePauseThroughAdaptiveSpin() throws {
    let fixture = try XCTUnwrap(MutexFixture())
    var machine = BlockingMachine()
    machine.mutexEnds = [.timeout]
    XCTAssertEqual(
      fixture.mutex.lockBlocking(
        thread: 1, context: 101, precedence: 5, ownerRunning: false,
        machine: &machine), .acquired)

    let budget = KernelMutex.adaptiveSpinLimit(ownerRunning: true)
    var pauses = 0
    XCTAssertEqual(
      fixture.mutex.lockBlocking(
        thread: 2, context: 202, precedence: 9, ownerRunning: true,
        pause: { pauses += 1 }, deadline: 99, machine: &machine),
      .timeout)
    XCTAssertEqual(pauses, budget)
    XCTAssertEqual(machine.mutexParks.count, 1)
    XCTAssertEqual(machine.mutexDonations, [MutexDonation(owner: 1, context: 202, precedence: 9)])
    XCTAssertEqual(fixture.mutex.unlockBlocking(thread: 1, machine: &machine), .unlocked)
  }

  /// Timeout resolution re-enters the mutex state gate after the machine's
  /// park. The adapter carries the caller's architecture hint through that
  /// re-entry rather than dropping it at the scheduler boundary. An auxiliary
  /// cancellation holds the gate inside inheritance publication until the
  /// timeout path's pause is observed, making the contention exact.
  func testMutexBlockingCancellationForwardsPauseToStateGate() throws {
    let fixture = try XCTUnwrap(MutexFixture())
    XCTAssertEqual(
      fixture.mutex.lock(thread: 1, context: 101, precedence: 4, ownerRunning: false),
      .acquired)
    guard case .queued(let auxiliaryTicket, _) = fixture.mutex.lock(
      thread: 3, context: 303, precedence: 5, ownerRunning: false)
    else { return XCTFail("auxiliary waiter did not queue") }

    let pauses = Atomic<Int>(0)
    let holderInsideGate = Atomic<Int>(0)
    let observedPauseInsideGate = Atomic<Int>(0)
    let holderBox = ResultBox<Thread>()
    let machine = BlockingMachine()
    machine.mutexEnds = [.timeout]
    machine.mutexParkAction = {
      let holder = Thread {
        _ = fixture.mutex.cancel(auxiliaryTicket) { _ in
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
    }

    var blockingMachine = machine
    XCTAssertEqual(
      fixture.mutex.lockBlocking(
        thread: 2, context: 202, precedence: 7, ownerRunning: false,
        pause: { pauses.wrappingAdd(1, ordering: .relaxed) },
        machine: &blockingMachine),
      .timeout)
    let holder = try XCTUnwrap(holderBox.load())
    while !holder.isFinished { Thread.sleep(forTimeInterval: 0.001) }

    XCTAssertEqual(holderInsideGate.load(ordering: .relaxed), 1)
    XCTAssertEqual(observedPauseInsideGate.load(ordering: .relaxed), 1)
    XCTAssertGreaterThan(pauses.load(ordering: .relaxed), 0)
    XCTAssertEqual(fixture.mutex.unlock(thread: 1), .unlocked)
  }

  /// Every paravirtual blocking entry preserves the same architectural
  /// relaxation surface. Negative evidence consumes the pause budget without
  /// manufacturing a yield; positive preemption evidence yields once without
  /// burning pause budget. In the interrupt form both probe/yield and pause
  /// stay before the masked primitive edge.
  func testParavirtualMutexBlockingFormsPreservePauseYieldAndInterruptEdges() throws {
    let fixture = try XCTUnwrap(MutexFixture())
    var machine = BlockingMachine()
    machine.mutexEnds = [.timeout, .timeout, .timeout]
    XCTAssertEqual(
      fixture.mutex.lockBlocking(
        thread: 1, context: 101, precedence: 5, ownerRunning: false,
        machine: &machine), .acquired)

    let budget = KernelMutex.adaptiveSpinLimit(ownerRunning: true)
    var runningPauses = 0
    var runningYields = 0
    XCTAssertEqual(
      fixture.mutex.lockBlockingParavirtualYield(
        thread: 2, context: 202, precedence: 9, ownerRunning: true,
        pause: { runningPauses += 1 }, deadline: 99, machine: &machine,
        paravirtualOwner: { _ in
          MutexParavirtualOwnerEvidence(cpu: 7, preempted: false)
        },
        yieldToOwner: { _ in runningYields += 1 }),
      .timeout)
    XCTAssertEqual(runningPauses, budget)
    XCTAssertEqual(runningYields, 0)

    var preemptedPauses = 0
    var yields: [UInt64] = []
    XCTAssertEqual(
      fixture.mutex.lockBlockingParavirtualYield(
        thread: 2, context: 202, precedence: 9, ownerRunning: true,
        pause: { preemptedPauses += 1 }, deadline: 99, machine: &machine,
        paravirtualOwner: { _ in
          MutexParavirtualOwnerEvidence(cpu: 7, preempted: true)
        },
        yieldToOwner: { cpu in yields.append(cpu) }),
      .timeout)
    XCTAssertEqual(preemptedPauses, 0)
    XCTAssertEqual(yields, [7])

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
    var interruptSamples = 0
    XCTAssertEqual(
      fixture.mutex.lockBlockingParavirtualYieldInterrupts(
        thread: 2, context: 202, precedence: 9, ownerRunning: true,
        pause: {
          if events.values.isEmpty { events.append("pause") }
        },
        deadline: 99, machine: &machine,
        mask: mask, restore: restore,
        paravirtualOwner: { _ in
          interruptSamples += 1
          return MutexParavirtualOwnerEvidence(cpu: 7, preempted: interruptSamples != 1)
        },
        yieldToOwner: { _ in events.append("yield") }),
      .timeout)

    XCTAssertEqual(events.values, [
      "pause", "yield", "mask:1", "restore:1",
      "donateMutex", "parkMutex",
      "mask:2", "publishMutex", "restore:2",
    ])
    XCTAssertEqual(machine.mutexParks.count, 3)
    XCTAssertEqual(fixture.mutex.unlockBlocking(thread: 1, machine: &machine), .unlocked)
  }

  /// Scoped paravirtual acquisition preserves the exact steal-time and
  /// directed-yield admission policy. A timed-out scope is still only an
  /// admission refusal: the probe and yield run, the body does not and the
  /// hidden-release pairing is never entered.
  func testScopedParavirtualYieldTimeoutPreservesEvidenceAndRunsNoBody() throws {
    let fixture = try XCTUnwrap(MutexFixture())
    var machine = BlockingMachine()
    machine.mutexEnds = [.timeout]
    XCTAssertEqual(
      fixture.mutex.lockBlocking(
        thread: 1, context: 101, precedence: 5, ownerRunning: false,
        machine: &machine), .acquired)

    var bodyRuns = 0
    var yields: [UInt64] = []
    let result: BlockingScopedLockResult<Int> = fixture.mutex.withLockBlockingParavirtualYield(
      thread: 2, context: 202, precedence: 9, ownerRunning: true,
      deadline: 99, machine: &machine,
      paravirtualOwner: { _ in
        MutexParavirtualOwnerEvidence(cpu: 7, preempted: true)
      },
      yieldToOwner: { cpu in yields.append(cpu) }
    ) {
      bodyRuns += 1
      return 0
    }
    switch consume result {
    case .completed:
      XCTFail("timed-out scoped paravirtual acquisition ran its body")
    case .timeout:
      break
    default:
      XCTFail("machine timeout was reported as incorrect scoped evidence")
    }
    XCTAssertEqual(yields, [7])
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(machine.mutexParks.count, 1)
    XCTAssertEqual(fixture.mutex.unlockBlocking(thread: 1, machine: &machine), .unlocked)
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
    XCTAssertEqual(machine.mutexParks.count, 1)
    XCTAssertEqual(handoff.ticket, machine.mutexParks[0])
    XCTAssertEqual(handoff.thread, 2)
    machine.mutexResume.signal()
    XCTAssertEqual(group.wait(timeout: .now() + 2), .success)
    XCTAssertEqual(result.load(), .acquired)
    XCTAssertEqual(machine.mutexPublications.count, 0)
    XCTAssertEqual(fixture.mutex.unlock(thread: 2), .unlocked)
  }

  /// Scoped mutex acquisition keeps neither the admission ticket nor the
  /// ownership-release pairing in caller code. The body result is returned
  /// only after exact ownership has been retired, and a throwing body follows
  /// the same deferred release path rather than stranding the mutex.
  func testScopedMutexBlockingReturnsValueAndReleasesAcrossThrow() throws {
    let fixture = try XCTUnwrap(MutexFixture())
    var machine = BlockingMachine()

    let result: BlockingScopedLockResult<Int> = fixture.mutex.withLockBlocking(
      thread: 1, context: 101, precedence: 5, ownerRunning: false,
      machine: &machine
    ) {
      XCTAssertEqual(fixture.mutex.currentOwner(), 1)
      return 31
    }
    switch consume result {
    case .completed(let value):
      XCTAssertEqual(value, 31)
    default:
      XCTFail("uncontended scoped mutex acquisition did not complete")
    }
    XCTAssertTrue(machine.mutexParks.isEmpty)
    XCTAssertEqual(fixture.mutex.currentOwner(), 0)

    var bodyRuns = 0
    do {
      let throwing: BlockingScopedLockResult<Int> = try fixture.mutex.withLockBlocking(
        thread: 1, context: 101, precedence: 5, ownerRunning: false,
        machine: &machine
      ) { () -> Int in
        bodyRuns += 1
        throw BlockingScopedFailure()
      }
      _ = consume throwing
      XCTFail("throwing scoped mutex body returned normally")
    } catch {
      XCTAssertTrue(error is BlockingScopedFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(fixture.mutex.currentOwner(), 0)
    XCTAssertEqual(
      fixture.mutex.lock(thread: 2, context: 202, precedence: 4, ownerRunning: false),
      .acquired)
    XCTAssertEqual(fixture.mutex.unlock(thread: 2), .unlocked)
  }

  /// Scoped refusal is the primitive's exact blocking-admission evidence,
  /// not a fabricated empty body result. A deadline winning before ownership
  /// transfer removes the queued ticket and leaves no mutex ownership behind.
  func testScopedMutexTimeoutRunsNoBodyAndRetractsAdmission() throws {
    let fixture = try XCTUnwrap(MutexFixture())
    var machine = BlockingMachine()
    machine.mutexEnds = [.timeout]
    XCTAssertEqual(
      fixture.mutex.lock(thread: 1, context: 101, precedence: 5, ownerRunning: false),
      .acquired)

    var bodyRuns = 0
    let result: BlockingScopedLockResult<Int> = fixture.mutex.withLockBlocking(
      thread: 2, context: 202, precedence: 8, ownerRunning: false,
      deadline: 44, machine: &machine
    ) {
      bodyRuns += 1
      return 0
    }
    switch consume result {
    case .completed:
      XCTFail("timed-out scoped mutex acquisition ran its body")
    case .timeout:
      break
    default:
      XCTFail("machine timeout was reported as incorrect scoped evidence")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(machine.mutexParks.count, 1)
    XCTAssertEqual(fixture.mutex.unlock(thread: 1), .unlocked)
  }

  /// Interrupt-safe mutex scoping does not turn the sleeping lock into an
  /// interrupt-held spin lock: admission and release gates are masked as
  /// independent primitive edges, while the caller body runs between those
  /// exact token intervals.
  func testScopedMutexInterruptFormMasksPrimitiveEdgesOnly() throws {
    let fixture = try XCTUnwrap(MutexFixture())
    var machine = BlockingMachine()
    let events = EventLog()
    var token: UInt64 = 0
    let mask: () -> UInt64 = {
      token += 1
      events.append("mask:\(token)")
      return token
    }
    let restore: (UInt64) -> Void = { events.append("restore:\($0)") }

    let result: BlockingScopedLockResult<Int> = fixture.mutex.withLockBlockingInterrupts(
      thread: 1, context: 101, precedence: 5, ownerRunning: false,
      machine: &machine, mask: mask, restore: restore
    ) {
      events.append("body")
      return 6
    }
    switch consume result {
    case .completed(let value):
      XCTAssertEqual(value, 6)
    default:
      XCTFail("uncontended interrupt-scoped mutex acquisition did not complete")
    }
    XCTAssertEqual(events.values, [
      "mask:1", "restore:1", "body", "mask:2", "restore:2",
    ])
    XCTAssertEqual(fixture.mutex.currentOwner(), 0)
  }

  /// A scoped mutex try acquisition performs no adaptive spin, queue or park,
  /// yet still pairs successful ownership with its exact deferred release.
  /// Normal completion leaves the mutex free and the machine untouched.
  func testScopedTryMutexCompletesWithoutParkingAndReleasesOwnership() throws {
    let fixture = try XCTUnwrap(MutexFixture())
    var machine = BlockingMachine()

    let result: BlockingScopedMutexTryLockResult<Int> = fixture.mutex.withTryLockBlocking(
      thread: 1, context: 101, precedence: 5, machine: &machine
    ) {
      XCTAssertEqual(fixture.mutex.currentOwner(), 1)
      return 17
    }
    var completed = false
    if case .completed(let value) = consume result { completed = value == 17 }
    XCTAssertTrue(
      completed && machine.mutexParks.isEmpty && machine.mutexWakes.isEmpty
        && fixture.mutex.currentOwner() == 0)
  }

  /// Try refusal is exact nonblocking evidence rather than a hidden wait:
  /// ownership by another thread makes the scope run no body and consume no
  /// waiter storage.
  func testScopedTryMutexContentionRunsNoBody() throws {
    let fixture = try XCTUnwrap(MutexFixture())
    var machine = BlockingMachine()
    XCTAssertEqual(
      fixture.mutex.lock(thread: 1, context: 101, precedence: 5, ownerRunning: false),
      .acquired)

    var bodyRuns = 0
    let result: BlockingScopedMutexTryLockResult<Int> = fixture.mutex.withTryLockBlocking(
      thread: 2, context: 202, precedence: 7, machine: &machine
    ) {
      bodyRuns += 1
      return 0
    }
    var contended = false
    if case .contended = consume result { contended = true }
    XCTAssertTrue(contended && bodyRuns == 0 && machine.mutexParks.isEmpty)
    XCTAssertEqual(fixture.mutex.unlock(thread: 1), .unlocked)
  }

  /// The deferred release of a throwing try scope remains a real mutex
  /// release: a waiter that queued behind the body receives exactly-once
  /// ownership handoff evidence before the body's error escapes.
  func testScopedTryMutexThrowingBodyPublishesQueuedHandoff() throws {
    let fixture = try XCTUnwrap(MutexFixture())
    var machine = BlockingMachine()
    var queuedTicket: MutexTicket?

    do {
      let result: BlockingScopedMutexTryLockResult<Int> = try fixture.mutex.withTryLockBlocking(
        thread: 1, context: 101, precedence: 5, machine: &machine
      ) { () -> Int in
        guard case .queued(let ticket, donation: _) = fixture.mutex.lock(
          thread: 2, context: 202, precedence: 8, ownerRunning: false)
        else { return -1 }
        queuedTicket = ticket
        throw BlockingScopedFailure()
      }
      _ = consume result
      XCTFail("throwing scoped mutex try body returned normally")
    } catch {
      XCTAssertTrue(error is BlockingScopedFailure)
    }

    XCTAssertEqual(machine.mutexWakes.map(\.thread), [2])
    XCTAssertEqual(machine.mutexWakes.first?.ticket, queuedTicket)
    XCTAssertEqual(fixture.mutex.currentOwner(), 2)
    XCTAssertEqual(fixture.mutex.unlock(thread: 2), .unlocked)
  }

  /// Interrupt-safe try scoping masks the short admission and release gates
  /// as two independent primitive edges. The body is outside both intervals
  /// and no sleeping admission exists to mask.
  func testScopedTryMutexInterruptFormMasksPrimitiveEdgesOnly() throws {
    let fixture = try XCTUnwrap(MutexFixture())
    var machine = BlockingMachine()
    let events = EventLog()
    var token: UInt64 = 0
    let mask: () -> UInt64 = {
      token += 1
      events.append("mask:\(token)")
      return token
    }
    let restore: (UInt64) -> Void = { events.append("restore:\($0)") }

    let result: BlockingScopedMutexTryLockResult<Int> =
      fixture.mutex.withTryLockBlockingInterrupts(
        thread: 1, context: 101, precedence: 5,
        machine: &machine, mask: mask, restore: restore
      ) {
        events.append("body")
        return 4
      }
    var completed = false
    if case .completed(let value) = consume result { completed = value == 4 }
    XCTAssertTrue(
      completed && events.values == [
        "mask:1", "restore:1", "body", "mask:2", "restore:2",
      ] && fixture.mutex.currentOwner() == 0)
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
        ticket: machine.rwParks[1].0, kind: .read, thread: 3, context: 303,
        inheritedContext: 303, inheritedPrecedence: 6)
    ])
    XCTAssertEqual(fixture.lock.unlockReadBlocking(thread: 3, machine: &machine), .unlocked)
  }

  /// Scoped reader-writer acquisition returns the body's value only after
  /// the matching ownership edge has run. A throwing shared scope releases
  /// its active reader record, so later exclusive admission is not delayed
  /// by ownership the caller never had a chance to release manually.
  func testScopedRwBlockingReturnsValueAndReleasesAcrossThrow() throws {
    let fixture = try XCTUnwrap(RwFixture())
    var machine = BlockingMachine()

    let written: BlockingScopedLockResult<Int> = fixture.lock.withWriteLockBlocking(
      thread: 1, context: 101, precedence: 4, machine: &machine
    ) {
      return 19
    }
    switch consume written {
    case .completed(let value):
      XCTAssertEqual(value, 19)
    default:
      XCTFail("uncontended scoped writer acquisition did not complete")
    }
    XCTAssertEqual(
      fixture.lock.writeLock(thread: 2, context: 202, precedence: 5),
      .acquired)
    XCTAssertEqual(fixture.lock.unlockWrite(thread: 2), .unlocked)

    var bodyRuns = 0
    do {
      let throwing: BlockingScopedLockResult<Int> = try fixture.lock.withReadLockBlocking(
        thread: 1, context: 101, precedence: 4, machine: &machine
      ) { () -> Int in
        bodyRuns += 1
        throw BlockingScopedFailure()
      }
      _ = consume throwing
      XCTFail("throwing scoped reader body returned normally")
    } catch {
      XCTAssertTrue(error is BlockingScopedFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(
      fixture.lock.writeLock(thread: 2, context: 202, precedence: 5),
      .acquired)
    XCTAssertEqual(fixture.lock.unlockWrite(thread: 2), .unlocked)
  }

  /// A scoped reader blocked behind a writer preserves the exact timeout
  /// outcome. No body runs, cancellation retracts the queued read ticket and
  /// the original writer remains the only ownership to release.
  func testScopedRwTimeoutRunsNoBodyAndRetractsAdmission() throws {
    let fixture = try XCTUnwrap(RwFixture())
    var machine = BlockingMachine()
    machine.rwEnds = [.timeout]
    XCTAssertEqual(
      fixture.lock.writeLock(thread: 1, context: 101, precedence: 4),
      .acquired)

    var bodyRuns = 0
    let result: BlockingScopedLockResult<Int> = fixture.lock.withReadLockBlocking(
      thread: 2, context: 202, precedence: 7,
      deadline: 33, machine: &machine
    ) {
      bodyRuns += 1
      return 0
    }
    switch consume result {
    case .completed:
      XCTFail("timed-out scoped read acquisition ran its body")
    case .timeout:
      break
    default:
      XCTFail("machine timeout was reported as incorrect scoped evidence")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(machine.rwParks.map(\.1), [.read])
    XCTAssertEqual(fixture.lock.unlockWrite(thread: 1), .unlocked)
  }

  /// Interrupt-safe reader-writer scoping masks admission and release as
  /// independent short primitive edges. The body is deliberately outside both
  /// exact token intervals because sleeping-lock ownership itself is not an
  /// interrupt-masked section.
  func testScopedRwInterruptFormMasksPrimitiveEdgesOnly() throws {
    let fixture = try XCTUnwrap(RwFixture())
    var machine = BlockingMachine()
    let events = EventLog()
    var token: UInt64 = 0
    let mask: () -> UInt64 = {
      token += 1
      events.append("mask:\(token)")
      return token
    }
    let restore: (UInt64) -> Void = { events.append("restore:\($0)") }

    let result: BlockingScopedLockResult<Int> = fixture.lock.withWriteLockBlockingInterrupts(
      thread: 1, context: 101, precedence: 4,
      machine: &machine, mask: mask, restore: restore
    ) {
      events.append("body")
      return 8
    }
    switch consume result {
    case .completed(let value):
      XCTAssertEqual(value, 8)
    default:
      XCTFail("uncontended interrupt-scoped writer acquisition did not complete")
    }
    XCTAssertEqual(events.values, [
      "mask:1", "restore:1", "body", "mask:2", "restore:2",
    ])
  }

  /// Scoped shared and exclusive try acquisitions use the same exact release
  /// pairing as their blocking forms without admitting a wait. Normal write
  /// completion is immediately reacquirable, while a read try behind that
  /// writer is exact contention and runs no body.
  func testScopedTryRwCompletionAndContentionEvidence() throws {
    let fixture = try XCTUnwrap(RwFixture())
    var machine = BlockingMachine()

    let written: BlockingScopedRwTryLockResult<Int> = fixture.lock.withTryWriteLockBlocking(
      thread: 1, context: 101, precedence: 4, machine: &machine
    ) { 29 }
    var writeCompleted = false
    if case .completed(let value) = consume written { writeCompleted = value == 29 }

    XCTAssertEqual(
      fixture.lock.writeLock(thread: 1, context: 101, precedence: 4),
      .acquired)
    var bodyRuns = 0
    let read: BlockingScopedRwTryLockResult<Int> = fixture.lock.withTryReadLockBlocking(
      thread: 2, context: 202, precedence: 7, machine: &machine
    ) {
      bodyRuns += 1
      return 0
    }
    var readContended = false
    if case .contended = consume read { readContended = true }
    XCTAssertTrue(
      writeCompleted && readContended && bodyRuns == 0 && machine.rwParks.isEmpty)
    XCTAssertEqual(fixture.lock.unlockWrite(thread: 1), .unlocked)
  }

  /// A throwing shared try scope still retires its active reader record. A
  /// writer queued behind that body receives the exact handoff edge through
  /// the machine before the error escapes, proving no compensation or second
  /// ownership transition was synthesized.
  func testScopedTryReadThrowingBodyPublishesWriterHandoff() throws {
    let fixture = try XCTUnwrap(RwFixture())
    var machine = BlockingMachine()
    var queuedTicket: RwTicket?

    do {
      let result: BlockingScopedRwTryLockResult<Int> = try fixture.lock.withTryReadLockBlocking(
        thread: 1, context: 101, precedence: 4, machine: &machine
      ) { () -> Int in
        guard case .queued(let ticket) = fixture.lock.writeLock(
          thread: 2, context: 202, precedence: 8)
        else { return -1 }
        queuedTicket = ticket
        throw BlockingScopedFailure()
      }
      _ = consume result
      XCTFail("throwing scoped reader try body returned normally")
    } catch {
      XCTAssertTrue(error is BlockingScopedFailure)
    }

    XCTAssertEqual(machine.rwWakes.count, 1)
    XCTAssertEqual(machine.rwWakes.first?.ticket, queuedTicket)
    XCTAssertEqual(machine.rwWakes.first?.thread, 2)
    XCTAssertEqual(fixture.lock.unlockWrite(thread: 2), .unlocked)
  }

  /// A throwing exclusive try scope releases writer ownership even when a
  /// reader queued behind the body. The same-edge reader grant is scheduler
  /// evidence, not a hidden reacquisition by the scope.
  func testScopedTryWriteThrowingBodyPublishesReaderGrant() throws {
    let fixture = try XCTUnwrap(RwFixture())
    var machine = BlockingMachine()
    var queuedTicket: RwTicket?

    do {
      let result: BlockingScopedRwTryLockResult<Int> = try fixture.lock.withTryWriteLockBlocking(
        thread: 1, context: 101, precedence: 4, machine: &machine
      ) { () -> Int in
        guard case .queued(let ticket) = fixture.lock.readLock(
          thread: 2, context: 202, precedence: 8)
        else { return -1 }
        queuedTicket = ticket
        throw BlockingScopedFailure()
      }
      _ = consume result
      XCTFail("throwing scoped writer try body returned normally")
    } catch {
      XCTAssertTrue(error is BlockingScopedFailure)
    }

    XCTAssertEqual(machine.rwWakes.count, 1)
    XCTAssertEqual(machine.rwWakes.first?.ticket, queuedTicket)
    XCTAssertEqual(machine.rwWakes.first?.kind, .read)
    XCTAssertEqual(fixture.lock.unlockRead(thread: 2), .unlocked)
  }

  /// Interrupt-safe try scoping masks shared admission and release as two
  /// independent primitive edges while leaving the body outside them.
  func testScopedTryRwInterruptFormMasksPrimitiveEdgesOnly() throws {
    let fixture = try XCTUnwrap(RwFixture())
    var machine = BlockingMachine()
    let events = EventLog()
    var token: UInt64 = 0
    let mask: () -> UInt64 = {
      token += 1
      events.append("mask:\(token)")
      return token
    }
    let restore: (UInt64) -> Void = { events.append("restore:\($0)") }

    let result: BlockingScopedRwTryLockResult<Int> =
      fixture.lock.withTryReadLockBlockingInterrupts(
        thread: 1, context: 101, precedence: 4,
        machine: &machine, mask: mask, restore: restore
      ) {
        events.append("body")
        return 5
      }
    var completed = false
    if case .completed(let value) = consume result { completed = value == 5 }
    XCTAssertTrue(
      completed && events.values == [
        "mask:1", "restore:1", "body", "mask:2", "restore:2",
      ])
  }

  /// A scoped nonblocking upgrade performs no queue or park: immediate
  /// single-reader conversion runs the body as writer and releases that exact
  /// ownership, while peer shared ownership makes the conversion exact
  /// contention evidence after the scope has released only its intermediate
  /// read ownership.
  func testScopedTryUpgradeCompletionAndConversionContention() throws {
    let fixture = try XCTUnwrap(RwFixture())
    var machine = BlockingMachine()

    let result: BlockingScopedRwTryUpgradeResult<Int> =
      fixture.lock.withTryUpgradedWriteLockBlocking(
        thread: 1, context: 101, precedence: 4, machine: &machine
      ) {
        XCTAssertEqual(
          fixture.lock.tryWriteLock(thread: 9, context: 9, precedence: 1),
          .contended)
        return 31
      }
    var completed = false
    if case .completed(let value) = consume result { completed = value == 31 }
    XCTAssertTrue(completed && machine.rwParks.isEmpty)
    XCTAssertEqual(
      fixture.lock.tryWriteLock(thread: 2, context: 202, precedence: 5),
      .acquired)
    XCTAssertEqual(fixture.lock.unlockWrite(thread: 2), .unlocked)

    XCTAssertEqual(
      fixture.lock.readLock(thread: 2, context: 202, precedence: 5),
      .acquired)
    var bodyRuns = 0
    let refused: BlockingScopedRwTryUpgradeResult<Int> =
      fixture.lock.withTryUpgradedWriteLockBlocking(
        thread: 1, context: 101, precedence: 4, machine: &machine
      ) {
        bodyRuns += 1
        return 0
      }
    var upgradeContended = false
    if case .upgradeContended = consume refused { upgradeContended = true }
    XCTAssertTrue(upgradeContended && bodyRuns == 0 && machine.rwParks.isEmpty)
    // The scope's intermediate reader is gone even though the peer reader
    // remains active: no hidden read ownership is left behind by refusal.
    XCTAssertEqual(fixture.lock.unlockRead(thread: 2), .unlocked)
    XCTAssertEqual(
      fixture.lock.tryWriteLock(thread: 3, context: 303, precedence: 5),
      .acquired)
    XCTAssertEqual(fixture.lock.unlockWrite(thread: 3), .unlocked)
  }

  /// Nonblocking transition scopes preserve admission evidence exactly:
  /// shared-owner storage exhaustion and zero-thread input are distinct
  /// refusal cases, run no body and leave every active owner untouched.
  func testScopedTryTransitionAdmissionRefusalEvidence() throws {
    let fixture = try XCTUnwrap(RwFixture(capacity: 2))
    var machine = BlockingMachine()

    XCTAssertEqual(
      fixture.lock.readLock(thread: 8, context: 808, precedence: 3),
      .acquired)
    XCTAssertEqual(
      fixture.lock.readLock(thread: 9, context: 909, precedence: 3),
      .acquired)
    var fullRuns = 0
    let full: BlockingScopedRwTryUpgradeResult<Int> =
      fixture.lock.withTryUpgradedWriteLockBlocking(
        thread: 1, context: 101, precedence: 4, machine: &machine
      ) {
        fullRuns += 1
        return 0
      }
    var readFull = false
    if case .readFull = consume full { readFull = true }
    XCTAssertTrue(readFull && fullRuns == 0)
    XCTAssertEqual(fixture.lock.unlockRead(thread: 8), .unlocked)
    XCTAssertEqual(fixture.lock.unlockRead(thread: 9), .unlocked)

    var invalidRuns = 0
    let invalidUpgrade: BlockingScopedRwTryUpgradeResult<Int> =
      fixture.lock.withTryUpgradedWriteLockBlocking(
        thread: 0, context: 101, precedence: 4, machine: &machine
      ) {
        invalidRuns += 1
        return 0
      }
    var upgradeInvalid = false
    if case .invalid = consume invalidUpgrade { upgradeInvalid = true }

    let invalidDowngrade: BlockingScopedRwTryDowngradeResult<Int> =
      fixture.lock.withTryDowngradedReadLockBlocking(
        thread: 0, context: 101, precedence: 4, machine: &machine
      ) {
        invalidRuns += 1
        return 0
      }
    var downgradeInvalid = false
    if case .invalid = consume invalidDowngrade { downgradeInvalid = true }

    XCTAssertTrue(upgradeInvalid && downgradeInvalid && invalidRuns == 0)
    XCTAssertTrue(machine.rwParks.isEmpty)
    XCTAssertEqual(
      fixture.lock.tryWriteLock(thread: 2, context: 202, precedence: 5),
      .acquired)
    XCTAssertEqual(fixture.lock.unlockWrite(thread: 2), .unlocked)
  }

  /// A throwing nonblocking upgrade scope still performs the deferred
  /// exclusive release. A writer queued inside the body receives exactly-once
  /// handoff evidence before the error escapes.
  func testScopedTryUpgradeThrowingBodyPublishesWriterHandoff() throws {
    let fixture = try XCTUnwrap(RwFixture())
    var machine = BlockingMachine()
    var queuedTicket: RwTicket?

    do {
      let result: BlockingScopedRwTryUpgradeResult<Int> =
        try fixture.lock.withTryUpgradedWriteLockBlocking(
          thread: 1, context: 101, precedence: 4, machine: &machine
        ) { () -> Int in
          guard case .queued(let ticket) = fixture.lock.writeLock(
            thread: 2, context: 202, precedence: 8)
          else { return -1 }
          queuedTicket = ticket
          throw BlockingScopedFailure()
        }
      _ = consume result
      XCTFail("throwing scoped try upgrade body returned normally")
    } catch {
      XCTAssertTrue(error is BlockingScopedFailure)
    }

    XCTAssertEqual(machine.rwWakes.count, 1)
    XCTAssertEqual(machine.rwWakes.first?.ticket, queuedTicket)
    XCTAssertEqual(machine.rwWakes.first?.thread, 2)
    XCTAssertEqual(fixture.lock.unlockWrite(thread: 2), .unlocked)
  }

  /// Interrupt-safe nonblocking upgrade scoping has three narrow primitive
  /// intervals — shared try admission, conversion and deferred release — and
  /// leaves the body outside every architecture mask.
  func testScopedTryUpgradeInterruptFormMasksPrimitiveEdgesOnly() throws {
    let fixture = try XCTUnwrap(RwFixture())
    var machine = BlockingMachine()
    let events = EventLog()
    var token: UInt64 = 0
    let mask: () -> UInt64 = {
      token += 1
      events.append("mask:\(token)")
      return token
    }
    let restore: (UInt64) -> Void = { events.append("restore:\($0)") }

    let result: BlockingScopedRwTryUpgradeResult<Int> =
      fixture.lock.withTryUpgradedWriteLockBlockingInterrupts(
        thread: 1, context: 101, precedence: 4,
        machine: &machine, mask: mask, restore: restore
      ) {
        events.append("body")
        return 6
      }
    var completed = false
    if case .completed(let value) = consume result { completed = value == 6 }
    XCTAssertTrue(
      completed && events.values == [
        "mask:1", "restore:1", "mask:2", "restore:2", "body",
        "mask:3", "restore:3",
      ])
  }

  /// A scoped nonblocking downgrade observes shared ownership inside its
  /// body, while active ownership makes the initial exclusive try exact
  /// contention evidence that runs no body. Completion retires the downgraded
  /// reader ownership rather than the original writer edge.
  func testScopedTryDowngradeCompletionAndContention() throws {
    let fixture = try XCTUnwrap(RwFixture())
    var machine = BlockingMachine()

    let result: BlockingScopedRwTryDowngradeResult<Int> =
      fixture.lock.withTryDowngradedReadLockBlocking(
        thread: 1, context: 101, precedence: 4, machine: &machine
      ) {
        XCTAssertEqual(
          fixture.lock.readLock(thread: 9, context: 9, precedence: 1),
          .acquired)
        XCTAssertEqual(fixture.lock.unlockRead(thread: 9), .unlocked)
        return 41
      }
    var completed = false
    if case .completed(let value) = consume result { completed = value == 41 }
    XCTAssertTrue(completed && machine.rwParks.isEmpty)
    XCTAssertEqual(
      fixture.lock.tryWriteLock(thread: 2, context: 202, precedence: 5),
      .acquired)
    XCTAssertEqual(fixture.lock.unlockWrite(thread: 2), .unlocked)

    XCTAssertEqual(
      fixture.lock.writeLock(thread: 2, context: 202, precedence: 5),
      .acquired)
    var bodyRuns = 0
    let refused: BlockingScopedRwTryDowngradeResult<Int> =
      fixture.lock.withTryDowngradedReadLockBlocking(
        thread: 1, context: 101, precedence: 4, machine: &machine
      ) {
        bodyRuns += 1
        return 0
      }
    var contended = false
    if case .contended = consume refused { contended = true }
    XCTAssertTrue(contended && bodyRuns == 0 && machine.rwParks.isEmpty)
    XCTAssertEqual(fixture.lock.unlockWrite(thread: 2), .unlocked)
  }

  /// A throwing nonblocking downgrade scope still retires the shared
  /// ownership produced by its continuous conversion. A writer queued behind
  /// the body receives the exact handoff edge before the error escapes.
  func testScopedTryDowngradeThrowingBodyPublishesWriterHandoff() throws {
    let fixture = try XCTUnwrap(RwFixture())
    var machine = BlockingMachine()
    var queuedTicket: RwTicket?

    do {
      let result: BlockingScopedRwTryDowngradeResult<Int> =
        try fixture.lock.withTryDowngradedReadLockBlocking(
          thread: 1, context: 101, precedence: 4, machine: &machine
        ) { () -> Int in
          guard case .queued(let ticket) = fixture.lock.writeLock(
            thread: 2, context: 202, precedence: 8)
          else { return -1 }
          queuedTicket = ticket
          throw BlockingScopedFailure()
        }
      _ = consume result
      XCTFail("throwing scoped try downgrade body returned normally")
    } catch {
      XCTAssertTrue(error is BlockingScopedFailure)
    }

    XCTAssertEqual(machine.rwWakes.count, 1)
    XCTAssertEqual(machine.rwWakes.first?.ticket, queuedTicket)
    XCTAssertEqual(machine.rwWakes.first?.thread, 2)
    XCTAssertEqual(fixture.lock.unlockWrite(thread: 2), .unlocked)
  }

  /// Interrupt-safe nonblocking downgrading masks exclusive admission, the
  /// atomic conversion edge and the deferred shared release as independent
  /// primitive intervals. The body remains outside every mask.
  func testScopedTryDowngradeInterruptFormMasksPrimitiveEdgesOnly() throws {
    let fixture = try XCTUnwrap(RwFixture())
    var machine = BlockingMachine()
    let events = EventLog()
    var token: UInt64 = 0
    let mask: () -> UInt64 = {
      token += 1
      events.append("mask:\(token)")
      return token
    }
    let restore: (UInt64) -> Void = { events.append("restore:\($0)") }

    let result: BlockingScopedRwTryDowngradeResult<Int> =
      fixture.lock.withTryDowngradedReadLockBlockingInterrupts(
        thread: 1, context: 101, precedence: 4,
        machine: &machine, mask: mask, restore: restore
      ) {
        events.append("body")
        return 5
      }
    var completed = false
    if case .completed(let value) = consume result { completed = value == 5 }
    XCTAssertTrue(
      completed && events.values == [
        "mask:1", "restore:1", "mask:2", "restore:2", "body",
        "mask:3", "restore:3",
      ])
  }

  /// A scoped upgrade whose conversion wins immediately runs the body as
  /// writer exactly once and releases that exclusive ownership before the
  /// value returns, including across a throwing body: a later exclusive
  /// acquisition is never delayed by ownership the scope owed.
  func testScopedUpgradeReturnsValueAndReleasesAcrossThrow() throws {
    let fixture = try XCTUnwrap(RwFixture())
    var machine = BlockingMachine()

    let result: BlockingScopedUpgradeResult<Int> = fixture.lock.withUpgradedWriteLockBlocking(
      thread: 1, context: 101, precedence: 4, machine: &machine
    ) {
      return 23
    }
    switch consume result {
    case .completed(let value):
      XCTAssertEqual(value, 23)
    default:
      XCTFail("uncontended scoped upgrade did not complete")
    }
    // The single-reader conversion never parks: shared admission is
    // immediate and no peer reader exists to keep the conversion queued.
    XCTAssertTrue(machine.rwParks.isEmpty)
    XCTAssertEqual(
      fixture.lock.writeLock(thread: 2, context: 202, precedence: 5),
      .acquired)
    XCTAssertEqual(fixture.lock.unlockWrite(thread: 2), .unlocked)

    var bodyRuns = 0
    do {
      let throwing: BlockingScopedUpgradeResult<Int> = try fixture.lock.withUpgradedWriteLockBlocking(
        thread: 1, context: 101, precedence: 4, machine: &machine
      ) { () -> Int in
        bodyRuns += 1
        throw BlockingScopedFailure()
      }
      _ = consume throwing
      XCTFail("throwing scoped upgrade body returned normally")
    } catch {
      XCTAssertTrue(error is BlockingScopedFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(
      fixture.lock.writeLock(thread: 2, context: 202, precedence: 5),
      .acquired)
    XCTAssertEqual(fixture.lock.unlockWrite(thread: 2), .unlocked)
  }

  /// Conversion timeout inside a scoped upgrade is not loss of the ownership
  /// the scope already held: the intermediate read ownership is released
  /// before the exact evidence returns, the body never runs, and the lock is
  /// left exactly as the peer reader's ownership dictates.
  func testScopedUpgradeTimeoutReleasesIntermediateReadAndRunsNoBody() throws {
    let fixture = try XCTUnwrap(RwFixture())
    var machine = BlockingMachine()
    machine.rwEnds = [.timeout]
    XCTAssertEqual(
      fixture.lock.readLockBlocking(
        thread: 2, context: 202, precedence: 5, machine: &machine), .acquired)

    var bodyRuns = 0
    let result: BlockingScopedUpgradeResult<Int> = fixture.lock.withUpgradedWriteLockBlocking(
      thread: 1, context: 101, precedence: 4,
      deadline: 33, machine: &machine
    ) {
      bodyRuns += 1
      return 0
    }
    switch consume result {
    case .completed:
      XCTFail("timed-out scoped conversion ran its body")
    case .upgradeTimeout:
      break
    default:
      XCTFail("conversion timeout was reported as incorrect scoped evidence")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(machine.rwParks.map(\.1), [.write])
    // The scope's intermediate read ownership is already gone: once the peer
    // reader releases, exclusive admission must win immediately rather than
    // wait behind a reader record the composition owed no one.
    XCTAssertEqual(fixture.lock.unlockReadBlocking(thread: 2, machine: &machine), .unlocked)
    XCTAssertEqual(
      fixture.lock.writeLock(thread: 3, context: 303, precedence: 6),
      .acquired)
    XCTAssertEqual(fixture.lock.unlockWrite(thread: 3), .unlocked)
  }

  /// A parked scoped conversion that wins through the scheduler edge runs
  /// its body as the continuous writer: the peer reader's release forwards
  /// exact write wake evidence for the conversion ticket, the machine's
  /// matched wake answer is truthful, and the deferred release after the
  /// body is the exclusive unlock of that same ownership.
  func testScopedUpgradeParkedConversionWinsThroughPeerRelease() throws {
    let fixture = try XCTUnwrap(RwFixture())
    var machine = BlockingMachine()
    machine.gateRwPark = true
    machine.rwEnds = [.woken]
    XCTAssertEqual(
      fixture.lock.readLockBlocking(
        thread: 2, context: 202, precedence: 5, machine: &machine), .acquired)

    let result = ResultBox<Int>()
    let group = DispatchGroup()
    let sharedMachine = machine
    DispatchQueue.global().async(group: group) {
      var machine = sharedMachine
      let scoped: BlockingScopedUpgradeResult<Int> = fixture.lock.withUpgradedWriteLockBlocking(
        thread: 1, context: 101, precedence: 4, machine: &machine
      ) {
        return 77
      }
      if case .completed(let value) = consume scoped {
        result.store(value)
      } else {
        result.store(-1)
      }
    }
    // The scope's conversion is parked behind the peer reader. Releasing the
    // peer hands writer ownership to the exact conversion ticket before the
    // machine's wake answer resumes it.
    XCTAssertEqual(machine.rwParked.wait(timeout: .now() + 2), .success)
    XCTAssertEqual(machine.rwParks.map(\.1), [.write])
    var mainMachine = machine
    XCTAssertEqual(fixture.lock.unlockReadBlocking(thread: 2, machine: &mainMachine), .handedOff)
    XCTAssertEqual(machine.rwWakes.last?.ticket, machine.rwParks[0].0)
    XCTAssertEqual(machine.rwWakes.last?.kind, .write)
    machine.rwResume.signal()
    XCTAssertEqual(group.wait(timeout: .now() + 2), .success)
    XCTAssertEqual(result.load(), 77)
    // Exclusive ownership is gone with the scope: admission wins immediately.
    XCTAssertEqual(
      fixture.lock.writeLock(thread: 3, context: 303, precedence: 6),
      .acquired)
    XCTAssertEqual(fixture.lock.unlockWrite(thread: 3), .unlocked)
  }

  /// Scheduler cancellation of a scoped conversion retracts only the
  /// conversion ticket in the primitive. The scoped composition still owes
  /// the proven intermediate read ownership its matching release: the exact
  /// evidence returns only after that release, the body never runs, and no
  /// reader record survives the scope.
  func testScopedUpgradeCancellationReleasesIntermediateReadAndRunsNoBody() throws {
    let fixture = try XCTUnwrap(RwFixture())
    var machine = BlockingMachine()
    machine.rwEnds = [.cancelled]
    XCTAssertEqual(
      fixture.lock.readLockBlocking(
        thread: 2, context: 202, precedence: 5, machine: &machine), .acquired)

    var bodyRuns = 0
    let result: BlockingScopedUpgradeResult<Int> = fixture.lock.withUpgradedWriteLockBlocking(
      thread: 1, context: 101, precedence: 4, machine: &machine
    ) {
      bodyRuns += 1
      return 0
    }
    switch consume result {
    case .completed:
      XCTFail("cancelled scoped conversion ran its body")
    case .upgradeCancelled:
      break
    default:
      XCTFail("conversion cancellation was reported as incorrect scoped evidence")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(machine.rwParks.map(\.1), [.write])
    // The scope's intermediate read ownership is already gone: once the peer
    // reader releases, exclusive admission wins immediately.
    XCTAssertEqual(fixture.lock.unlockReadBlocking(thread: 2, machine: &machine), .unlocked)
    XCTAssertEqual(
      fixture.lock.writeLock(thread: 3, context: 303, precedence: 6),
      .acquired)
    XCTAssertEqual(fixture.lock.unlockWrite(thread: 3), .unlocked)
  }

  /// Shared-admission refusal in a scoped upgrade is exact read-phase
  /// evidence: no ownership ever exists, no conversion is attempted and the
  /// body does not run. A reader blocked behind a writer that times out
  /// leaves the original writer as the only ownership to release.
  func testScopedUpgradeReadTimeoutRunsNoBodyAndAttemptsNoConversion() throws {
    let fixture = try XCTUnwrap(RwFixture())
    var machine = BlockingMachine()
    machine.rwEnds = [.timeout]
    XCTAssertEqual(
      fixture.lock.writeLock(thread: 1, context: 101, precedence: 4),
      .acquired)

    var bodyRuns = 0
    let result: BlockingScopedUpgradeResult<Int> = fixture.lock.withUpgradedWriteLockBlocking(
      thread: 2, context: 202, precedence: 7,
      deadline: 33, machine: &machine
    ) {
      bodyRuns += 1
      return 0
    }
    switch consume result {
    case .completed:
      XCTFail("read-timed-out scoped upgrade ran its body")
    case .readTimeout:
      break
    default:
      XCTFail("read admission timeout was reported as incorrect scoped evidence")
    }
    XCTAssertEqual(bodyRuns, 0)
    // Exactly one park, of read kind: conversion admission was never reached.
    XCTAssertEqual(machine.rwParks.map(\.1), [.read])
    XCTAssertEqual(fixture.lock.unlockWrite(thread: 1), .unlocked)
  }

  /// Fixed-storage exhaustion at shared admission is exact read-phase
  /// scoped evidence. With every reader slot active and every waiter slot
  /// occupied, the scope's admission can neither activate nor queue: no
  /// ownership exists, no conversion is attempted and the body does not run.
  func testScopedUpgradeReadFullRunsNoBodyAndAttemptsNoConversion() throws {
    let fixture = try XCTUnwrap(RwFixture(capacity: 1))
    var machine = BlockingMachine()
    XCTAssertEqual(
      fixture.lock.readLock(thread: 4, context: 404, precedence: 2),
      .acquired)
    guard case .queued(let ticket) = fixture.lock.readLock(thread: 5, context: 505, precedence: 3)
    else { return XCTFail("second reader did not queue behind full reader storage") }

    var bodyRuns = 0
    let result: BlockingScopedUpgradeResult<Int> = fixture.lock.withUpgradedWriteLockBlocking(
      thread: 1, context: 101, precedence: 4, machine: &machine
    ) {
      bodyRuns += 1
      return 0
    }
    switch consume result {
    case .completed:
      XCTFail("storage-exhausted scoped upgrade ran its body")
    case .readFull:
      break
    default:
      XCTFail("read storage exhaustion was reported as incorrect scoped evidence")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertTrue(machine.rwParks.isEmpty)
    XCTAssertTrue(fixture.lock.cancel(ticket))
    XCTAssertEqual(fixture.lock.unlockReadBlocking(thread: 4, machine: &machine), .unlocked)
  }

  /// Interrupt-safe scoped upgrade masks shared admission, conversion
  /// admission and the deferred exclusive release as independent short
  /// primitive edges. The body is outside every exact token interval.
  func testScopedUpgradeInterruptFormMasksPrimitiveEdgesOnly() throws {
    let fixture = try XCTUnwrap(RwFixture())
    var machine = BlockingMachine()
    let events = EventLog()
    var token: UInt64 = 0
    let mask: () -> UInt64 = {
      token += 1
      events.append("mask:\(token)")
      return token
    }
    let restore: (UInt64) -> Void = { events.append("restore:\($0)") }

    let result: BlockingScopedUpgradeResult<Int> = fixture.lock.withUpgradedWriteLockBlockingInterrupts(
      thread: 1, context: 101, precedence: 4,
      machine: &machine, mask: mask, restore: restore
    ) {
      events.append("body")
      return 11
    }
    switch consume result {
    case .completed(let value):
      XCTAssertEqual(value, 11)
    default:
      XCTFail("uncontended interrupt-scoped upgrade did not complete")
    }
    XCTAssertEqual(events.values, [
      "mask:1", "restore:1", "mask:2", "restore:2", "body", "mask:3", "restore:3",
    ])
  }

  /// A scoped downgrade observes shared ownership inside its body: a peer
  /// reader admitted from within the body wins immediately because the
  /// conversion edge has already atomically traded exclusive for shared
  /// ownership. The deferred release retires exactly that read ownership,
  /// including across a throwing body.
  func testScopedDowngradeReturnsValueAndBodyObservesSharedOwnership() throws {
    let fixture = try XCTUnwrap(RwFixture())
    var machine = BlockingMachine()

    let result: BlockingScopedLockResult<Int> = fixture.lock.withDowngradedReadLockBlocking(
      thread: 1, context: 101, precedence: 4, machine: &machine
    ) {
      // Inside the body the scope is a reader: peer shared admission is
      // immediate rather than queued behind a writer.
      XCTAssertEqual(
        fixture.lock.readLock(thread: 2, context: 202, precedence: 5),
        .acquired)
      return 31
    }
    switch consume result {
    case .completed(let value):
      XCTAssertEqual(value, 31)
    default:
      XCTFail("uncontended scoped downgrade did not complete")
    }
    XCTAssertEqual(fixture.lock.unlockReadBlocking(thread: 2, machine: &machine), .unlocked)
    XCTAssertEqual(
      fixture.lock.writeLock(thread: 3, context: 303, precedence: 6),
      .acquired)
    XCTAssertEqual(fixture.lock.unlockWrite(thread: 3), .unlocked)

    var bodyRuns = 0
    do {
      let throwing: BlockingScopedLockResult<Int> = try fixture.lock.withDowngradedReadLockBlocking(
        thread: 1, context: 101, precedence: 4, machine: &machine
      ) { () -> Int in
        bodyRuns += 1
        throw BlockingScopedFailure()
      }
      _ = consume throwing
      XCTFail("throwing scoped downgrade body returned normally")
    } catch {
      XCTAssertTrue(error is BlockingScopedFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(
      fixture.lock.writeLock(thread: 3, context: 303, precedence: 6),
      .acquired)
    XCTAssertEqual(fixture.lock.unlockWrite(thread: 3), .unlocked)
  }

  /// Readers already queued behind the scoped writer are activated by the
  /// downgrade edge inside the scope rather than after it: the conversion's
  /// same-edge reader batch is forwarded to the machine before the body
  /// starts, and the scope's own release joins the batch's ownership.
  func testScopedDowngradeActivatesQueuedReadersBeforeBody() throws {
    let fixture = try XCTUnwrap(RwFixture())
    var machine = BlockingMachine()
    machine.gateRwPark = true
    machine.rwEnds = [.woken]
    // A blocking writer holds the lock so the scope's exclusive admission
    // queues and parks, giving the test a deterministic interposition point
    // before the conversion edge.
    XCTAssertEqual(
      fixture.lock.writeLockBlocking(
        thread: 3, context: 303, precedence: 4, machine: &machine), .acquired)

    let result = ResultBox<Bool>()
    let group = DispatchGroup()
    let sharedMachine = machine
    DispatchQueue.global().async(group: group) {
      var machine = sharedMachine
      let wakes = sharedMachine
      var bodyWakes = 0
      let scoped: BlockingScopedLockResult<Int> = fixture.lock.withDowngradedReadLockBlocking(
        thread: 1, context: 101, precedence: 4, machine: &machine
      ) {
        bodyWakes = wakes.rwWakes.count
        return 7
      }
      if case .completed(let value) = consume scoped {
        result.store(value == 7 && bodyWakes >= 2)
      } else {
        result.store(false)
      }
    }
    // The scope's write admission is parked behind the blocking writer. A
    // reader arriving now queues behind the same writer, so it is still
    // queued when ownership reaches the scope.
    XCTAssertEqual(machine.rwParked.wait(timeout: .now() + 2), .success)
    XCTAssertEqual(machine.rwParks.map(\.1), [.write])
    guard case .queued = fixture.lock.readLock(thread: 2, context: 202, precedence: 5)
    else { return XCTFail("reader did not queue behind writer") }

    // Releasing the blocking writer hands exclusive ownership to the scope's
    // parked ticket by writer preference; the reader stays queued.
    var mainMachine = machine
    XCTAssertEqual(fixture.lock.unlockWriteBlocking(thread: 3, machine: &mainMachine), .handedOff)
    machine.rwResume.signal()
    XCTAssertEqual(group.wait(timeout: .now() + 2), .success)
    // The body observed both wake edges already published: the handoff wake
    // of its own admission and the reader batch activation of the conversion
    // edge, which the downgrade performs before the body starts.
    XCTAssertEqual(result.load(), true)
    XCTAssertEqual(machine.rwWakes.map(\.kind), [.write, .read])
    XCTAssertEqual(machine.rwWakes.last?.thread, 2)
    XCTAssertEqual(fixture.lock.unlockReadBlocking(thread: 2, machine: &mainMachine), .unlocked)
  }

  /// Exclusive-admission timeout in a scoped downgrade is exact admission
  /// evidence: no ownership exists, no conversion happens and the body does
  /// not run. The original writer remains the only ownership to release.
  func testScopedDowngradeWriteTimeoutRunsNoBody() throws {
    let fixture = try XCTUnwrap(RwFixture())
    var machine = BlockingMachine()
    machine.rwEnds = [.timeout]
    XCTAssertEqual(
      fixture.lock.writeLock(thread: 1, context: 101, precedence: 4),
      .acquired)

    var bodyRuns = 0
    let result: BlockingScopedLockResult<Int> = fixture.lock.withDowngradedReadLockBlocking(
      thread: 2, context: 202, precedence: 7,
      deadline: 33, machine: &machine
    ) {
      bodyRuns += 1
      return 0
    }
    switch consume result {
    case .completed:
      XCTFail("timed-out scoped downgrade ran its body")
    case .timeout:
      break
    default:
      XCTFail("write-admission timeout was reported as incorrect scoped evidence")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(machine.rwParks.map(\.1), [.write])
    XCTAssertEqual(fixture.lock.unlockWrite(thread: 1), .unlocked)
  }

  /// Interrupt-safe scoped downgrade masks exclusive admission, the atomic
  /// conversion edge and the deferred shared release as three independent
  /// exact token intervals; the body is outside all of them.
  func testScopedDowngradeInterruptFormMasksPrimitiveEdgesOnly() throws {
    let fixture = try XCTUnwrap(RwFixture())
    var machine = BlockingMachine()
    let events = EventLog()
    var token: UInt64 = 0
    let mask: () -> UInt64 = {
      token += 1
      events.append("mask:\(token)")
      return token
    }
    let restore: (UInt64) -> Void = { events.append("restore:\($0)") }

    let result: BlockingScopedLockResult<Int> = fixture.lock.withDowngradedReadLockBlockingInterrupts(
      thread: 1, context: 101, precedence: 4,
      machine: &machine, mask: mask, restore: restore
    ) {
      events.append("body")
      return 13
    }
    switch consume result {
    case .completed(let value):
      XCTAssertEqual(value, 13)
    default:
      XCTFail("uncontended interrupt-scoped downgrade did not complete")
    }
    XCTAssertEqual(events.values, [
      "mask:1", "restore:1", "mask:2", "restore:2", "body", "mask:3", "restore:3",
    ])
  }

  /// The blocking adapter passes the caller's architecture relaxation hint
  /// into the primitive's internal state gate rather than treating queued
  /// reader-writer ownership as spin waiting. Holding the gate inside direct
  /// wake publication makes the race exact: the blocking admission can enter
  /// only after its pause runs, after which the scripted machine's immediate
  /// wake answer is deliberately retracted with the still-queued primitive
  /// ticket during cleanup.
  func testRwBlockingPassesArchitecturePauseThroughStateGate() throws {
    let fixture = try XCTUnwrap(RwFixture())
    XCTAssertEqual(fixture.lock.readLock(thread: 1, context: 101, precedence: 4), .acquired)
    guard case .queued = fixture.lock.writeLock(thread: 2, context: 202, precedence: 8)
    else { return XCTFail("writer did not queue") }

    let pauses = Atomic<Int>(0)
    let machine = BlockingMachine()
    let sharedMachine = machine
    let result = ResultBox<BlockingAcquireEnd>()
    let group = DispatchGroup()

    var observedPauseInsideGate = false
    XCTAssertEqual(
      fixture.lock.unlockRead(thread: 1) { _ in
        DispatchQueue.global().async(group: group) {
          var machine = sharedMachine
          result.store(fixture.lock.readLockBlocking(
            thread: 3, context: 303, precedence: 6,
            pause: { pauses.wrappingAdd(1, ordering: .relaxed) },
            machine: &machine))
        }
        var spins = 0
        while pauses.load(ordering: .relaxed) == 0, spins < 200_000_000 {
          spins += 1
        }
        observedPauseInsideGate = pauses.load(ordering: .relaxed) != 0
      },
      .handedOff)
    XCTAssertEqual(group.wait(timeout: .now() + 2), .success)
    XCTAssertEqual(result.load(), .acquired)
    XCTAssertTrue(observedPauseInsideGate)
    XCTAssertGreaterThan(pauses.load(ordering: .relaxed), 0)

    XCTAssertEqual(machine.rwParks.count, 1)
    XCTAssertTrue(fixture.lock.cancel(machine.rwParks[0].0))
    XCTAssertEqual(fixture.lock.unlockWrite(thread: 2), .unlocked)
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

  /// Immediate blocking upgrade is continuous ownership and therefore never
  /// parks. The machine receives the exact post-conversion inheritance
  /// publication, after which the caller is released as a writer.
  func testRwUpgradeBlockingImmediateConversionNeverParks() throws {
    let fixture = try XCTUnwrap(RwFixture())
    var machine = BlockingMachine()
    XCTAssertEqual(
      fixture.lock.readLockBlocking(
        thread: 1, context: 101, precedence: 4, machine: &machine), .acquired)
    guard case .queued = fixture.lock.writeLock(thread: 2, context: 202, precedence: 8)
    else { return XCTFail("writer did not queue") }

    XCTAssertEqual(
      fixture.lock.upgradeReadBlocking(thread: 1, machine: &machine), .acquired)
    XCTAssertTrue(machine.rwParks.isEmpty)
    XCTAssertEqual(machine.rwPublications.last,
      RwOwnerState(
        thread: 1, context: 101, basePrecedence: 4,
        inheritedContext: 202, inheritedPrecedence: 8))
    XCTAssertEqual(fixture.lock.unlockWriteBlocking(thread: 1, machine: &machine), .handedOff)
    XCTAssertEqual(machine.rwWakes.last?.thread, 2)
    XCTAssertEqual(fixture.lock.unlockWriteBlocking(thread: 2, machine: &machine), .unlocked)
  }

  /// Conversion timeout retracts only the conversion ticket. It is not loss
  /// of the ownership with which the thread entered upgrade: the caller can
  /// still release as a reader, and the machine observes the inheritance
  /// restoration generated by cancellation.
  func testRwUpgradeBlockingTimeoutRetainsReadOwnership() throws {
    let fixture = try XCTUnwrap(RwFixture())
    var machine = BlockingMachine()
    machine.rwEnds = [.timeout]
    XCTAssertEqual(
      fixture.lock.readLockBlocking(
        thread: 1, context: 101, precedence: 4, machine: &machine), .acquired)
    XCTAssertEqual(
      fixture.lock.readLockBlocking(
        thread: 2, context: 202, precedence: 5, machine: &machine), .acquired)

    XCTAssertEqual(
      fixture.lock.upgradeReadBlocking(
        thread: 1, deadline: 33, machine: &machine), .timeout)
    XCTAssertEqual(machine.rwParks.map(\.1), [.write])
    XCTAssertEqual(machine.rwPublications.map(\.thread), [1, 2])
    XCTAssertEqual(machine.rwPublications.map(\.inheritedPrecedence), [4, 5])
    XCTAssertEqual(fixture.lock.unlockReadBlocking(thread: 1, machine: &machine), .unlocked)
    XCTAssertEqual(fixture.lock.unlockReadBlocking(thread: 2, machine: &machine), .unlocked)
  }

  /// Scheduler cancellation has the same conversion-specific ownership rule
  /// as timeout: it retracts the conversion ticket when it wins and leaves
  /// the caller's active read ownership releasable through the read path.
  func testRwUpgradeBlockingCancellationRetainsReadOwnership() throws {
    let fixture = try XCTUnwrap(RwFixture())
    var machine = BlockingMachine()
    machine.rwEnds = [.cancelled]
    XCTAssertEqual(fixture.lock.readLock(thread: 1, context: 101, precedence: 4), .acquired)
    XCTAssertEqual(fixture.lock.readLock(thread: 2, context: 202, precedence: 5), .acquired)
    XCTAssertEqual(
      fixture.lock.upgradeReadBlocking(thread: 1, machine: &machine), .cancelled)
    XCTAssertEqual(machine.rwParks.map(\.1), [.write])
    XCTAssertEqual(fixture.lock.unlockReadBlocking(thread: 1, machine: &machine), .unlocked)
    XCTAssertEqual(fixture.lock.unlockReadBlocking(thread: 2, machine: &machine), .unlocked)
  }

  /// Interrupt-safe conversion masks only primitive admission and
  /// cancellation edges. Donation and inheritance publication are inside the
  /// corresponding masks because the primitive serializes them there, while
  /// the scheduler park is outside both mask/restore pairs.
  func testRwUpgradeBlockingInterruptsMaskPrimitiveEdgesButNotPark() throws {
    let fixture = try XCTUnwrap(RwFixture())
    var machine = BlockingMachine()
    machine.rwEnds = [.timeout]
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
    XCTAssertEqual(fixture.lock.readLock(thread: 1, context: 101, precedence: 9), .acquired)
    XCTAssertEqual(fixture.lock.readLock(thread: 2, context: 202, precedence: 4), .acquired)

    XCTAssertEqual(
      fixture.lock.upgradeReadBlockingInterrupts(
        thread: 1, deadline: 44, machine: &machine,
        mask: mask, restore: restore),
      .timeout)
    XCTAssertEqual(events.values, [
      "mask:1", "donateRw", "restore:1",
      "parkRw",
      "mask:2", "publishRw", "publishRw", "restore:2",
    ])
    XCTAssertEqual(fixture.lock.unlockRead(thread: 1), .unlocked)
    XCTAssertEqual(fixture.lock.unlockRead(thread: 2), .unlocked)
  }

  /// The blocking adapter preserves the primitive's deadlock refusal as a
  /// first-class outcome rather than collapsing it into invalid input or
  /// contention a caller cannot distinguish.
  func testRwUpgradeBlockingReportsCompetingConversionExactly() throws {
    let fixture = try XCTUnwrap(RwFixture())
    var machine = BlockingMachine()
    XCTAssertEqual(
      fixture.lock.readLockBlocking(
        thread: 1, context: 101, precedence: 4, machine: &machine), .acquired)
    XCTAssertEqual(
      fixture.lock.readLockBlocking(
        thread: 2, context: 202, precedence: 5, machine: &machine), .acquired)
    var ticket: RwTicket?
    guard case .queued(let queued) = fixture.lock.upgradeRead(thread: 1)
    else { return XCTFail("first conversion did not queue") }
    ticket = queued

    XCTAssertEqual(
      fixture.lock.upgradeReadBlocking(thread: 2, machine: &machine),
      .upgradeContended)
    XCTAssertTrue(machine.rwParks.isEmpty)
    XCTAssertTrue(fixture.lock.cancel(ticket!))
    XCTAssertEqual(fixture.lock.unlockReadBlocking(thread: 1, machine: &machine), .unlocked)
    XCTAssertEqual(fixture.lock.unlockReadBlocking(thread: 2, machine: &machine), .unlocked)
  }

  /// A real scheduler-edge conversion race: the upgrading thread is already
  /// parked when its final peer releases. The release forwards write wake
  /// evidence for exactly the parked conversion ticket, and the resumed
  /// adapter finishes as the continuous writer rather than re-acquiring.
  func testRwUpgradeBlockingRacesPeerDrainAcrossSchedulerEdge() throws {
    let fixture = try XCTUnwrap(RwFixture())
    var machine = BlockingMachine()
    machine.gateRwPark = true
    machine.rwEnds = [.woken]
    XCTAssertEqual(
      fixture.lock.readLockBlocking(
        thread: 1, context: 101, precedence: 4, machine: &machine), .acquired)
    XCTAssertEqual(
      fixture.lock.readLockBlocking(
        thread: 2, context: 202, precedence: 5, machine: &machine), .acquired)

    let result = ResultBox<BlockingUpgradeEnd>()
    let group = DispatchGroup()
    let sharedMachine = machine
    DispatchQueue.global().async(group: group) {
      var machine = sharedMachine
      result.store(fixture.lock.upgradeReadBlocking(thread: 1, machine: &machine))
    }
    XCTAssertEqual(machine.rwParked.wait(timeout: .now() + 2), .success)
    XCTAssertEqual(machine.rwParks.map(\.1), [.write])

    var mainMachine = machine
    XCTAssertEqual(
      fixture.lock.unlockReadBlocking(thread: 2, machine: &mainMachine), .handedOff)
    XCTAssertEqual(machine.rwWakes.last?.ticket, machine.rwParks[0].0)
    XCTAssertEqual(machine.rwWakes.last?.kind, .write)
    machine.rwResume.signal()
    XCTAssertEqual(group.wait(timeout: .now() + 2), .success)
    XCTAssertEqual(result.load(), .acquired)
    XCTAssertEqual(fixture.lock.unlockWriteBlocking(thread: 1, machine: &mainMachine), .unlocked)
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

  /// A scoped wait observation runs its body only after the exact wake edge
  /// wins. Exclusion, timeout and invalid admission are precise refusal
  /// evidence and never manufacture a body execution.
  func testScopedWaitRunsBodyOnlyAfterExactWake() throws {
    let fixture = try XCTUnwrap(WaitFixture())
    var machine = BlockingMachine()
    var bodyRuns = 0
    var wakeOnPark = true
    machine.waitParkAction = {
      guard wakeOnPark else { return }
      wakeOnPark = false
      var wakes: [WaitWake] = []
      XCTAssertEqual(fixture.queue.wake(count: 1) { wakes.append($0) }, 1)
      XCTAssertEqual(wakes.count, 1)
    }

    let result: BlockingScopedWaitResult<Int> = fixture.queue.withWaitBlocking(
      thread: 1, context: 101, machine: &machine
    ) {
      bodyRuns += 1
      return 42
    }
    guard case .woken(let value) = consume result else {
      return XCTFail("scoped wait did not preserve woken evidence")
    }
    XCTAssertEqual(value, 42)
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(machine.waitParks.count, 1)

    let excluded: BlockingScopedWaitResult<Int> = fixture.queue.withWaitUnlessBlocking(
      thread: 2, context: 102, machine: &machine, exclude: { true }
    ) {
      bodyRuns += 1
      return 0
    }
    guard case .excluded = consume excluded else {
      return XCTFail("satisfied exclusion did not refuse the scoped body")
    }
    XCTAssertEqual(machine.waitParks.count, 1)

    machine.waitEnds = [.timeout]
    let timedOut: BlockingScopedWaitResult<Int> = fixture.queue.withWaitUnlessBlocking(
      thread: 3, context: 103, deadline: 9, machine: &machine, exclude: { false }
    ) {
      bodyRuns += 1
      return 0
    }
    guard case .timeout = consume timedOut else {
      return XCTFail("timeout did not preserve exact scoped refusal evidence")
    }

    let invalid: BlockingScopedWaitResult<Int> = fixture.queue.withWaitBlocking(
      thread: 0, context: 104, machine: &machine
    ) {
      bodyRuns += 1
      return 0
    }
    guard case .invalid = consume invalid else {
      return XCTFail("zero-thread scoped wait was not invalid")
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(fixture.queue.queuedCount(), 0)
  }

  /// A throwing observation body escapes after exactly-once wait completion;
  /// the scope synthesizes no replacement waiter that could reorder unrelated
  /// FIFO demand.
  func testScopedWaitThrowingBodyPerformsNoCompensatingRequeue() throws {
    let fixture = try XCTUnwrap(WaitFixture())
    var machine = BlockingMachine()
    machine.waitParkAction = {
      _ = fixture.queue.wake(count: 1) { _ in }
    }
    var bodyRuns = 0

    do {
      let throwing: BlockingScopedWaitResult<Int> = try fixture.queue.withWaitBlocking(
        thread: 1, context: 101, machine: &machine
      ) { () -> Int in
        bodyRuns += 1
        throw BlockingScopedFailure()
      }
      _ = consume throwing
      XCTFail("throwing scoped wait body returned normally")
    } catch {
      XCTAssertTrue(error is BlockingScopedFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(machine.waitParks.count, 1)
    XCTAssertEqual(fixture.queue.queuedCount(), 0)
  }

  /// Interrupt-safe scoped waiting masks queue admission but neither the
  /// scheduler park nor the arbitrary body. The exact token is restored
  /// before body execution.
  func testScopedWaitInterruptsMaskAdmissionButNotBody() throws {
    let fixture = try XCTUnwrap(WaitFixture())
    var machine = BlockingMachine()
    machine.waitParkAction = {
      _ = fixture.queue.wake(count: 1) { _ in }
    }
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 19
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let result: BlockingScopedWaitResult<Int> = fixture.queue.withWaitBlockingInterrupts(
      thread: 1, context: 101, machine: &machine, mask: mask, restore: restore
    ) {
      events.append("body")
      return 8
    }
    guard case .woken(let value) = consume result else {
      return XCTFail("masked scoped wait did not complete")
    }
    XCTAssertEqual(value, 8)
    XCTAssertEqual(events, ["mask", "restore:19", "body"])
    XCTAssertEqual(machine.waitParks.count, 1)
  }

  /// A satisfying edge sample never parks; the scoped body receives the
  /// frozen sample after exact satisfaction. Timed pre-commit timeout and
  /// invalid input run no body.
  func testScopedEdgeWaitSampleBodyAndRefusals() throws {
    let fixture = try XCTUnwrap(EdgeFixture())
    var machine = BlockingMachine()
    var bodyRuns = 0

    let result: BlockingScopedEdgeWaitResult<Int> = fixture.queue.pointee.withWaitBlocking(
      thread: 1, context: 101, machine: &machine, sample: { 0x66 }
    ) { snapshot in
      bodyRuns += 1
      XCTAssertEqual(snapshot, 0x66)
      return Int(snapshot) + 1
    }
    guard case .satisfied(let value, snapshot: let snapshot) = consume result else {
      return XCTFail("scoped edge sample did not satisfy")
    }
    XCTAssertEqual(snapshot, 0x66)
    XCTAssertEqual(value, 0x67)
    XCTAssertTrue(machine.edgeParks.isEmpty)

    let timedOut: BlockingScopedEdgeWaitResult<Int> =
      fixture.queue.pointee.withTimedWaitBlocking(
        thread: 2, context: 102, deadline: 10, machine: &machine,
        now: { 20 }, sample: { nil }
      ) { snapshot in
        bodyRuns += 1
        return Int(snapshot)
      }
    guard case .timeout = consume timedOut else {
      return XCTFail("timed scoped edge wait did not preserve timeout evidence")
    }

    let invalid: BlockingScopedEdgeWaitResult<Int> = fixture.queue.pointee.withWaitBlocking(
      thread: 0, context: 103, machine: &machine, sample: { nil }
    ) { snapshot in
      bodyRuns += 1
      return Int(snapshot)
    }
    guard case .invalid = consume invalid else {
      return XCTFail("zero-thread scoped edge wait was not invalid")
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(fixture.queue.pointee.queuedCount(), 0)
  }

  /// A queued scoped edge wait consumes its winning wake before the body
  /// starts. The body receives the frozen publication snapshot and the fixed
  /// slot is already reusable.
  func testScopedEdgeWaitConsumesWinningWakeBeforeBody() throws {
    let fixture = try XCTUnwrap(EdgeFixture())
    var machine = BlockingMachine()
    var published: UInt32 = 0
    machine.edgeParkAction = {
      var wakes: [EdgeWake] = []
      published = fixture.queue.pointee.wake(count: 1, snapshot: 0x5A) { wakes.append($0) }
      XCTAssertEqual(wakes.count, 1)
    }

    let result: BlockingScopedEdgeWaitResult<Int> = fixture.queue.pointee.withWaitBlocking(
      thread: 1, context: 101, machine: &machine, sample: { nil }
    ) { snapshot in
      XCTAssertEqual(snapshot, 0x5A)
      XCTAssertEqual(fixture.queue.pointee.queuedCount(), 0)
      return Int(snapshot) + 1
    }
    guard case .satisfied(let value, snapshot: let snapshot) = consume result else {
      return XCTFail("scoped queued edge wait did not satisfy")
    }
    XCTAssertEqual(published, 1)
    XCTAssertEqual(snapshot, 0x5A)
    XCTAssertEqual(value, 0x5B)
    XCTAssertEqual(machine.edgeParks.count, 1)
    XCTAssertNil(fixture.queue.pointee.wakeSnapshot(machine.edgeParks[0]))
  }

  /// A throwing edge-observation body still owns the exactly-once consumed
  /// snapshot; the scope performs no synthetic republication that could
  /// duplicate the edge for unrelated waiters.
  func testScopedEdgeWaitThrowingBodyDoesNotRepublish() throws {
    let fixture = try XCTUnwrap(EdgeFixture())
    var machine = BlockingMachine()
    machine.edgeParkAction = {
      _ = fixture.queue.pointee.wake(count: 1, snapshot: 0x71) { _ in }
    }
    var bodyRuns = 0

    do {
      let throwing: BlockingScopedEdgeWaitResult<Int> =
        try fixture.queue.pointee.withWaitBlocking(
          thread: 1, context: 101, machine: &machine, sample: { nil }
        ) { snapshot -> Int in
          bodyRuns += 1
          XCTAssertEqual(snapshot, 0x71)
          throw BlockingScopedFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped edge wait body returned normally")
    } catch {
      XCTAssertTrue(error is BlockingScopedFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(fixture.queue.pointee.queuedCount(), 0)
    XCTAssertEqual(machine.edgeParks.count, 1)
    XCTAssertNil(fixture.queue.pointee.wakeSnapshot(machine.edgeParks[0]))
  }

  /// Interrupt-safe scoped edge observation keeps the sample and consumption
  /// inside primitive masked edges but restores the exact token before the
  /// arbitrary body runs.
  func testScopedEdgeWaitInterruptsRestoreBeforeBody() throws {
    let fixture = try XCTUnwrap(EdgeFixture())
    var machine = BlockingMachine()
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 27
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let result: BlockingScopedEdgeWaitResult<Int> =
      fixture.queue.pointee.withWaitBlockingInterrupts(
        thread: 1, context: 101, machine: &machine,
        mask: mask, restore: restore, sample: { 0x33 }
      ) { snapshot in
        events.append("body")
        return Int(snapshot)
      }
    guard case .satisfied(let value, snapshot: 0x33) = consume result else {
      return XCTFail("masked scoped edge wait did not satisfy")
    }
    XCTAssertEqual(value, 0x33)
    XCTAssertEqual(events, ["mask", "restore:27", "body"])
    XCTAssertTrue(machine.edgeParks.isEmpty)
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

  /// A scoped completion observation runs its body only after the exact
  /// permanent-completion edge. Timeout and invalid admission are precise
  /// refusal evidence and never manufacture a body execution.
  func testScopedCompletionWaitRunsBodyOnlyAfterCompletion() throws {
    let fixture = try XCTUnwrap(CompletionFixture())
    var machine = BlockingMachine()
    var bodyRuns = 0
    var completeOnPark = true
    machine.waitParkAction = {
      guard completeOnPark else { return }
      completeOnPark = false
      XCTAssertEqual(fixture.completion.completeOnce(ready: { _ in }), .completed(grants: 1))
    }

    let result: BlockingScopedCompletionWaitResult<Int> =
      fixture.completion.withWaitBlocking(thread: 1, context: 101, machine: &machine) {
        bodyRuns += 1
        XCTAssertTrue(fixture.completion.isComplete())
        return 42
      }
    guard case .complete(let value) = consume result else {
      return XCTFail("scoped completion wait did not preserve completion evidence")
    }
    XCTAssertEqual(value, 42)
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(machine.waitParks.count, 1)

    machine.waitEnds = [.timeout]
    let timedOut: BlockingScopedCompletionWaitResult<Int> =
      fixture.completion.withWaitBlocking(
        thread: 2, context: 102, deadline: 9, machine: &machine
      ) {
        bodyRuns += 1
        return 0
      }
    guard case .complete = consume timedOut else {
      return XCTFail("permanent completion must win over later timeout input")
    }
    XCTAssertEqual(bodyRuns, 2)

    let incomplete = try XCTUnwrap(CompletionFixture())
    machine.waitEnds = [.timeout]
    let refused: BlockingScopedCompletionWaitResult<Int> =
      incomplete.completion.withWaitBlocking(
        thread: 3, context: 103, deadline: 9, machine: &machine
      ) {
        bodyRuns += 1
        return 0
      }
    guard case .timeout = consume refused else {
      return XCTFail("timeout did not preserve exact scoped refusal evidence")
    }

    let invalid: BlockingScopedCompletionWaitResult<Int> =
      incomplete.completion.withWaitBlocking(thread: 0, context: 104, machine: &machine) {
        bodyRuns += 1
        return 0
      }
    guard case .invalid = consume invalid else {
      return XCTFail("zero-thread scoped completion wait was not invalid")
    }
    XCTAssertEqual(bodyRuns, 2)
  }

  /// A throwing completion-observation body escapes after exactly-once wait
  /// resolution; the scope synthesizes no replacement waiter or completion
  /// state mutation.
  func testScopedCompletionWaitThrowingBodyPerformsNoCompensation() throws {
    let fixture = try XCTUnwrap(CompletionFixture())
    var machine = BlockingMachine()
    machine.waitParkAction = {
      _ = fixture.completion.completeOnce(ready: { _ in })
    }
    var bodyRuns = 0

    do {
      let throwing: BlockingScopedCompletionWaitResult<Int> =
        try fixture.completion.withWaitBlocking(thread: 1, context: 101, machine: &machine) { () -> Int in
          bodyRuns += 1
          throw BlockingScopedFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped completion observation returned normally")
    } catch {
      XCTAssertTrue(error is BlockingScopedFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(machine.waitParks.count, 1)
    XCTAssertTrue(fixture.completion.isComplete())
  }

  /// Interrupt-safe scoped completion observation masks admission but not
  /// the scheduler park or arbitrary body; the exact token is restored
  /// before body execution.
  func testScopedCompletionWaitInterruptsMaskAdmissionButNotBody() throws {
    let fixture = try XCTUnwrap(CompletionFixture())
    var machine = BlockingMachine()
    machine.waitParkAction = {
      _ = fixture.completion.completeOnce(ready: { _ in })
    }
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 23
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let result: BlockingScopedCompletionWaitResult<Int> =
      fixture.completion.withWaitBlockingInterrupts(
        thread: 1, context: 101, machine: &machine, mask: mask, restore: restore
      ) {
        events.append("body")
        return 8
      }
    guard case .complete(let value) = consume result else {
      return XCTFail("masked scoped completion wait did not complete")
    }
    XCTAssertEqual(value, 8)
    XCTAssertEqual(events, ["mask", "restore:23", "body"])
    XCTAssertEqual(machine.waitParks.count, 1)
  }

  /// Exactly-once completion publication distinguishes the winning permanent
  /// edge from a repeat. Only the winner forwards the FIFO batch that was
  /// committed when publication became visible.
  func testCompleteOnceBlockingReportsWinnerAndRepeatsWithoutStateAccess() throws {
    let fixture = try XCTUnwrap(CompletionFixture(capacity: 2))
    for thread in UInt64(1)...UInt64(2) {
      guard case .queued = fixture.completion.wait(thread: thread, context: 700 + thread) else {
        return XCTFail("completion waiter \(thread) did not queue")
      }
    }
    var machine = BlockingMachine()

    XCTAssertEqual(
      fixture.completion.completeOnceBlocking(machine: &machine),
      .completed(grants: 2))
    XCTAssertEqual(machine.waitWakes.map(\.thread), [1, 2])
    XCTAssertEqual(machine.waitWakes.map(\.context), [701, 702])
    XCTAssertEqual(
      fixture.completion.completeOnceBlocking(machine: &machine), .alreadyComplete)
    XCTAssertEqual(machine.waitWakes.count, 2)
    XCTAssertEqual(fixture.completion.completeBlocking(machine: &machine), 0)
    XCTAssertEqual(machine.waitWakes.count, 2)

    let legacyFirst = try XCTUnwrap(CompletionFixture(capacity: 1))
    guard case .queued = legacyFirst.completion.wait(thread: 3, context: 720) else {
      return XCTFail("legacy completion waiter did not queue")
    }
    XCTAssertEqual(legacyFirst.completion.completeBlocking(machine: &machine), 1)
    XCTAssertEqual(machine.waitWakes.last?.thread, 3)
    XCTAssertEqual(
      legacyFirst.completion.completeOnceBlocking(machine: &machine), .alreadyComplete)
  }

  /// A scoped completion runs its body before publication and pairs a normal
  /// result with exact winner evidence. Every waiter released by the
  /// permanent edge reaches the scheduler machine before the scoped result.
  func testScopedCompletionPublishesAfterBodyAndForwardsFifoBatch() throws {
    let fixture = try XCTUnwrap(CompletionFixture(capacity: 2))
    for thread in UInt64(1)...UInt64(2) {
      guard case .queued = fixture.completion.wait(thread: thread, context: 710 + thread) else {
        return XCTFail("completion waiter \(thread) did not queue")
      }
    }
    var machine = BlockingMachine()

    let result: BlockingScopedCompletionResult<Int> =
      fixture.completion.withCompletionBlocking(machine: &machine) {
        XCTAssertFalse(fixture.completion.isComplete())
        return 31
      }
    guard case .completed(let value, grants: let grants) = consume result else {
      return XCTFail("scoped completion did not preserve winner evidence")
    }
    XCTAssertEqual(value, 31)
    XCTAssertEqual(grants, 2)
    XCTAssertEqual(machine.waitWakes.map(\.thread), [1, 2])
    XCTAssertEqual(machine.waitWakes.map(\.context), [711, 712])
    XCTAssertTrue(fixture.completion.isComplete())
  }

  /// A throwing scoped body still terminates the represented operation. A
  /// later normal scope carries exact already-complete evidence rather than
  /// manufacturing a second drain or wake batch.
  func testScopedCompletionPublishesAcrossThrowAndRepeatsExactlyOnce() throws {
    let fixture = try XCTUnwrap(CompletionFixture(capacity: 1))
    var machine = BlockingMachine()

    var throwingBodyRuns = 0
    do {
      let throwing: BlockingScopedCompletionResult<Int> =
        try fixture.completion.withCompletionBlocking(machine: &machine) { () -> Int in
          throwingBodyRuns += 1
          throw BlockingScopedFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped completion body returned normally")
    } catch {
      XCTAssertTrue(error is BlockingScopedFailure)
    }
    XCTAssertEqual(throwingBodyRuns, 1)
    XCTAssertTrue(fixture.completion.isComplete())
    XCTAssertTrue(machine.waitWakes.isEmpty)

    var repeatBodyRuns = 0
    let result: BlockingScopedCompletionResult<Int> =
      fixture.completion.withCompletionBlocking(machine: &machine) {
        repeatBodyRuns += 1
        XCTAssertTrue(fixture.completion.isComplete())
        return 9
      }
    guard case .alreadyComplete(let value) = consume result else {
      return XCTFail("repeated scoped completion did not preserve exact evidence")
    }
    XCTAssertEqual(value, 9)
    XCTAssertEqual(repeatBodyRuns, 1)
    XCTAssertTrue(machine.waitWakes.isEmpty)
  }

  /// The interrupt-safe scoped completion keeps the arbitrary body outside
  /// the architecture mask. A winning publication uses one mask pair for the
  /// queue drain even when no waiter exists; the throwing path performs the
  /// same deferred publication before its error escapes.
  func testScopedCompletionInterruptsMaskPublicationDrainOnly() throws {
    let fixture = try XCTUnwrap(CompletionFixture(capacity: 1))
    var machine = BlockingMachine()
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 63
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let result: BlockingScopedCompletionResult<Int> =
      fixture.completion.withCompletionBlockingInterrupts(
        machine: &machine, mask: mask, restore: restore
      ) {
        XCTAssertTrue(events.isEmpty)
        return 12
      }
    guard case .completed(let value, grants: let grants) = consume result else {
      return XCTFail("masked scoped completion did not win publication")
    }
    XCTAssertEqual(value, 12)
    XCTAssertEqual(grants, 0)
    XCTAssertEqual(events, ["mask", "restore:63"])

    let throwingFixture = try XCTUnwrap(CompletionFixture(capacity: 1))
    events.removeAll()
    do {
      let throwing: BlockingScopedCompletionResult<Void> =
        try throwingFixture.completion.withCompletionBlockingInterrupts(
          machine: &machine, mask: mask, restore: restore
        ) {
          XCTAssertTrue(events.isEmpty)
          throw BlockingScopedFailure()
        }
      _ = consume throwing
      XCTFail("throwing masked scoped completion returned normally")
    } catch {
      XCTAssertTrue(error is BlockingScopedFailure)
    }
    XCTAssertEqual(events, ["mask", "restore:63"])
    XCTAssertTrue(throwingFixture.completion.isComplete())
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

  /// A scoped wait-queue wake publication pairs the body result with exact
  /// FIFO wake evidence on normal return. The body runs before publication
  /// and every woken waiter's frozen exact-ticket evidence reaches the
  /// scheduler machine inside the publication edge before the result
  /// escapes.
  func testScopedWakeReturnsEvidenceAndExactFifoOrder() throws {
    let fixture = try XCTUnwrap(WaitFixture())
    var machine = BlockingMachine()
    for thread in UInt64(1)...UInt64(3) {
      XCTAssertNotNil(fixture.queue.prepare(thread: thread, context: 100 + thread))
    }

    // The machine is a class: a second reference is the same object without
    // overlapping the inout access the publication edge uses.
    let machineRead = machine
    let result: BlockingScopedWakeResult<Int> = fixture.queue.withWakeBlocking(
      count: 2, machine: &machine
    ) {
      XCTAssertTrue(machineRead.waitWakes.isEmpty)
      XCTAssertEqual(fixture.queue.queuedCount(), 3)
      return 17
    }
    guard case .woken(let value, count: let count) = consume result else {
      return XCTFail("scoped wake did not preserve publication evidence")
    }
    XCTAssertEqual(value, 17)
    XCTAssertEqual(count, 2)
    XCTAssertEqual(machine.waitWakes.map(\.thread), [1, 2])
    XCTAssertEqual(machine.waitWakes.map(\.context), [101, 102])
    XCTAssertEqual(fixture.queue.queuedCount(), 1)
  }

  /// A scoped wake over an empty queue is the primitive's complete empty
  /// publication: the body still runs exactly once and the zero count is
  /// exact evidence. A caller-selected zero count is the primitive's valid
  /// wake-nobody spelling, not a refusal, so the body runs once there too.
  func testScopedWakeEmptyAndZeroCountAreExactEmptyPublications() throws {
    let fixture = try XCTUnwrap(WaitFixture())
    var machine = BlockingMachine()

    var bodyRuns = 0
    let empty: BlockingScopedWakeResult<Int> = fixture.queue.withWakeBlocking(
      count: 1, machine: &machine
    ) {
      bodyRuns += 1
      return 5
    }
    guard case .woken(let emptyValue, count: 0) = consume empty else {
      return XCTFail("empty scoped wake was not exact zero evidence")
    }
    XCTAssertEqual(emptyValue, 5)

    XCTAssertNotNil(fixture.queue.prepare(thread: 1, context: 101))
    let zero: BlockingScopedWakeResult<Int> = fixture.queue.withWakeBlocking(
      count: 0, machine: &machine
    ) {
      bodyRuns += 1
      return 6
    }
    guard case .woken(let zeroValue, count: 0) = consume zero else {
      return XCTFail("zero-count scoped wake was not exact zero evidence")
    }
    XCTAssertEqual(zeroValue, 6)
    XCTAssertEqual(bodyRuns, 2)
    XCTAssertTrue(machine.waitWakes.isEmpty)
    XCTAssertEqual(fixture.queue.queuedCount(), 1)
    XCTAssertEqual(fixture.queue.wakeBlocking(count: .max, machine: &machine), 1)
  }

  /// A throwing scoped producer still performs exactly one wake publication
  /// before the error escapes: the parked owners are released whether the
  /// fallible machine work succeeded or not, and no compensation edge exists.
  func testScopedWakePublishesAcrossThrow() throws {
    let fixture = try XCTUnwrap(WaitFixture())
    var machine = BlockingMachine()
    XCTAssertNotNil(fixture.queue.prepare(thread: 1, context: 101))
    XCTAssertNotNil(fixture.queue.prepare(thread: 2, context: 102))

    var bodyRuns = 0
    do {
      let throwing: BlockingScopedWakeResult<Int> = try fixture.queue.withWakeBlocking(
        count: .max, machine: &machine
      ) { () -> Int in
        bodyRuns += 1
        throw BlockingScopedFailure()
      }
      _ = consume throwing
      XCTFail("throwing scoped wake returned normally")
    } catch {
      XCTAssertTrue(error is BlockingScopedFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(machine.waitWakes.map(\.thread), [1, 2])
    XCTAssertEqual(fixture.queue.queuedCount(), 0)
  }

  /// The interrupt-safe scoped wake keeps the body outside the architecture
  /// mask and uses one mask/restore pair for the complete queue-gated FIFO
  /// drain, including in-gate scheduler forwarding.
  func testScopedWakeInterruptsMasksQueueGateOnly() throws {
    let fixture = try XCTUnwrap(WaitFixture())
    var machine = BlockingMachine()
    XCTAssertNotNil(fixture.queue.prepare(thread: 1, context: 101))

    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 41
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let result: BlockingScopedWakeResult<Int> = fixture.queue.withWakeBlockingInterrupts(
      count: 1, machine: &machine, mask: mask, restore: restore
    ) {
      XCTAssertTrue(events.isEmpty)
      return 6
    }
    guard case .woken(let value, count: 1) = consume result else {
      return XCTFail("masked scoped wake did not preserve wake evidence")
    }
    XCTAssertEqual(value, 6)
    XCTAssertEqual(events, ["mask", "restore:41"])
    XCTAssertEqual(machine.waitWakes.map(\.thread), [1])
    XCTAssertEqual(fixture.queue.queuedCount(), 0)
  }

  /// The interrupt-safe scoped wake publishes across a throw with the same
  /// single mask/restore pair: the error escapes only after the exact FIFO
  /// drain is complete.
  func testScopedWakeInterruptsPublishesAcrossThrow() throws {
    let fixture = try XCTUnwrap(WaitFixture())
    var machine = BlockingMachine()
    XCTAssertNotNil(fixture.queue.prepare(thread: 1, context: 101))

    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 55
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    do {
      let throwing: BlockingScopedWakeResult<Int> = try fixture.queue.withWakeBlockingInterrupts(
        count: 1, machine: &machine, mask: mask, restore: restore
      ) { () -> Int in
        throw BlockingScopedFailure()
      }
      _ = consume throwing
      XCTFail("throwing scoped interrupt wake returned normally")
    } catch {
      XCTAssertTrue(error is BlockingScopedFailure)
    }
    XCTAssertEqual(events, ["mask", "restore:55"])
    XCTAssertEqual(machine.waitWakes.map(\.thread), [1])
    XCTAssertEqual(fixture.queue.queuedCount(), 0)
  }

  /// A scoped edge wake publication pairs the body result with exact FIFO
  /// evidence on normal return. Every woken waiter's frozen exact-ticket
  /// evidence, including the caller-selected snapshot installed in the same
  /// gate edge as its release, reaches the scheduler machine inside the
  /// publication edge before the result escapes.
  func testScopedEdgeWakeReturnsEvidenceAndExactFrozenSnapshot() throws {
    let fixture = try XCTUnwrap(EdgeFixture())
    var machine = BlockingMachine()
    for thread in UInt64(1)...UInt64(2) {
      guard case .queued = fixture.queue.pointee.prepare(
        thread: thread, context: 100 + thread, sample: { nil })
      else { return XCTFail("edge waiter \(thread) did not queue") }
    }

    let machineRead = machine
    let result: BlockingScopedEdgeWakeResult<Int> = fixture.queue.pointee.withWakeBlocking(
      count: 1, snapshot: 0xAB, machine: &machine
    ) {
      XCTAssertTrue(machineRead.edgeWakes.isEmpty)
      XCTAssertEqual(fixture.queue.pointee.queuedCount(), 2)
      return 17
    }
    guard case .woken(let value, count: let count) = consume result else {
      return XCTFail("scoped edge wake did not preserve publication evidence")
    }
    XCTAssertEqual(value, 17)
    XCTAssertEqual(count, 1)
    XCTAssertEqual(machine.edgeWakes.map(\.thread), [1])
    XCTAssertEqual(machine.edgeWakes.map(\.snapshot), [0xAB])
    XCTAssertEqual(fixture.queue.pointee.queuedCount(), 1)
  }

  /// A scoped selector-matched publication wakes exactly the level-matched
  /// waiters in FIFO order; unrelated selector bits yielding zero are exact
  /// evidence rather than lost publication.
  func testScopedEdgeWakeMatchingPublishesExactLevelMatches() throws {
    let fixture = try XCTUnwrap(EdgeFixture())
    var machine = BlockingMachine()
    guard case .queued = fixture.queue.pointee.prepare(
      thread: 1, context: 101, selector: 0x1, sample: { nil })
    else { return XCTFail("first waiter did not queue") }
    guard case .queued = fixture.queue.pointee.prepare(
      thread: 2, context: 102, selector: 0x2, sample: { nil })
    else { return XCTFail("second waiter did not queue") }
    guard case .queued = fixture.queue.pointee.prepare(
      thread: 3, context: 103, selector: 0x3, sample: { nil })
    else { return XCTFail("third waiter did not queue") }

    let result: BlockingScopedEdgeWakeResult<Int> =
      fixture.queue.pointee.withWakeMatchingBlocking(
        count: .max, bits: 0x1, snapshot: 0xF0, machine: &machine
      ) { 23 }
    guard case .woken(let value, count: 2) = consume result else {
      return XCTFail("scoped matched edge wake did not preserve exact match evidence")
    }
    XCTAssertEqual(value, 23)
    XCTAssertEqual(machine.edgeWakes.map(\.thread), [1, 3])
    XCTAssertEqual(machine.edgeWakes.map(\.snapshot), [0xF0, 0xF0])
    XCTAssertEqual(fixture.queue.pointee.queuedCount(), 1)

    machine.edgeWakes.removeAll(keepingCapacity: true)
    let unrelated: BlockingScopedEdgeWakeResult<Int> =
      fixture.queue.pointee.withWakeMatchingBlocking(
        count: .max, bits: 0x8, snapshot: 0xE0, machine: &machine
      ) { 24 }
    guard case .woken(let unrelatedValue, count: 0) = consume unrelated else {
      return XCTFail("unrelated scoped matched wake was not exact zero evidence")
    }
    XCTAssertEqual(unrelatedValue, 24)
    XCTAssertTrue(machine.edgeWakes.isEmpty)
    XCTAssertEqual(fixture.queue.pointee.queuedCount(), 1)
  }

  /// A throwing scoped edge producer still performs exactly one publication
  /// before the error escapes: the parked owners are released with their
  /// frozen snapshots whether the fallible machine work succeeded or not.
  func testScopedEdgeWakePublishesAcrossThrow() throws {
    let fixture = try XCTUnwrap(EdgeFixture())
    var machine = BlockingMachine()
    guard case .queued = fixture.queue.pointee.prepare(
      thread: 1, context: 101, sample: { nil })
    else { return XCTFail("edge waiter did not queue") }

    var bodyRuns = 0
    do {
      let throwing: BlockingScopedEdgeWakeResult<Int> =
        try fixture.queue.pointee.withWakeBlocking(
          count: 1, snapshot: 0xC0, machine: &machine
        ) { () -> Int in
          bodyRuns += 1
          throw BlockingScopedFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped edge wake returned normally")
    } catch {
      XCTAssertTrue(error is BlockingScopedFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(machine.edgeWakes.map(\.thread), [1])
    XCTAssertEqual(machine.edgeWakes.map(\.snapshot), [0xC0])
    XCTAssertEqual(fixture.queue.pointee.queuedCount(), 0)
  }

  /// The interrupt-safe scoped edge wake keeps the body outside the
  /// architecture mask and uses one mask/restore pair for the complete
  /// queue-gated FIFO drain, including in-gate scheduler forwarding.
  func testScopedEdgeWakeInterruptsMasksQueueGateOnly() throws {
    let fixture = try XCTUnwrap(EdgeFixture())
    var machine = BlockingMachine()
    guard case .queued = fixture.queue.pointee.prepare(
      thread: 1, context: 101, sample: { nil })
    else { return XCTFail("edge waiter did not queue") }

    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 41
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let result: BlockingScopedEdgeWakeResult<Int> =
      fixture.queue.pointee.withWakeBlockingInterrupts(
        count: 1, snapshot: 0xAB, machine: &machine, mask: mask, restore: restore
      ) {
        XCTAssertTrue(events.isEmpty)
        return 6
      }
    guard case .woken(let value, count: 1) = consume result else {
      return XCTFail("masked scoped edge wake did not preserve wake evidence")
    }
    XCTAssertEqual(value, 6)
    XCTAssertEqual(events, ["mask", "restore:41"])
    XCTAssertEqual(machine.edgeWakes.map(\.thread), [1])
    XCTAssertEqual(fixture.queue.pointee.queuedCount(), 0)
  }

  /// The interrupt-safe scoped matched wake publishes across a throw with
  /// the same single mask/restore pair: the error escapes only after the
  /// exact matched drain is complete.
  func testScopedEdgeWakeMatchingInterruptsPublishesAcrossThrow() throws {
    let fixture = try XCTUnwrap(EdgeFixture())
    var machine = BlockingMachine()
    guard case .queued = fixture.queue.pointee.prepare(
      thread: 1, context: 101, selector: 0x1, sample: { nil })
    else { return XCTFail("edge waiter did not queue") }

    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 55
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    do {
      let throwing: BlockingScopedEdgeWakeResult<Int> =
        try fixture.queue.pointee.withWakeMatchingBlockingInterrupts(
          count: .max, bits: 0x1, snapshot: 0xF0, machine: &machine,
          mask: mask, restore: restore
        ) { () -> Int in
          throw BlockingScopedFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped interrupt matched wake returned normally")
    } catch {
      XCTAssertTrue(error is BlockingScopedFailure)
    }
    XCTAssertEqual(events, ["mask", "restore:55"])
    XCTAssertEqual(machine.edgeWakes.map(\.thread), [1])
    XCTAssertEqual(machine.edgeWakes.map(\.snapshot), [0xF0])
    XCTAssertEqual(fixture.queue.pointee.queuedCount(), 0)
  }

  /// Scoped wake publication turnover at fixed scale: each iteration refills
  /// the queue to capacity and drains it through one scoped wake-all, so the
  /// measurement covers the complete body/publication edge rather than
  /// queue operations alone.
  func testScopedWakeBenchmarkAtScale() throws {
    let count = 128
    let fixture = try XCTUnwrap(WaitFixture(capacity: count))
    var machine = BlockingMachine()

    measure {
      for index in 1...count {
        let thread = UInt64(index)
        XCTAssertNotNil(fixture.queue.prepare(thread: thread, context: 100 + thread))
      }
      let result: BlockingScopedWakeResult<Int> = fixture.queue.withWakeBlocking(
        count: .max, machine: &machine
      ) { 1 }
      guard case .woken(_, count: let woken) = consume result else {
        XCTFail("scoped wake did not complete")
        return
      }
      XCTAssertEqual(woken, UInt32(count))
      machine.waitWakes.removeAll(keepingCapacity: true)
    }
    XCTAssertEqual(fixture.queue.queuedCount(), 0)
  }

  /// Scoped edge wake publication turnover at fixed scale, same shape as the
  /// bare queue benchmark but carrying the frozen snapshot publication.
  func testScopedEdgeWakeBenchmarkAtScale() throws {
    let count = 128
    let fixture = try XCTUnwrap(EdgeFixture(capacity: count))
    var machine = BlockingMachine()

    measure {
      for index in 1...count {
        let thread = UInt64(index)
        guard case .queued = fixture.queue.pointee.prepare(
          thread: thread, context: 100 + thread, sample: { nil })
        else {
          XCTFail("edge waiter admission failed")
          return
        }
      }
      let result: BlockingScopedEdgeWakeResult<Int> = fixture.queue.pointee.withWakeBlocking(
        count: .max, snapshot: 0xAB, machine: &machine
      ) { 1 }
      guard case .woken(_, count: let woken) = consume result else {
        XCTFail("scoped edge wake did not complete")
        return
      }
      XCTAssertEqual(woken, UInt32(count))
      // Edge slots stay in their woken state until the owner consumes the
      // completion; without consumption the fixed storage would be full on
      // the next turnover exactly as the primitive's exactly-once evidence
      // rule requires.
      for wake in machine.edgeWakes {
        guard case .consumed = fixture.queue.pointee.consumeWake(wake.ticket) else {
          XCTFail("edge wake was not consumable exactly once")
          return
        }
      }
      machine.edgeWakes.removeAll(keepingCapacity: true)
    }
    XCTAssertEqual(fixture.queue.pointee.queuedCount(), 0)
  }
}
