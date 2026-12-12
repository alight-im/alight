import Foundation
import Synchronization
import XCTest

@testable import TarwinSync
@testable import TarwinSyncAdvanced

private struct ScopedConditionFailure: Error {}

/// Fixed pinned storage for one mutex/condition pair. The reference object is
/// only the test's pinning box; the primitives themselves remain noncopyable
/// fixed-storage values exactly as they are in a kernel composition.
private final class ConditionFixture: @unchecked Sendable {
  let mutexWaiters: UnsafeMutableBufferPointer<MutexWaiter>
  let mutexState: UnsafeMutablePointer<MutexQueueState>
  let sleepers: UnsafeMutableBufferPointer<WaitQueueSleeper>
  let head: UnsafeMutablePointer<Int>
  let tail: UnsafeMutablePointer<Int>
  let mutex: KernelMutex
  let condition: KernelCondition

  init?(capacity: Int = 8) {
    let mutexWaiters = UnsafeMutableBufferPointer<MutexWaiter>.allocate(capacity: capacity)
    let mutexState = UnsafeMutablePointer<MutexQueueState>.allocate(capacity: 1)
    let sleepers = UnsafeMutableBufferPointer<WaitQueueSleeper>.allocate(capacity: capacity)
    let head = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let tail = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    mutexWaiters.initialize(repeating: MutexWaiter())
    mutexState.initialize(to: MutexQueueState())
    sleepers.initialize(repeating: WaitQueueSleeper())
    head.initialize(to: -1)
    tail.initialize(to: -1)

    guard let mutex = KernelMutex(waiters: mutexWaiters, state: mutexState),
      let waitQueue = KernelWaitQueue(sleepers: sleepers, head: head, tail: tail)
    else {
      mutexWaiters.deinitialize()
      mutexWaiters.deallocate()
      mutexState.deinitialize(count: 1)
      mutexState.deallocate()
      sleepers.deinitialize()
      sleepers.deallocate()
      head.deinitialize(count: 1)
      head.deallocate()
      tail.deinitialize(count: 1)
      tail.deallocate()
      return nil
    }
    self.mutexWaiters = mutexWaiters
    self.mutexState = mutexState
    self.sleepers = sleepers
    self.head = head
    self.tail = tail
    self.mutex = mutex
    self.condition = KernelCondition(queue: consume waitQueue)
  }

  deinit {
    mutexWaiters.deinitialize()
    mutexWaiters.deallocate()
    mutexState.deinitialize(count: 1)
    mutexState.deallocate()
    sleepers.deinitialize()
    sleepers.deallocate()
    head.deinitialize(count: 1)
    head.deallocate()
    tail.deinitialize(count: 1)
    tail.deallocate()
  }

  func acquire(thread: UInt64, context: UInt64, precedence: UInt32 = 10) -> Bool {
    mutex.lock(
      thread: thread, context: context, precedence: precedence,
      ownerRunning: false) == .acquired
  }
}

/// Scripted scheduler boundary. `onParkWait` lets a test perform the producer
/// half after the waiter's mutex release and before answering the park edge,
/// which is exactly the interleaving a real scheduler can create.
private final class ConditionMachine: ConditionBlockingMachine, @unchecked Sendable {
  var events: [String] = []
  var waitEnds: [BlockingParkEnd] = []
  var mutexEnds: [BlockingParkEnd] = []
  var waitParks: [WaitTicket] = []
  var mutexParks: [MutexTicket] = []
  var wakes: [WaitWake] = []
  var mutexWakes: [MutexHandoff] = []
  var donations: [MutexDonation] = []
  var inheritance: [MutexOwnerState] = []
  var onParkWait: ((ConditionMachine, WaitTicket) -> BlockingParkEnd)?

  func parkMutex(_ ticket: MutexTicket, deadline: UInt64) -> BlockingParkEnd {
    events.append("parkMutex")
    mutexParks.append(ticket)
    return mutexEnds.isEmpty ? .woken : mutexEnds.removeFirst()
  }

  func wakeMutex(_ handoff: MutexHandoff) {
    events.append("wakeMutex")
    mutexWakes.append(handoff)
  }

  func donateMutex(_ donation: MutexDonation) {
    events.append("donateMutex")
    donations.append(donation)
  }

  func publishMutexInheritance(_ state: MutexOwnerState) {
    events.append("publishMutexInheritance")
    inheritance.append(state)
  }

  func parkWait(_ ticket: WaitTicket, deadline: UInt64) -> BlockingParkEnd {
    events.append("parkWait")
    waitParks.append(ticket)
    if let onParkWait { return onParkWait(self, ticket) }
    return waitEnds.isEmpty ? .woken : waitEnds.removeFirst()
  }

  func wakeWait(_ wake: WaitWake) {
    events.append("wakeWait")
    wakes.append(wake)
  }
}

private final class ConditionValueBox<Value>: @unchecked Sendable {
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

final class ConditionTests: XCTestCase {
  private func fixture(capacity: Int = 8) throws -> ConditionFixture {
    let fixture = ConditionFixture(capacity: capacity)
    return try XCTUnwrap(fixture)
  }

  private func acquireFixtureMutex(
    _ fixture: ConditionFixture,
    thread: UInt64 = 1,
    context: UInt64 = 101
  ) {
    XCTAssertTrue(fixture.acquire(thread: thread, context: context))
  }

  func testWaitReleasesMutexBeforeProducerSignalAndReacquires() throws {
    let fixture = try fixture()
    var machine = ConditionMachine()
    acquireFixtureMutex(fixture)

    machine.onParkWait = { scheduler, _ in
      var schedulerCopy = scheduler
      XCTAssertTrue(fixture.acquire(thread: 2, context: 202, precedence: 20))
      XCTAssertEqual(
        fixture.condition.signalBlocking(
          mutex: fixture.mutex, thread: 2, machine: &schedulerCopy),
        .woken(1))
      XCTAssertEqual(fixture.mutex.unlockBlocking(thread: 2, machine: &schedulerCopy), .unlocked)
      return .woken
    }

    XCTAssertEqual(
      fixture.condition.waitBlocking(
        mutex: fixture.mutex,
        thread: 1,
        context: 101,
        precedence: 10,
        ownerRunning: false,
        machine: &machine),
      .complete(.signalled))
    XCTAssertEqual(fixture.mutex.currentOwner(), 1)
    XCTAssertEqual(fixture.condition.queuedCount(), 0)
    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertTrue(machine.events.contains("wakeWait"))
    XCTAssertTrue(fixture.mutex.unlock(thread: 1) == .unlocked)
  }

  /// A condition wait is not complete until the associated mutex is owned
  /// again. That reacquisition is the same adaptive mutex admission as any
  /// other blocking acquisition, so the architecture relaxation hint passes
  /// through the composed operation instead of being dropped at the condition
  /// boundary.
  func testReacquirePassesPauseThroughAdaptiveMutexAdmission() throws {
    let fixture = try fixture()
    var machine = ConditionMachine()
    machine.mutexEnds = [.timeout]
    acquireFixtureMutex(fixture)

    machine.onParkWait = { scheduler, _ in
      var schedulerCopy = scheduler
      XCTAssertTrue(fixture.acquire(thread: 2, context: 202, precedence: 20))
      XCTAssertEqual(
        fixture.condition.signalBlocking(
          mutex: fixture.mutex, thread: 2, machine: &schedulerCopy),
        .woken(1))
      return .woken
    }

    var pauses = 0
    XCTAssertEqual(
      fixture.condition.waitBlocking(
        mutex: fixture.mutex,
        thread: 1,
        context: 101,
        precedence: 10,
        ownerRunning: true,
        pause: { pauses += 1 },
        machine: &machine),
      .reacquireFailed(.signalled, .timeout))
    XCTAssertGreaterThan(pauses, 0)
    XCTAssertEqual(machine.mutexParks.count, 1)
    XCTAssertEqual(fixture.mutex.currentOwner(), 2)
    XCTAssertEqual(fixture.mutex.unlock(thread: 2), .unlocked)
  }

  /// The interrupt form keeps the same relaxation placement: architectural
  /// spinning is thread-context work before admission is serialized, while
  /// queue insertion and cancellation remain individually masked.
  func testInterruptReacquirePausesBeforeMaskedAdaptiveAdmission() throws {
    let fixture = try fixture()
    var machine = ConditionMachine()
    machine.mutexEnds = [.timeout]
    acquireFixtureMutex(fixture)

    machine.onParkWait = { scheduler, _ in
      var schedulerCopy = scheduler
      XCTAssertTrue(fixture.acquire(thread: 2, context: 202, precedence: 20))
      XCTAssertEqual(
        fixture.condition.signalBlocking(
          mutex: fixture.mutex, thread: 2, machine: &schedulerCopy),
        .woken(1))
      return .woken
    }

    var maskSerial = 0
    let eventLog = machine
    let end = fixture.condition.waitBlockingInterrupts(
      mutex: fixture.mutex,
      thread: 1,
      context: 101,
      precedence: 10,
      ownerRunning: true,
      pause: { eventLog.events.append("pause") },
      machine: &machine,
      mask: {
        maskSerial += 1
        eventLog.events.append("mask\(maskSerial)")
        return UInt64(maskSerial)
      },
      restore: { token in eventLog.events.append("restore\(token)") })
    XCTAssertEqual(end, .reacquireFailed(.signalled, .timeout))

    let parkIndex = try XCTUnwrap(eventLog.events.firstIndex(of: "parkWait"))
    let following = eventLog.events[(parkIndex + 1)...]
    let firstPause = try XCTUnwrap(following.firstIndex(of: "pause"))
    let nextMask = try XCTUnwrap(following[firstPause...].firstIndex {
      $0.hasPrefix("mask")
    })
    XCTAssertLessThan(firstPause, nextMask)
    XCTAssertGreaterThan(following.filter { $0 == "pause" }.count, 0)
    XCTAssertEqual(fixture.mutex.unlock(thread: 2), .unlocked)
  }

  /// Timeout resolution re-enters the same wait-queue gate as admission. The
  /// retraction hint is independent of the mutex reacquisition hint: here the
  /// mutex fast path is uncontended and remains silent while a wake publisher
  /// holding the queue gate forces timeout retraction through the shaped retry.
  func testQueuePauseShapesTimeoutRetractionContentionDistinctFromMutexPause() throws {
    let fixture = try fixture(capacity: 2)
    var machine = ConditionMachine()
    acquireFixtureMutex(fixture)

    guard case .queued = fixture.condition.prepareForWait(
      mutex: fixture.mutex, thread: 1, context: 1001)
    else { return XCTFail("sacrifice admission did not queue") }

    let queuePauses = Atomic<Int>(0)
    let holderInsideGate = Atomic<Int>(0)
    let observedPauseInsideGate = Atomic<Int>(0)
    let holderWoken = ConditionValueBox<UInt32>()
    let holder = Thread {
      let woken = fixture.condition.wake(count: 1) { _ in
        holderInsideGate.store(1, ordering: .relaxed)
        var spins = 0
        while queuePauses.load(ordering: .relaxed) == 0, spins < 200_000_000 {
          spins += 1
        }
        if queuePauses.load(ordering: .relaxed) != 0 {
          observedPauseInsideGate.store(1, ordering: .relaxed)
        }
      }
      holderWoken.store(woken)
    }

    machine.onParkWait = { _, _ in
      holder.start()
      var spins = 0
      while holderInsideGate.load(ordering: .relaxed) == 0, spins < 200_000_000 {
        spins += 1
      }
      return .timeout
    }

    var mutexPauses = 0
    var maskSerial = 0
    let eventLog = machine
    let end = fixture.condition.waitBlockingInterrupts(
      mutex: fixture.mutex,
      thread: 1,
      context: 101,
      precedence: 10,
      ownerRunning: false,
      pause: { mutexPauses += 1 },
      queuePause: {
        queuePauses.wrappingAdd(1, ordering: .relaxed)
        eventLog.events.append("queuePause")
      },
      machine: &machine,
      mask: {
        maskSerial += 1
        eventLog.events.append("mask\(maskSerial)")
        return UInt64(maskSerial)
      },
      restore: { token in eventLog.events.append("restore\(token)") })
    XCTAssertEqual(end, .complete(.timeout))
    while !holder.isFinished {
      Thread.sleep(forTimeInterval: 0.001)
    }

    XCTAssertEqual(holderWoken.load(), 1)
    XCTAssertEqual(observedPauseInsideGate.load(ordering: .relaxed), 1)
    XCTAssertGreaterThan(queuePauses.load(ordering: .relaxed), 0)
    let firstQueuePause = try XCTUnwrap(eventLog.events.firstIndex(of: "queuePause"))
    let maskBefore = try XCTUnwrap(eventLog.events[..<firstQueuePause].lastIndex {
      $0.hasPrefix("mask")
    })
    let restoreAfter = try XCTUnwrap(eventLog.events[firstQueuePause...].firstIndex {
      $0.hasPrefix("restore")
    })
    XCTAssertLessThan(maskBefore, firstQueuePause)
    XCTAssertLessThan(firstQueuePause, restoreAfter)
    XCTAssertEqual(mutexPauses, 0)
    XCTAssertEqual(fixture.condition.queuedCount(), 0)
    XCTAssertEqual(fixture.mutex.currentOwner(), 1)
    XCTAssertEqual(fixture.mutex.unlock(thread: 1), .unlocked)
  }

  /// Publication and admission share the queue gate but remain exact FIFO
  /// operations. A wake publisher can therefore hold that gate deterministically
  /// while contenders prove that admission and mutex-validated publication use
  /// their caller-shaped pause only after losing the gate retry.
  func testQueueGatePauseShapesAdmissionAndSignalPublicationContentionOnly() throws {
    let fixture = try fixture(capacity: 4)
    var machine = ConditionMachine()
    acquireFixtureMutex(fixture)

    var fastPauses = 0
    guard case .queued = fixture.condition.prepareForWait(
      pause: { fastPauses += 1 },
      mutex: fixture.mutex, thread: 1, context: 1001)
    else { return XCTFail("first admission did not queue") }
    guard case .queued = fixture.condition.prepareForWait(
      mutex: fixture.mutex, thread: 1, context: 1002)
    else { return XCTFail("second admission did not queue") }
    XCTAssertEqual(fastPauses, 0)

    var invalidSignalPauses = 0
    XCTAssertEqual(
      fixture.condition.signalBlocking(
        pause: { invalidSignalPauses += 1 },
        mutex: fixture.mutex, thread: 2, machine: &machine),
      .invalid)
    XCTAssertEqual(invalidSignalPauses, 0)

    let admissionPauses = Atomic<Int>(0)
    let signalPauses = Atomic<Int>(0)
    let admissionResult = ConditionValueBox<ConditionPrepareResult>()
    let signalResult = ConditionValueBox<ConditionSignalResult>()
    let signalMachine = ConditionMachine()
    let admission = Thread {
      admissionResult.store(fixture.condition.prepareForWait(
        pause: { admissionPauses.wrappingAdd(1, ordering: .relaxed) },
        mutex: fixture.mutex, thread: 1, context: 1003))
    }
    let signaller = Thread {
      var contenderMachine = signalMachine
      signalResult.store(fixture.condition.signalBlocking(
        pause: { signalPauses.wrappingAdd(1, ordering: .relaxed) },
        mutex: fixture.mutex, thread: 1, machine: &contenderMachine))
    }

    var observedAdmissionPauseInsideGate = false
    var observedSignalPauseInsideGate = false
    XCTAssertEqual(
      fixture.condition.wake(count: 1) { _ in
        admission.start()
        signaller.start()
        var spins = 0
        while (admissionPauses.load(ordering: .relaxed) == 0
          || signalPauses.load(ordering: .relaxed) == 0), spins < 200_000_000
        {
          spins += 1
        }
        observedAdmissionPauseInsideGate = admissionPauses.load(ordering: .relaxed) != 0
        observedSignalPauseInsideGate = signalPauses.load(ordering: .relaxed) != 0
      },
      1)
    while !admission.isFinished || !signaller.isFinished {
      Thread.sleep(forTimeInterval: 0.001)
    }

    XCTAssertTrue(observedAdmissionPauseInsideGate)
    XCTAssertTrue(observedSignalPauseInsideGate)
    XCTAssertEqual(signalResult.load(), .woken(1))
    guard case .queued(let admitted)? = admissionResult.load() else {
      return XCTFail("gate contender did not queue")
    }
    XCTAssertGreaterThan(admissionPauses.load(ordering: .relaxed), 0)
    XCTAssertGreaterThan(signalPauses.load(ordering: .relaxed), 0)
    XCTAssertEqual(signalMachine.wakes.count, 1)
    XCTAssertTrue(fixture.condition.cancel(admitted))
    XCTAssertEqual(fixture.condition.queuedCount(), 0)
    XCTAssertEqual(fixture.mutex.unlock(thread: 1), .unlocked)
  }

  /// Paravirtual condition reacquisition consults steal-time evidence for the
  /// mutex owner rather than using the architectural spin blindly. Positive
  /// preemption evidence is stronger than the relaxation hint, so no pause is
  /// burned behind an owner whose virtual CPU is not running.
  func testParavirtualReacquireSuppressesPauseBehindPreemptedOwner() throws {
    let fixture = try fixture()
    var machine = ConditionMachine()
    machine.mutexEnds = [.timeout]
    acquireFixtureMutex(fixture)

    machine.onParkWait = { scheduler, _ in
      var schedulerCopy = scheduler
      XCTAssertTrue(fixture.acquire(thread: 2, context: 202, precedence: 20))
      XCTAssertEqual(
        fixture.condition.signalBlocking(
          mutex: fixture.mutex, thread: 2, machine: &schedulerCopy),
        .woken(1))
      return .woken
    }

    var pauses = 0
    var probedOwners: [UInt64] = []
    let end = fixture.condition.waitBlockingParavirtual(
      mutex: fixture.mutex,
      thread: 1,
      context: 101,
      precedence: 10,
      ownerRunning: true,
      pause: { pauses += 1 },
      machine: &machine,
      paravirtualOwner: { owner in
        probedOwners.append(owner)
        return MutexParavirtualOwnerEvidence(cpu: 7, preempted: true)
      })
    XCTAssertEqual(end, .reacquireFailed(.signalled, .timeout))
    XCTAssertEqual(probedOwners, [2])
    XCTAssertEqual(pauses, 0)
    XCTAssertEqual(machine.mutexParks.count, 1)
    XCTAssertEqual(fixture.mutex.unlock(thread: 2), .unlocked)
  }

  /// Negative paravirtual evidence leaves the architectural adaptive fallback
  /// intact inside the composed reacquisition rather than dropping either the
  /// probe or the caller's relaxation hint at the convenience boundary.
  func testParavirtualReacquireNegativeEvidenceUsesArchitecturalPause() throws {
    let fixture = try fixture()
    var machine = ConditionMachine()
    machine.mutexEnds = [.timeout]
    acquireFixtureMutex(fixture)

    machine.onParkWait = { scheduler, _ in
      var schedulerCopy = scheduler
      XCTAssertTrue(fixture.acquire(thread: 2, context: 202, precedence: 20))
      XCTAssertEqual(
        fixture.condition.signalBlocking(
          mutex: fixture.mutex, thread: 2, machine: &schedulerCopy),
        .woken(1))
      return .woken
    }

    var pauses = 0
    var probes = 0
    let end = fixture.condition.waitBlockingParavirtual(
      mutex: fixture.mutex,
      thread: 1,
      context: 101,
      precedence: 10,
      ownerRunning: true,
      pause: { pauses += 1 },
      machine: &machine,
      paravirtualOwner: { owner in
        probes += 1
        XCTAssertEqual(owner, 2)
        return MutexParavirtualOwnerEvidence(cpu: 7, preempted: false)
      })
    XCTAssertEqual(end, .reacquireFailed(.signalled, .timeout))
    XCTAssertGreaterThan(probes, 0)
    XCTAssertGreaterThan(pauses, 0)
    XCTAssertEqual(fixture.mutex.unlock(thread: 2), .unlocked)
  }

  /// Directed yield remains mutex-reacquisition evidence, not condition
  /// parking policy: it is issued at most once before the reacquisition gate
  /// is masked, after which ordinary exact-ticket sleeping admission applies.
  func testInterruptParavirtualYieldReacquireOrdersProbeYieldAndMask() throws {
    let fixture = try fixture()
    var machine = ConditionMachine()
    machine.mutexEnds = [.timeout]
    acquireFixtureMutex(fixture)

    machine.onParkWait = { scheduler, _ in
      var schedulerCopy = scheduler
      XCTAssertTrue(fixture.acquire(thread: 2, context: 202, precedence: 20))
      XCTAssertEqual(
        fixture.condition.signalBlocking(
          mutex: fixture.mutex, thread: 2, machine: &schedulerCopy),
        .woken(1))
      return .woken
    }

    var maskSerial = 0
    let eventLog = machine
    let end = fixture.condition.waitBlockingParavirtualYieldInterrupts(
      mutex: fixture.mutex,
      thread: 1,
      context: 101,
      precedence: 10,
      ownerRunning: true,
      machine: &machine,
      mask: {
        maskSerial += 1
        eventLog.events.append("mask\(maskSerial)")
        return UInt64(maskSerial)
      },
      restore: { token in eventLog.events.append("restore\(token)") },
      paravirtualOwner: { owner in
        eventLog.events.append("probe\(owner)")
        return MutexParavirtualOwnerEvidence(cpu: 7, preempted: true)
      },
      yieldToOwner: { cpu in eventLog.events.append("yield\(cpu)") })
    XCTAssertEqual(end, .reacquireFailed(.signalled, .timeout))

    let parkIndex = try XCTUnwrap(machine.events.firstIndex(of: "parkWait"))
    let following = machine.events[(parkIndex + 1)...]
    let firstProbe = try XCTUnwrap(following.firstIndex(of: "probe2"))
    let yield = try XCTUnwrap(following.firstIndex(of: "yield7"))
    let nextMask = try XCTUnwrap(following[yield...].firstIndex { $0.hasPrefix("mask") })
    XCTAssertLessThan(firstProbe, yield)
    XCTAssertLessThan(yield, nextMask)
    XCTAssertEqual(following.filter { $0 == "yield7" }.count, 1)
    XCTAssertEqual(fixture.mutex.unlock(thread: 2), .unlocked)
  }

  func testTimeoutRemovesTicketAndReturnsWithMutexOwned() throws {
    let fixture = try fixture()
    var machine = ConditionMachine()
    machine.waitEnds = [.timeout]
    acquireFixtureMutex(fixture)

    XCTAssertEqual(
      fixture.condition.waitBlocking(
        mutex: fixture.mutex,
        thread: 1,
        context: 101,
        precedence: 10,
        ownerRunning: false,
        deadline: 25,
        machine: &machine),
      .complete(.timeout))
    XCTAssertEqual(fixture.condition.queuedCount(), 0)
    XCTAssertEqual(fixture.mutex.currentOwner(), 1)
    XCTAssertTrue(fixture.mutex.unlock(thread: 1) == .unlocked)
  }

  func testCancellationRemovesTicketAndReturnsWithMutexOwned() throws {
    let fixture = try fixture()
    var machine = ConditionMachine()
    machine.waitEnds = [.cancelled]
    acquireFixtureMutex(fixture)

    XCTAssertEqual(
      fixture.condition.waitBlocking(
        mutex: fixture.mutex,
        thread: 1,
        context: 101,
        precedence: 10,
        ownerRunning: false,
        machine: &machine),
      .complete(.cancelled))
    XCTAssertEqual(fixture.condition.queuedCount(), 0)
    XCTAssertEqual(fixture.mutex.currentOwner(), 1)
    XCTAssertTrue(fixture.mutex.unlock(thread: 1) == .unlocked)
  }

  func testPrimitiveWakeBeatingSchedulerTimeoutIsSignalled() throws {
    let fixture = try fixture()
    var machine = ConditionMachine()
    acquireFixtureMutex(fixture)

    machine.onParkWait = { scheduler, _ in
      var schedulerCopy = scheduler
      XCTAssertTrue(fixture.acquire(thread: 2, context: 202, precedence: 20))
      XCTAssertEqual(
        fixture.condition.signalBlocking(
          mutex: fixture.mutex, thread: 2, machine: &schedulerCopy),
        .woken(1))
      XCTAssertEqual(fixture.mutex.unlockBlocking(thread: 2, machine: &schedulerCopy), .unlocked)
      // The scheduler edge is timeout, but it is answered after the primitive
      // wake already removed the ticket. Cancellation must therefore lose.
      return .timeout
    }

    XCTAssertEqual(
      fixture.condition.waitBlocking(
        mutex: fixture.mutex,
        thread: 1,
        context: 101,
        precedence: 10,
        ownerRunning: false,
        deadline: 25,
        machine: &machine),
      .complete(.signalled))
    XCTAssertEqual(fixture.mutex.currentOwner(), 1)
    XCTAssertEqual(fixture.condition.queuedCount(), 0)
    XCTAssertTrue(fixture.mutex.unlock(thread: 1) == .unlocked)
  }

  func testReacquireTimeoutIsExplicitAndDoesNotClaimOwnership() throws {
    let fixture = try fixture()
    var machine = ConditionMachine()
    machine.mutexEnds = [.timeout]
    acquireFixtureMutex(fixture)

    machine.onParkWait = { scheduler, _ in
      var schedulerCopy = scheduler
      XCTAssertTrue(fixture.acquire(thread: 2, context: 202, precedence: 20))
      XCTAssertEqual(
        fixture.condition.signalBlocking(
          mutex: fixture.mutex, thread: 2, machine: &schedulerCopy),
        .woken(1))
      // Keep the producer as owner, forcing the woken waiter to queue for
      // reacquisition. The scripted mutex park then answers timeout.
      return .woken
    }

    XCTAssertEqual(
      fixture.condition.waitBlocking(
        mutex: fixture.mutex,
        thread: 1,
        context: 101,
        precedence: 10,
        ownerRunning: false,
        reacquireDeadline: 40,
        machine: &machine),
      .reacquireFailed(.signalled, .timeout))
    XCTAssertEqual(fixture.mutex.currentOwner(), 2)
    XCTAssertEqual(machine.mutexParks.count, 1)
    XCTAssertEqual(fixture.mutex.unlock(thread: 2), .unlocked)
  }

  func testWaitUntilSamplesPredicateOnlyWithReacquiredMutex() throws {
    final class ReadyState: @unchecked Sendable { var ready = false }
    let state = ReadyState()
    let fixture = try fixture()
    var machine = ConditionMachine()
    var producerVisits = 0
    acquireFixtureMutex(fixture)

    machine.onParkWait = { scheduler, _ in
      var schedulerCopy = scheduler
      producerVisits += 1
      XCTAssertTrue(fixture.acquire(thread: 2, context: 202, precedence: 20))
      if producerVisits == 2 { state.ready = true }
      XCTAssertEqual(
        fixture.condition.signalBlocking(
          mutex: fixture.mutex, thread: 2, machine: &schedulerCopy),
        .woken(1))
      XCTAssertEqual(fixture.mutex.unlockBlocking(thread: 2, machine: &schedulerCopy), .unlocked)
      return .woken
    }

    XCTAssertEqual(
      fixture.condition.waitBlockingUntil(
        mutex: fixture.mutex,
        thread: 1,
        context: 101,
        precedence: 10,
        ownerRunning: false,
        machine: &machine,
        until: { state.ready }),
      .complete(.signalled))
    XCTAssertEqual(producerVisits, 2)
    XCTAssertEqual(machine.waitParks.count, 2)
    XCTAssertEqual(fixture.mutex.currentOwner(), 1)
    XCTAssertTrue(fixture.mutex.unlock(thread: 1) == .unlocked)
  }

  func testAlreadySatisfiedPredicateDoesNotReleaseOrPark() throws {
    let fixture = try fixture()
    var machine = ConditionMachine()
    acquireFixtureMutex(fixture)

    XCTAssertEqual(
      fixture.condition.waitBlockingUntil(
        mutex: fixture.mutex,
        thread: 1,
        context: 101,
        precedence: 10,
        ownerRunning: false,
        machine: &machine,
        until: { true }),
      .complete(.alreadySatisfied))
    XCTAssertEqual(machine.waitParks.count, 0)
    XCTAssertEqual(fixture.mutex.currentOwner(), 1)
    XCTAssertEqual(fixture.condition.queuedCount(), 0)
    XCTAssertTrue(fixture.mutex.unlock(thread: 1) == .unlocked)
  }

  func testNonOwnerWaitIsInvalidBeforeQueueOrRelease() throws {
    let fixture = try fixture()
    var machine = ConditionMachine()
    acquireFixtureMutex(fixture)

    XCTAssertEqual(
      fixture.condition.waitBlocking(
        mutex: fixture.mutex,
        thread: 9,
        context: 909,
        precedence: 10,
        ownerRunning: false,
        machine: &machine),
      .invalid)
    XCTAssertEqual(fixture.condition.queuedCount(), 0)
    XCTAssertEqual(fixture.mutex.currentOwner(), 1)
    XCTAssertEqual(machine.waitParks.count, 0)
    XCTAssertTrue(fixture.mutex.unlock(thread: 1) == .unlocked)
  }

  func testFullWaiterStorageDoesNotReleaseMutex() throws {
    let fixture = try fixture(capacity: 1)
    var machine = ConditionMachine()
    acquireFixtureMutex(fixture)

    guard case .queued(let first) = fixture.condition.prepareForWait(
      mutex: fixture.mutex, thread: 1, context: 101)
    else {
      return XCTFail("first admission did not queue")
    }
    XCTAssertEqual(fixture.mutex.unlock(thread: 1), .unlocked)
    XCTAssertTrue(fixture.acquire(thread: 2, context: 202))

    XCTAssertEqual(
      fixture.condition.waitBlocking(
        mutex: fixture.mutex,
        thread: 2,
        context: 202,
        precedence: 20,
        ownerRunning: false,
        machine: &machine),
      .full)
    XCTAssertEqual(fixture.mutex.currentOwner(), 2)
    XCTAssertEqual(machine.waitParks.count, 0)
    XCTAssertTrue(fixture.condition.cancel(first))
    XCTAssertEqual(fixture.mutex.unlock(thread: 2), .unlocked)
  }

  func testSignalRequiresOwnershipOfAssociatedMutex() throws {
    let fixture = try fixture()
    var machine = ConditionMachine()
    acquireFixtureMutex(fixture)

    guard case .queued(let ticket) = fixture.condition.prepareForWait(
      mutex: fixture.mutex, thread: 1, context: 101)
    else {
      return XCTFail("admission did not queue")
    }
    XCTAssertEqual(
      fixture.condition.signalBlocking(
        mutex: fixture.mutex, thread: 2, machine: &machine),
      .invalid)
    XCTAssertEqual(machine.wakes.count, 0)
    XCTAssertTrue(fixture.condition.cancel(ticket))
    XCTAssertTrue(fixture.mutex.unlock(thread: 1) == .unlocked)
  }

  func testBroadcastPreservesFIFOOrderAcrossLargeFixedQueue() throws {
    let count = 256
    let fixture = try fixture(capacity: count)
    var machine = ConditionMachine()
    var tickets: [WaitTicket] = []

    for index in 1...count {
      let thread = UInt64(index)
      let context = UInt64(1_000 + index)
      XCTAssertTrue(fixture.acquire(thread: thread, context: context))
      guard case .queued(let ticket) = fixture.condition.prepareForWait(
        mutex: fixture.mutex, thread: thread, context: context)
      else {
        return XCTFail("fixed waiter admission failed")
      }
      tickets.append(ticket)
      XCTAssertEqual(fixture.mutex.unlock(thread: thread), .unlocked)
    }

    XCTAssertTrue(fixture.acquire(thread: 900, context: 900_001))
    XCTAssertEqual(
      fixture.condition.broadcastBlocking(
        mutex: fixture.mutex, thread: 900, machine: &machine),
      .woken(UInt32(count)))
    XCTAssertEqual(machine.wakes.map(\.thread), (1...count).map { UInt64($0) })
    XCTAssertEqual(fixture.condition.queuedCount(), 0)
    XCTAssertEqual(fixture.mutex.unlock(thread: 900), .unlocked)
  }

  func testInterruptMaskRestoresBeforeSchedulerPark() throws {
    final class InterruptLog: @unchecked Sendable { var values: [String] = [] }
    let log = InterruptLog()
    let fixture = try fixture()
    var machine = ConditionMachine()
    acquireFixtureMutex(fixture)

    machine.onParkWait = { _, _ in
      log.values.append("parkWait")
      return .woken
    }

    XCTAssertEqual(
      fixture.condition.waitBlockingInterrupts(
        mutex: fixture.mutex,
        thread: 1,
        context: 101,
        precedence: 10,
        ownerRunning: false,
        machine: &machine,
        mask: {
          log.values.append("mask")
          return 17
        },
        restore: { token in
          XCTAssertEqual(token, 17)
          log.values.append("restore")
        }),
      .complete(.signalled))

    guard let park = log.values.firstIndex(of: "parkWait"),
      let restore = log.values.firstIndex(of: "restore")
    else {
      return XCTFail("missing interrupt or park evidence")
    }
    XCTAssertLessThan(restore, park)
    XCTAssertTrue(fixture.mutex.unlock(thread: 1) == .unlocked)
  }

  func testScopedConditionAlreadySatisfiedRunsBodyAndReleases() throws {
    let fixture = try fixture()
    var machine = ConditionMachine()
    var predicateSamples = 0
    var bodyRuns = 0

    let result = fixture.condition.withMutexBlockingUntil(
      mutex: fixture.mutex,
      thread: 1,
      context: 101,
      precedence: 10,
      ownerRunning: false,
      machine: &machine,
      until: {
        predicateSamples += 1
        return true
      },
      { () -> Int in
        bodyRuns += 1
        XCTAssertEqual(fixture.mutex.currentOwner(), 1)
        return 42
      })

    switch result {
    case .completed(let value, satisfaction: let satisfaction):
      XCTAssertEqual(value, 42)
      XCTAssertEqual(satisfaction, .alreadySatisfied)
    default:
      XCTFail("scoped condition did not complete")
    }
    XCTAssertEqual(predicateSamples, 1)
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(machine.waitParks.count, 0)
    XCTAssertEqual(fixture.mutex.currentOwner(), 0)
    XCTAssertEqual(fixture.condition.queuedCount(), 0)
  }

  func testScopedConditionSignalledSatisfactionRunsBodyAndReleases() throws {
    final class ReadyState: @unchecked Sendable { var ready = false }
    let state = ReadyState()
    let fixture = try fixture()
    var machine = ConditionMachine()
    var bodyRuns = 0

    machine.onParkWait = { scheduler, _ in
      var schedulerCopy = scheduler
      XCTAssertTrue(fixture.acquire(thread: 2, context: 202, precedence: 20))
      state.ready = true
      XCTAssertEqual(
        fixture.condition.signalBlocking(
          mutex: fixture.mutex, thread: 2, machine: &schedulerCopy),
        .woken(1))
      XCTAssertEqual(fixture.mutex.unlockBlocking(thread: 2, machine: &schedulerCopy), .unlocked)
      return .woken
    }

    let result = fixture.condition.withMutexBlockingUntil(
      mutex: fixture.mutex,
      thread: 1,
      context: 101,
      precedence: 10,
      ownerRunning: false,
      machine: &machine,
      until: { state.ready },
      { () -> Int in
        bodyRuns += 1
        XCTAssertEqual(fixture.mutex.currentOwner(), 1)
        return 7
      })

    switch result {
    case .completed(let value, satisfaction: let satisfaction):
      XCTAssertEqual(value, 7)
      XCTAssertEqual(satisfaction, .signalled)
    default:
      XCTFail("scoped signalled condition did not complete")
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(machine.waitParks.count, 1)
    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertEqual(fixture.mutex.currentOwner(), 0)
    XCTAssertEqual(fixture.condition.queuedCount(), 0)
  }

  func testScopedConditionThrowingBodyStillReleasesMutex() throws {
    let fixture = try fixture()
    var machine = ConditionMachine()
    var bodyRuns = 0

    do {
      let result = try fixture.condition.withMutexBlockingUntil(
        mutex: fixture.mutex,
        thread: 1,
        context: 101,
        precedence: 10,
        ownerRunning: false,
        machine: &machine,
        until: { true },
        { () throws -> Int in
          bodyRuns += 1
          XCTAssertEqual(fixture.mutex.currentOwner(), 1)
          throw ScopedConditionFailure()
        })
      _ = consume result
      XCTFail("throwing scoped condition body returned normally")
    } catch {
      XCTAssertTrue(error is ScopedConditionFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(fixture.mutex.currentOwner(), 0)
  }

  func testScopedConditionInitialAcquireTimeoutRunsNeitherPredicateNorBody() throws {
    let fixture = try fixture()
    var machine = ConditionMachine()
    machine.mutexEnds = [.timeout]
    XCTAssertTrue(fixture.acquire(thread: 2, context: 202, precedence: 20))
    var predicateSamples = 0
    var bodyRuns = 0

    let result = fixture.condition.withMutexBlockingUntil(
      mutex: fixture.mutex,
      thread: 1,
      context: 101,
      precedence: 10,
      ownerRunning: false,
      acquireDeadline: 30,
      machine: &machine,
      until: {
        predicateSamples += 1
        return true
      },
      {
        bodyRuns += 1
        return 1
      })

    switch result {
    case .acquireTimeout:
      break
    default:
      XCTFail("scoped condition did not preserve initial acquisition timeout")
    }
    XCTAssertEqual(predicateSamples, 0)
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(machine.mutexParks.count, 1)
    XCTAssertEqual(fixture.mutex.currentOwner(), 2)
    XCTAssertEqual(fixture.mutex.unlock(thread: 2), .unlocked)
  }

  func testScopedConditionTimeoutReleasesReacquiredMutexWithoutBody() throws {
    let fixture = try fixture()
    var machine = ConditionMachine()
    machine.waitEnds = [.timeout]
    var bodyRuns = 0

    let result = fixture.condition.withMutexBlockingUntil(
      mutex: fixture.mutex,
      thread: 1,
      context: 101,
      precedence: 10,
      ownerRunning: false,
      deadline: 25,
      machine: &machine,
      until: { false },
      {
        bodyRuns += 1
        return 1
      })

    switch result {
    case .conditionTimeout:
      break
    default:
      XCTFail("scoped condition did not preserve condition timeout")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(machine.waitParks.count, 1)
    XCTAssertEqual(fixture.condition.queuedCount(), 0)
    XCTAssertEqual(fixture.mutex.currentOwner(), 0)
  }

  func testScopedConditionCancellationReleasesReacquiredMutexWithoutBody() throws {
    let fixture = try fixture()
    var machine = ConditionMachine()
    machine.waitEnds = [.cancelled]
    var bodyRuns = 0

    let result = fixture.condition.withMutexBlockingUntil(
      mutex: fixture.mutex,
      thread: 1,
      context: 101,
      precedence: 10,
      ownerRunning: false,
      machine: &machine,
      until: { false },
      {
        bodyRuns += 1
        return 1
      })

    switch result {
    case .conditionCancelled:
      break
    default:
      XCTFail("scoped condition did not preserve condition cancellation")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(fixture.condition.queuedCount(), 0)
    XCTAssertEqual(fixture.mutex.currentOwner(), 0)
  }

  func testScopedConditionFullAdmissionReleasesInitialOwnership() throws {
    let fixture = try fixture(capacity: 1)
    var machine = ConditionMachine()
    acquireFixtureMutex(fixture)
    guard case .queued(let first) = fixture.condition.prepareForWait(
      mutex: fixture.mutex, thread: 1, context: 1001)
    else {
      return XCTFail("first admission did not queue")
    }
    XCTAssertEqual(fixture.mutex.unlock(thread: 1), .unlocked)
    var bodyRuns = 0

    let result = fixture.condition.withMutexBlockingUntil(
      mutex: fixture.mutex,
      thread: 1,
      context: 101,
      precedence: 10,
      ownerRunning: false,
      machine: &machine,
      until: { false },
      {
        bodyRuns += 1
        return 1
      })

    switch result {
    case .conditionFull:
      break
    default:
      XCTFail("scoped condition did not preserve full admission evidence")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(machine.waitParks.count, 0)
    XCTAssertEqual(fixture.mutex.currentOwner(), 0)
    XCTAssertTrue(fixture.condition.cancel(first))
    XCTAssertEqual(fixture.condition.queuedCount(), 0)
  }

  func testScopedConditionReacquireFailurePreservesEvidenceAndRunsNoBody() throws {
    let fixture = try fixture()
    var machine = ConditionMachine()
    machine.mutexEnds = [.timeout]
    var bodyRuns = 0

    machine.onParkWait = { scheduler, _ in
      var schedulerCopy = scheduler
      XCTAssertTrue(fixture.acquire(thread: 2, context: 202, precedence: 20))
      XCTAssertEqual(
        fixture.condition.signalBlocking(
          mutex: fixture.mutex, thread: 2, machine: &schedulerCopy),
        .woken(1))
      return .woken
    }

    let result = fixture.condition.withMutexBlockingUntil(
      mutex: fixture.mutex,
      thread: 1,
      context: 101,
      precedence: 10,
      ownerRunning: false,
      machine: &machine,
      until: { false },
      {
        bodyRuns += 1
        return 1
      })

    switch result {
    case .reacquireFailed(let outcome, let acquisition):
      XCTAssertEqual(outcome, .signalled)
      XCTAssertEqual(acquisition, .timeout)
    default:
      XCTFail("scoped condition did not preserve reacquisition failure")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(machine.mutexParks.count, 1)
    XCTAssertEqual(fixture.mutex.currentOwner(), 2)
    XCTAssertEqual(fixture.mutex.unlock(thread: 2), .unlocked)
  }

  func testScopedConditionInterruptMasksExcludePredicateAndBody() throws {
    let fixture = try fixture()
    var machine = ConditionMachine()
    var maskSerial = 0
    var predicateSamples = 0
    var scopedEvents: [String] = []

    let result = fixture.condition.withMutexBlockingUntilInterrupts(
      mutex: fixture.mutex,
      thread: 1,
      context: 101,
      precedence: 10,
      ownerRunning: false,
      machine: &machine,
      mask: {
        maskSerial += 1
        scopedEvents.append("mask\(maskSerial)")
        return UInt64(maskSerial)
      },
      restore: { token in scopedEvents.append("restore\(token)") },
      until: {
        predicateSamples += 1
        scopedEvents.append("predicate")
        return true
      },
      { () -> Int in
        scopedEvents.append("body")
        XCTAssertEqual(fixture.mutex.currentOwner(), 1)
        return 5
      })

    switch result {
    case .completed(let value, satisfaction: let satisfaction):
      XCTAssertEqual(value, 5)
      XCTAssertEqual(satisfaction, .alreadySatisfied)
    default:
      XCTFail("interrupt scoped condition did not complete")
    }
    XCTAssertEqual(predicateSamples, 1)
    XCTAssertEqual(
      scopedEvents,
      ["mask1", "restore1", "predicate", "body", "mask2", "restore2"])
    XCTAssertEqual(fixture.mutex.currentOwner(), 0)
  }

  /// Initial acquisition cancellation and invalid identity are acquisition
  /// evidence, not condition evidence. Neither case enters the predicate loop
  /// or creates hidden ownership that the scoped release must repair.
  func testScopedConditionInitialAcquireCancelledAndInvalidRunNothing() throws {
    let fixture = try fixture()
    var machine = ConditionMachine()
    machine.mutexEnds = [.cancelled]
    XCTAssertTrue(fixture.acquire(thread: 2, context: 202, precedence: 20))
    var predicateSamples = 0
    var bodyRuns = 0

    let cancelled = fixture.condition.withMutexBlockingUntil(
      mutex: fixture.mutex,
      thread: 1,
      context: 101,
      precedence: 10,
      ownerRunning: false,
      machine: &machine,
      until: {
        predicateSamples += 1
        return true
      },
      {
        bodyRuns += 1
        return 1
      })
    guard case .acquireCancelled = cancelled else {
      return XCTFail("scoped condition did not preserve acquisition cancellation")
    }

    let invalid = fixture.condition.withMutexBlockingUntil(
      mutex: fixture.mutex,
      thread: 0,
      context: 101,
      precedence: 10,
      ownerRunning: false,
      machine: &machine,
      until: {
        predicateSamples += 1
        return true
      },
      {
        bodyRuns += 1
        return 1
      })
    guard case .invalid = invalid else {
      return XCTFail("scoped condition did not preserve invalid acquisition")
    }
    XCTAssertEqual(predicateSamples, 0)
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(fixture.mutex.currentOwner(), 2)
    XCTAssertEqual(fixture.mutex.unlock(thread: 2), .unlocked)
  }

  /// Fixed mutex waiter storage can refuse the scope before its hidden
  /// admission ticket exists. That refusal is acquisition evidence: no
  /// condition queue slot, predicate sample, body or ownership is created.
  func testScopedConditionInitialAcquireFullRunsNothing() throws {
    let fixture = try fixture(capacity: 1)
    var machine = ConditionMachine()
    XCTAssertTrue(fixture.acquire(thread: 2, context: 202, precedence: 20))
    guard case .queued = fixture.mutex.lock(
      thread: 3, context: 303, precedence: 30, ownerRunning: false)
    else {
      return XCTFail("saturating mutex acquisition did not queue")
    }
    var predicateSamples = 0
    var bodyRuns = 0

    let result = fixture.condition.withMutexBlockingUntil(
      mutex: fixture.mutex,
      thread: 1,
      context: 101,
      precedence: 10,
      ownerRunning: false,
      machine: &machine,
      until: {
        predicateSamples += 1
        return true
      },
      {
        bodyRuns += 1
        return 1
      })

    guard case .acquireFull = result else {
      return XCTFail("scoped condition did not preserve acquisition storage refusal")
    }
    XCTAssertEqual(predicateSamples, 0)
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(machine.mutexParks.count, 0)
    XCTAssertEqual(fixture.condition.queuedCount(), 0)
    XCTAssertEqual(fixture.mutex.currentOwner(), 2)
    guard case .handedOff = fixture.mutex.unlock(thread: 2) else {
      return XCTFail("mutex cleanup did not hand ownership to the saturated waiter")
    }
    XCTAssertEqual(fixture.mutex.unlock(thread: 3), .unlocked)
  }

  /// A full interrupt-safe signalled round keeps every primitive state edge
  /// masked but drops the mask for scheduler parking, predicate samples and
  /// the body. The scoped release restores exact balance even though admission,
  /// queue-before-release, reacquisition and final unlock each use gates.
  func testScopedConditionInterruptSignalledRoundKeepsMaskOutsideBody() throws {
    let fixture = try fixture()
    var machine = ConditionMachine()
    var maskDepth = 0
    var maskHighWatermark = 0
    var ready = false

    machine.onParkWait = { scheduler, _ in
      XCTAssertEqual(maskDepth, 0)
      var schedulerCopy = scheduler
      XCTAssertTrue(fixture.acquire(thread: 2, context: 202, precedence: 20))
      ready = true
      XCTAssertEqual(
        fixture.condition.signalBlocking(
          mutex: fixture.mutex, thread: 2, machine: &schedulerCopy),
        .woken(1))
      XCTAssertEqual(fixture.mutex.unlock(thread: 2), .unlocked)
      return .woken
    }

    let result = fixture.condition.withMutexBlockingUntilInterrupts(
      mutex: fixture.mutex,
      thread: 1,
      context: 101,
      precedence: 10,
      ownerRunning: false,
      machine: &machine,
      mask: {
        maskDepth += 1
        maskHighWatermark = max(maskHighWatermark, maskDepth)
        return UInt64(maskDepth)
      },
      restore: { token in
        XCTAssertEqual(token, UInt64(maskDepth))
        maskDepth -= 1
      },
      until: {
        XCTAssertEqual(maskDepth, 0)
        return ready
      },
      { () -> Int in
        XCTAssertEqual(maskDepth, 0)
        XCTAssertEqual(fixture.mutex.currentOwner(), 1)
        return 21
      })

    guard case .completed(let value, satisfaction: let satisfaction) = result else {
      return XCTFail("signalled interrupt scoped condition did not complete")
    }
    XCTAssertEqual(value, 21)
    XCTAssertEqual(satisfaction, .signalled)
    XCTAssertEqual(machine.waitParks.count, 1)
    XCTAssertGreaterThanOrEqual(maskHighWatermark, 1)
    XCTAssertEqual(maskDepth, 0)
    XCTAssertEqual(fixture.mutex.currentOwner(), 0)
    XCTAssertEqual(fixture.condition.queuedCount(), 0)
  }

  func testScopedConditionParavirtualFormsCompleteAndRelease() throws {
    let fixture = try fixture()
    var machine = ConditionMachine()
    let probe: MutexParavirtualOwnerProbe = { owner in
      MutexParavirtualOwnerEvidence(cpu: owner, preempted: false)
    }
    let yield: MutexParavirtualYield = { _ in }

    let architecturalProbeResult = fixture.condition.withMutexBlockingUntilParavirtual(
      mutex: fixture.mutex,
      thread: 1,
      context: 101,
      precedence: 10,
      ownerRunning: false,
      machine: &machine,
      paravirtualOwner: probe,
      until: { true },
      { 11 })
    switch architecturalProbeResult {
    case .completed(let value, satisfaction: let satisfaction):
      XCTAssertEqual(value, 11)
      XCTAssertEqual(satisfaction, .alreadySatisfied)
    default:
      XCTFail("paravirtual scoped condition did not complete")
    }
    XCTAssertEqual(fixture.mutex.currentOwner(), 0)

    let architecturalProbeInterruptResult = fixture.condition
      .withMutexBlockingUntilParavirtualInterrupts(
        mutex: fixture.mutex,
        thread: 1,
        context: 101,
        precedence: 10,
        ownerRunning: false,
        machine: &machine,
        mask: { 9 },
        restore: { token in XCTAssertEqual(token, 9) },
        paravirtualOwner: probe,
        until: { true },
        { 12 })
    switch architecturalProbeInterruptResult {
    case .completed(let value, satisfaction: let satisfaction):
      XCTAssertEqual(value, 12)
      XCTAssertEqual(satisfaction, .alreadySatisfied)
    default:
      XCTFail("interrupt paravirtual scoped condition did not complete")
    }
    XCTAssertEqual(fixture.mutex.currentOwner(), 0)

    let yieldResult = fixture.condition.withMutexBlockingUntilParavirtualYield(
      mutex: fixture.mutex,
      thread: 1,
      context: 101,
      precedence: 10,
      ownerRunning: false,
      machine: &machine,
      paravirtualOwner: probe,
      yieldToOwner: yield,
      until: { true },
      { 13 })
    switch yieldResult {
    case .completed(let value, satisfaction: let satisfaction):
      XCTAssertEqual(value, 13)
      XCTAssertEqual(satisfaction, .alreadySatisfied)
    default:
      XCTFail("yield scoped condition did not complete")
    }
    XCTAssertEqual(fixture.mutex.currentOwner(), 0)

    let yieldInterruptResult = fixture.condition
      .withMutexBlockingUntilParavirtualYieldInterrupts(
        mutex: fixture.mutex,
        thread: 1,
        context: 101,
        precedence: 10,
        ownerRunning: false,
        machine: &machine,
        mask: { 10 },
        restore: { token in XCTAssertEqual(token, 10) },
        paravirtualOwner: probe,
        yieldToOwner: yield,
        until: { true },
        { 14 })
    switch yieldInterruptResult {
    case .completed(let value, satisfaction: let satisfaction):
      XCTAssertEqual(value, 14)
      XCTAssertEqual(satisfaction, .alreadySatisfied)
    default:
      XCTFail("interrupt yield scoped condition did not complete")
    }
    XCTAssertEqual(fixture.mutex.currentOwner(), 0)
  }

  /// The paravirtual convenience composition adds only bounded per-wait work:
  /// owner probing, adaptive reacquisition, exact cancellation and ownership
  /// release. Repeating the full cycle at fixed scale must not accumulate
  /// waiter, wake or mutex-ticket state from earlier rounds.
  func testParavirtualReacquisitionBenchmarkAtScale() throws {
    let rounds = 256
    let fixture = try fixture()
    var machine = ConditionMachine()

    machine.onParkWait = { scheduler, _ in
      var schedulerCopy = scheduler
      guard fixture.acquire(thread: 2, context: 202, precedence: 20) else {
        return .timeout
      }
      _ = fixture.condition.signalBlocking(
        mutex: fixture.mutex, thread: 2, machine: &schedulerCopy)
      return .woken
    }

    measure {
      for round in 0..<rounds {
        XCTAssertTrue(
          fixture.acquire(thread: 1, context: UInt64(10_000 + round)))
        machine.mutexEnds = [.timeout]
        let end = fixture.condition.waitBlockingParavirtual(
          mutex: fixture.mutex,
          thread: 1,
          context: 101,
          precedence: 10,
          ownerRunning: true,
          machine: &machine,
          paravirtualOwner: { _ in
            MutexParavirtualOwnerEvidence(cpu: 7, preempted: true)
          })
        guard end == .reacquireFailed(.signalled, .timeout) else {
          XCTFail("paravirtual reacquisition did not finish exactly once: \(end)")
          return
        }
        XCTAssertEqual(fixture.mutex.unlock(thread: 2), .unlocked)
        machine.events.removeAll(keepingCapacity: true)
        machine.wakes.removeAll(keepingCapacity: true)
        machine.waitParks.removeAll(keepingCapacity: true)
        machine.mutexParks.removeAll(keepingCapacity: true)
      }
    }
    XCTAssertEqual(fixture.condition.queuedCount(), 0)
  }

  /// Queue `count` waiters in FIFO order, each releasing the mutex after
  /// admission, exactly as a real condition composition leaves them parked.
  private func queueWaiters(
    _ fixture: ConditionFixture,
    count: Int,
    base: Int = 1
  ) {
    for index in 0..<count {
      let thread = UInt64(base + index)
      let context = UInt64(1_000 + base + index)
      XCTAssertTrue(fixture.acquire(thread: thread, context: context))
      guard case .queued = fixture.condition.prepareForWait(
        mutex: fixture.mutex, thread: thread, context: context)
      else {
        XCTFail("fixed waiter admission failed")
        return
      }
      XCTAssertEqual(fixture.mutex.unlock(thread: thread), .unlocked)
    }
  }

  /// A scoped signal publication pairs the body result with exact wake
  /// evidence on normal return. The body runs before publication with the
  /// mutex still owned, the oldest waiter's frozen wake evidence reaches the
  /// scheduler machine inside the publication edge, and exactly one waiter
  /// leaves the queue.
  func testScopedSignalReturnsEvidenceAndExactFifoWake() throws {
    let fixture = try fixture()
    var machine = ConditionMachine()
    queueWaiters(fixture, count: 2)
    XCTAssertTrue(fixture.acquire(thread: 900, context: 900_001))

    // The machine is a class: a second reference is the same object without
    // overlapping the inout access the publication edge uses.
    let machineRead = machine
    let result: BlockingScopedConditionSignalResult<Int> =
      fixture.condition.withSignalBlocking(
        mutex: fixture.mutex, thread: 900, machine: &machine
      ) {
        XCTAssertTrue(machineRead.wakes.isEmpty)
        XCTAssertEqual(fixture.condition.queuedCount(), 2)
        return 17
      }
    guard case .woken(let value, count: let count) = consume result else {
      return XCTFail("scoped condition signal did not preserve publication evidence")
    }
    XCTAssertEqual(value, 17)
    XCTAssertEqual(count, 1)
    XCTAssertEqual(machine.wakes.map(\.thread), [1])
    XCTAssertEqual(machine.wakes.map(\.context), [1_001])
    XCTAssertEqual(fixture.condition.queuedCount(), 1)
    XCTAssertEqual(fixture.mutex.unlock(thread: 900), .unlocked)
  }

  /// A scoped signal over an empty queue is the primitive's complete empty
  /// publication: the body still runs exactly once and the zero count is
  /// exact evidence rather than an error.
  func testScopedSignalEmptyQueueIsExactZeroEvidence() throws {
    let fixture = try fixture()
    var machine = ConditionMachine()
    XCTAssertTrue(fixture.acquire(thread: 900, context: 900_001))

    var bodyRuns = 0
    let result: BlockingScopedConditionSignalResult<Int> =
      fixture.condition.withSignalBlocking(
        mutex: fixture.mutex, thread: 900, machine: &machine
      ) {
        bodyRuns += 1
        return 5
      }
    guard case .woken(let value, count: 0) = consume result else {
      return XCTFail("empty scoped condition signal was not exact zero evidence")
    }
    XCTAssertEqual(value, 5)
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertTrue(machine.wakes.isEmpty)
    XCTAssertEqual(fixture.mutex.unlock(thread: 900), .unlocked)
  }

  /// A throwing scoped producer still performs exactly one signal before the
  /// error escapes: the parked owner is released whether the fallible machine
  /// work succeeded or not, and no compensation edge exists.
  func testScopedSignalPublishesAcrossThrow() throws {
    let fixture = try fixture()
    var machine = ConditionMachine()
    queueWaiters(fixture, count: 1)
    XCTAssertTrue(fixture.acquire(thread: 900, context: 900_001))

    var bodyRuns = 0
    do {
      let throwing: BlockingScopedConditionSignalResult<Int> =
        try fixture.condition.withSignalBlocking(
          mutex: fixture.mutex, thread: 900, machine: &machine
        ) { () -> Int in
          bodyRuns += 1
          throw ScopedConditionFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped condition signal returned normally")
    } catch {
      XCTAssertTrue(error is ScopedConditionFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(machine.wakes.map(\.thread), [1])
    XCTAssertEqual(fixture.condition.queuedCount(), 0)
    XCTAssertEqual(fixture.mutex.unlock(thread: 900), .unlocked)
  }

  /// A thread that does not own the associated mutex at entry is upfront
  /// `.invalid` refusal: ownership does not depend on the body, so no body
  /// runs and no queue state is mutated.
  func testScopedSignalNonOwnerRunsNoBodyAndMutatesNothing() throws {
    let fixture = try fixture()
    var machine = ConditionMachine()
    queueWaiters(fixture, count: 1)
    XCTAssertTrue(fixture.acquire(thread: 900, context: 900_001))

    var bodyRuns = 0
    let result: BlockingScopedConditionSignalResult<Int> =
      fixture.condition.withSignalBlocking(
        mutex: fixture.mutex, thread: 901, machine: &machine
      ) {
        bodyRuns += 1
        return 3
      }
    guard case .invalid = consume result else {
      return XCTFail("non-owner scoped condition signal was not refused upfront")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertTrue(machine.wakes.isEmpty)
    XCTAssertEqual(fixture.condition.queuedCount(), 1)

    // A zero thread identity is invalid for the same reason.
    let zeroThread: BlockingScopedConditionSignalResult<Int> =
      fixture.condition.withSignalBlocking(
        mutex: fixture.mutex, thread: 0, machine: &machine
      ) {
        bodyRuns += 1
        return 4
      }
    guard case .invalid = consume zeroThread else {
      return XCTFail("zero-thread scoped condition signal was not refused upfront")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(fixture.mutex.unlock(thread: 900), .unlocked)
  }

  /// A scoped broadcast drains exactly the queued generation in FIFO order:
  /// every woken count and scheduler ordering is exact publication evidence
  /// carried beside the body result.
  func testScopedBroadcastDrainsExactGenerationInFifoOrder() throws {
    let count = 32
    let fixture = try fixture(capacity: count)
    var machine = ConditionMachine()
    queueWaiters(fixture, count: count)
    XCTAssertTrue(fixture.acquire(thread: 900, context: 900_001))

    let result: BlockingScopedConditionSignalResult<Int> =
      fixture.condition.withBroadcastBlocking(
        mutex: fixture.mutex, thread: 900, machine: &machine
      ) { 23 }
    guard case .woken(let value, count: let woken) = consume result else {
      return XCTFail("scoped condition broadcast did not preserve publication evidence")
    }
    XCTAssertEqual(value, 23)
    XCTAssertEqual(woken, UInt32(count))
    XCTAssertEqual(machine.wakes.map(\.thread), (1...count).map { UInt64($0) })
    XCTAssertEqual(fixture.condition.queuedCount(), 0)
    XCTAssertEqual(fixture.mutex.unlock(thread: 900), .unlocked)
  }

  /// The interrupt-safe scoped signal keeps the body outside the
  /// architecture mask and uses one mask/restore pair for the complete
  /// queue-gated publication edge, including in-gate scheduler forwarding.
  func testScopedSignalInterruptsMasksQueueGateOnly() throws {
    let fixture = try fixture()
    var machine = ConditionMachine()
    queueWaiters(fixture, count: 1)
    XCTAssertTrue(fixture.acquire(thread: 900, context: 900_001))

    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 41
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let result: BlockingScopedConditionSignalResult<Int> =
      fixture.condition.withSignalBlockingInterrupts(
        mutex: fixture.mutex, thread: 900, machine: &machine,
        mask: mask, restore: restore
      ) {
        XCTAssertTrue(events.isEmpty)
        return 6
      }
    guard case .woken(let value, count: 1) = consume result else {
      return XCTFail("masked scoped condition signal did not preserve wake evidence")
    }
    XCTAssertEqual(value, 6)
    XCTAssertEqual(events, ["mask", "restore:41"])
    XCTAssertEqual(machine.wakes.map(\.thread), [1])
    XCTAssertEqual(fixture.condition.queuedCount(), 0)
    XCTAssertEqual(fixture.mutex.unlock(thread: 900), .unlocked)
  }

  /// The interrupt-safe scoped broadcast publishes across a throw with the
  /// same single mask/restore pair: the error escapes only after the exact
  /// generation drain is complete.
  func testScopedBroadcastInterruptsPublishesAcrossThrow() throws {
    let count = 4
    let fixture = try fixture(capacity: count)
    var machine = ConditionMachine()
    queueWaiters(fixture, count: count)
    XCTAssertTrue(fixture.acquire(thread: 900, context: 900_001))

    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 55
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    do {
      let throwing: BlockingScopedConditionSignalResult<Int> =
        try fixture.condition.withBroadcastBlockingInterrupts(
          mutex: fixture.mutex, thread: 900, machine: &machine,
          mask: mask, restore: restore
        ) { () -> Int in
          throw ScopedConditionFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped condition broadcast returned normally")
    } catch {
      XCTAssertTrue(error is ScopedConditionFailure)
    }
    XCTAssertEqual(events, ["mask", "restore:55"])
    XCTAssertEqual(machine.wakes.map(\.thread), (1...count).map { UInt64($0) })
    XCTAssertEqual(fixture.condition.queuedCount(), 0)
    XCTAssertEqual(fixture.mutex.unlock(thread: 900), .unlocked)
  }

  /// Publication requires ownership, not waiter admission order: a scoped
  /// signal whose body observes producer-side state before publishing still
  /// wakes exactly the waiters that were queued before the publication edge,
  /// never a waiter admitted by the body itself after admission closed.
  func testScopedSignalPublicationIsOneAtomicEdge() throws {
    let fixture = try fixture()
    var machine = ConditionMachine()
    queueWaiters(fixture, count: 2)
    XCTAssertTrue(fixture.acquire(thread: 900, context: 900_001))

    let machineRead = machine
    let result: BlockingScopedConditionSignalResult<Int> =
      fixture.condition.withSignalBlocking(
        mutex: fixture.mutex, thread: 900, machine: &machine
      ) {
        // The body runs outside every gate but with the mutex owned, so no
        // signal or broadcast can be published by a peer in between.
        XCTAssertEqual(fixture.condition.queuedCount(), 2)
        XCTAssertTrue(machineRead.wakes.isEmpty)
        return 11
      }
    guard case .woken(_, count: 1) = consume result else {
      return XCTFail("scoped signal did not publish exactly one wake")
    }
    // The second waiter is untouched and still consumable by a later
    // publication edge.
    XCTAssertEqual(fixture.condition.queuedCount(), 1)
    XCTAssertEqual(
      fixture.condition.signalBlocking(
        mutex: fixture.mutex, thread: 900, machine: &machine),
      .woken(1))
    XCTAssertEqual(machine.wakes.map(\.thread), [1, 2])
    XCTAssertEqual(fixture.condition.queuedCount(), 0)
    XCTAssertEqual(fixture.mutex.unlock(thread: 900), .unlocked)
  }

  /// Scoped broadcast publication turnover at fixed scale: each iteration
  /// refills the queue to capacity, then drains it through one scoped
  /// broadcast whose body is measured as part of the complete
  /// body/publication edge.
  func testScopedBroadcastTurnoverBenchmarkAtScale() throws {
    let count = 128
    let fixture = try fixture(capacity: count)
    var machine = ConditionMachine()

    measure {
      for index in 1...count {
        let thread = UInt64(index)
        let context = UInt64(2_000 + index)
        XCTAssertTrue(fixture.acquire(thread: thread, context: context))
        guard case .queued = fixture.condition.prepareForWait(
          mutex: fixture.mutex, thread: thread, context: context)
        else {
          XCTFail("fixed waiter admission failed")
          return
        }
        XCTAssertEqual(fixture.mutex.unlock(thread: thread), .unlocked)
      }
      XCTAssertTrue(fixture.acquire(thread: 900, context: 900_001))
      let result: BlockingScopedConditionSignalResult<Int> =
        fixture.condition.withBroadcastBlocking(
          mutex: fixture.mutex, thread: 900, machine: &machine
        ) { 1 }
      guard case .woken(_, count: let woken) = consume result else {
        XCTFail("scoped broadcast did not complete")
        return
      }
      XCTAssertEqual(woken, UInt32(count))
      machine.wakes.removeAll(keepingCapacity: true)
      XCTAssertEqual(fixture.mutex.unlock(thread: 900), .unlocked)
    }
    XCTAssertEqual(fixture.condition.queuedCount(), 0)
  }

  func testBroadcastTurnoverBenchmarkAtScale() throws {
    let count = 128
    let fixture = try fixture(capacity: count)
    var machine = ConditionMachine()

    measure {
      for index in 1...count {
        let thread = UInt64(index)
        let context = UInt64(2_000 + index)
        XCTAssertTrue(fixture.acquire(thread: thread, context: context))
        guard case .queued = fixture.condition.prepareForWait(
          mutex: fixture.mutex, thread: thread, context: context)
        else {
          XCTFail("fixed waiter admission failed")
          return
        }
        XCTAssertEqual(fixture.mutex.unlock(thread: thread), .unlocked)
      }
      XCTAssertTrue(fixture.acquire(thread: 900, context: 900_001))
      XCTAssertEqual(
        fixture.condition.broadcastBlocking(
          mutex: fixture.mutex, thread: 900, machine: &machine),
        .woken(UInt32(count)))
      machine.wakes.removeAll(keepingCapacity: true)
      XCTAssertEqual(fixture.mutex.unlock(thread: 900), .unlocked)
    }
  }
}
