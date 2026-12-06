import XCTest

@testable import TarwinSync
@testable import TarwinSyncAdvanced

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
