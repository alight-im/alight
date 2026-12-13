import XCTest

@testable import TarwinSync
@testable import TarwinSyncAdvanced

// Scale benchmarks for the advanced primitives that had only behavioral
// coverage. Every rotation is self-restoring, so XCTest measurement
// repetitions measure the same steady-state population: the point is that
// each operation is bounded fixed work at maximum occupancy, never a scan of
// unrelated sleepers, free slots or queue capacity.

/// Fixed pinned storage for one counting semaphore.
private final class SemaphoreFixture: @unchecked Sendable {
  let state: UnsafeMutablePointer<KernelSemaphoreState>
  let sleepers: UnsafeMutableBufferPointer<WaitQueueSleeper>
  let head: UnsafeMutablePointer<Int>
  let tail: UnsafeMutablePointer<Int>
  let semaphore: KernelSemaphore

  init?(capacity: Int, initialPermits: UInt64 = 0, maximumPermits: UInt64 = 1 << 20) {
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
        initialPermits: initialPermits, maximumPermits: maximumPermits)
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

/// Fixed pinned storage for one resettable event.
private final class EventFixture: @unchecked Sendable {
  let state: UnsafeMutablePointer<KernelEventState>
  let sleepers: UnsafeMutableBufferPointer<WaitQueueSleeper>
  let head: UnsafeMutablePointer<Int>
  let tail: UnsafeMutablePointer<Int>
  let event: KernelEvent

  init?(capacity: Int, mode: KernelEventMode) {
    let state = UnsafeMutablePointer<KernelEventState>.allocate(capacity: 1)
    let sleepers = UnsafeMutableBufferPointer<WaitQueueSleeper>.allocate(capacity: capacity)
    let head = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let tail = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    state.initialize(to: KernelEventState())
    sleepers.initialize(repeating: WaitQueueSleeper())
    head.initialize(to: -1)
    tail.initialize(to: -1)
    guard let queue = KernelWaitQueue(sleepers: sleepers, head: head, tail: tail),
      let event = KernelEvent(state: state, queue: consume queue, mode: mode)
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
    self.event = event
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

/// Fixed pinned storage for one reusable barrier.
private final class BarrierFixture: @unchecked Sendable {
  let state: UnsafeMutablePointer<KernelBarrierState>
  let sleepers: UnsafeMutableBufferPointer<WaitQueueSleeper>
  let head: UnsafeMutablePointer<Int>
  let tail: UnsafeMutablePointer<Int>
  let barrier: KernelBarrier

  init?(capacity: Int, parties: UInt64) {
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

/// One-slot pinned parker storage.
private final class ParkerRig {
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

/// Machine whose every park answers timeout, so each blocking admission
/// exercises admission, donation, park resolution, cancellation and the
/// inheritance publication of the primitive through the blocking adapter.
private final class TimeoutMachine:
  MutexBlockingMachine, RwLockBlockingMachine, @unchecked Sendable
{
  var mutexDonations = 0
  var mutexPublications = 0
  var rwDonations = 0
  var rwPublications = 0
  var rwWakes = 0

  func parkMutex(_ ticket: MutexTicket, deadline: UInt64) -> BlockingParkEnd { .timeout }
  func wakeMutex(_ handoff: MutexHandoff) {}
  func donateMutex(_ donation: MutexDonation) { mutexDonations &+= 1 }
  func publishMutexInheritance(_ state: MutexOwnerState) { mutexPublications &+= 1 }

  func parkRw(_ ticket: RwTicket, kind: RwWaitKind, deadline: UInt64) -> BlockingParkEnd { .timeout }
  func wakeRw(_ wake: RwWake) { rwWakes &+= 1 }
  func donateRw(_ donation: RwDonation) { rwDonations &+= 1 }
  func publishRwInheritance(_ state: RwOwnerState) { rwPublications &+= 1 }
}

/// Fixed pinned storage for one work group.
private final class WorkGroupFixture: @unchecked Sendable {
  let state: UnsafeMutablePointer<KernelWorkGroupState>
  let sleepers: UnsafeMutableBufferPointer<WaitQueueSleeper>
  let head: UnsafeMutablePointer<Int>
  let tail: UnsafeMutablePointer<Int>
  let group: KernelWorkGroup

  init?(capacity: Int, initialActive: UInt64 = 0, maximumActive: UInt64 = 1 << 20) {
    let state = UnsafeMutablePointer<KernelWorkGroupState>.allocate(capacity: 1)
    let sleepers = UnsafeMutableBufferPointer<WaitQueueSleeper>.allocate(capacity: capacity)
    let head = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let tail = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    state.initialize(to: KernelWorkGroupState())
    sleepers.initialize(repeating: WaitQueueSleeper())
    head.initialize(to: -1)
    tail.initialize(to: -1)
    guard let queue = KernelWaitQueue(sleepers: sleepers, head: head, tail: tail),
      let group = KernelWorkGroup(
        state: state, queue: consume queue,
        initialActive: initialActive, maximumActive: maximumActive)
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
    self.group = group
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

/// Machine whose park and wake edges are silent. Uncontended scoped sections
/// never reach either; the machine exists only because the blocking
/// composition is typed over it.
private final class SilentWaitMachine: WaitQueueBlockingMachine, @unchecked Sendable {
  var parks = 0
  var wakes = 0

  func parkWait(_ ticket: WaitTicket, deadline: UInt64) -> BlockingParkEnd {
    parks &+= 1
    return .woken
  }

  func wakeWait(_ wake: WaitWake) { wakes &+= 1 }
}

final class AdvancedPerformanceTests: XCTestCase {

  /// Permit transfer and readmission are the semaphore's hot path. Keep the
  /// sleeper storage fully occupied and rotate one grant through it: every
  /// iteration must perform the same bounded FIFO and counting work rather
  /// than scanning the population.
  func testSemaphoreGrantRotationBenchmarkAtFixedStorageScale() throws {
    let capacity = 512
    let fixture = try XCTUnwrap(SemaphoreFixture(capacity: capacity))
    for thread in 1...UInt64(capacity) {
      guard case .queued = fixture.semaphore.wait(thread: thread, context: thread * 100)
      else { return XCTFail("initial thread \(thread) did not queue") }
    }
    XCTAssertEqual(fixture.semaphore.queuedCount(), capacity)

    var grants = 0
    var failed = false
    measure {
      for round in 0..<256 {
        var wokenThread: UInt64 = 0
        guard case .signaled(let granted, _) = fixture.semaphore.signal(
          count: 1, wake: { wokenThread = $0.thread })
        else {
          failed = true
          continue
        }
        guard granted == 1, wokenThread != 0 else {
          failed = true
          continue
        }
        grants &+= 1
        guard case .queued = fixture.semaphore.wait(
          thread: wokenThread, context: UInt64(20_000 + round))
        else {
          failed = true
          continue
        }
      }
    }
    XCTAssertFalse(failed)
    XCTAssertGreaterThan(grants, 0)
    XCTAssertEqual(fixture.semaphore.queuedCount(), capacity)
  }

  /// Cancellation unlinking is the timeout hot path. With the waiter storage
  /// fully occupied, retracting and readmitting the tail waiter must stay
  /// bounded by the intrusive links, never proportional to capacity.
  func testSemaphoreCancellationBenchmarkAtFixedStorageScale() throws {
    let capacity = 512
    let fixture = try XCTUnwrap(SemaphoreFixture(capacity: capacity))
    var tail: SemaphoreTicket?
    for thread in 1...UInt64(capacity) {
      guard case .queued(let ticket) = fixture.semaphore.wait(thread: thread, context: thread * 100)
      else { return XCTFail("initial thread \(thread) did not queue") }
      tail = ticket
    }
    guard var current = tail else { return XCTFail("tail ticket missing") }

    var failed = false
    measure {
      for round in 0..<256 {
        let thread = UInt64(capacity)
        guard fixture.semaphore.cancel(current) else {
          failed = true
          continue
        }
        guard case .queued(let ticket) = fixture.semaphore.wait(
          thread: thread, context: UInt64(30_000 + round))
        else {
          failed = true
          continue
        }
        current = ticket
      }
    }
    XCTAssertFalse(failed)
    XCTAssertEqual(fixture.semaphore.queuedCount(), capacity)
  }

  /// The complete queued park, unpark transfer and owner consumption cycle is
  /// the parking hot path beneath scheduler sleeping. Each rotation must be
  /// constant-time fixed-queue work: admission, one gated wake publication
  /// and exactly-once consumption.
  func testThreadParkerWakeConsumptionTurnoverBenchmark() throws {
    let rig = ParkerRig()
    var failed = false
    measure {
      for round in 0..<512 {
        guard case .queued(let ticket) = rig.parker.pointee.park(thread: 7, context: 8) else {
          failed = true
          continue
        }
        var wakes = 0
        guard rig.parker.pointee.unpark(ready: { _ in wakes &+= 1 }).woken == 1, wakes == 1 else {
          failed = true
          continue
        }
        let consumption = rig.parker.pointee.consumeWake(ticket)
        guard consumption.tokenConsumed else {
          failed = true
          continue
        }
        _ = round
      }
    }
    XCTAssertFalse(failed)
  }

  /// Timeout completion against an unpark race is the second parking hot
  /// path. The rotation finishes each still-queued wait before any
  /// publication, which must leave no token and retire the slot exactly once.
  func testThreadParkerTimeoutFinishTurnoverBenchmark() throws {
    let rig = ParkerRig()
    var failed = false
    measure {
      for _ in 0..<512 {
        guard case .queued(let ticket) = rig.parker.pointee.park(thread: 7, context: 8) else {
          failed = true
          continue
        }
        guard rig.parker.pointee.finish(ticket, as: .timeout) == .ended(tokenLeft: false) else {
          failed = true
          continue
        }
      }
    }
    XCTAssertFalse(failed)
    XCTAssertFalse(rig.parker.pointee.hasToken())
  }

  /// The token fast path is what an uncontended park/unpark pair costs when
  /// no sleep is needed at all: one publication and one consuming admission,
  /// both constant-time atomic work with no queue insertion.
  func testThreadParkerTokenConsumptionTurnoverBenchmark() throws {
    let rig = ParkerRig()
    var failed = false
    measure {
      for _ in 0..<512 {
        _ = rig.parker.pointee.unpark { _ in }
        guard rig.parker.pointee.park(thread: 7, context: 8) == .notified else {
          failed = true
          continue
        }
      }
    }
    XCTAssertFalse(failed)
    XCTAssertFalse(rig.parker.pointee.hasToken())
  }

  /// Scoped nonblocking token consumption is the no-sleeper hot path for
  /// callers that cannot park merely to learn that no notification exists:
  /// one constant-time atomic publication and one scoped consumption whose
  /// empty refusal would manufacture no edge-queue ticket.
  func testThreadParkerScopedTryParkTurnoverBenchmark() throws {
    let rig = ParkerRig()
    var failed = false
    measure {
      for _ in 0..<512 {
        _ = rig.parker.pointee.unpark { _ in }
        let section: ThreadParkScopedTryParkResult<Void> =
          rig.parker.pointee.withTryPark {}
        guard case .notified = consume section else {
          failed = true
          continue
        }
      }
    }
    XCTAssertFalse(failed)
    XCTAssertFalse(rig.parker.pointee.hasToken())
    XCTAssertEqual(rig.parker.pointee.queuedCount(), 0)
  }

  /// Blocking mutex timeout admission composes the primitive's admission,
  /// donation, cancellation and inheritance publication behind one scheduler
  /// boundary. Keep a maximum-size mixed-precedence queue standing while the
  /// rotating tail admission times out: every iteration must remain bounded
  /// by the intrusive heap, never by a scan of the waiter capacity.
  func testBlockingMutexTimeoutCancellationBenchmarkAtScale() {
    let capacity = 1024
    let waiters = UnsafeMutableBufferPointer<MutexWaiter>.allocate(capacity: capacity)
    let state = UnsafeMutablePointer<MutexQueueState>.allocate(capacity: 1)
    waiters.initialize(repeating: MutexWaiter())
    state.initialize(to: MutexQueueState())
    defer {
      waiters.deinitialize()
      waiters.deallocate()
      state.deinitialize(count: 1)
      state.deallocate()
    }
    guard var mutex = KernelMutex(waiters: waiters, state: state) else {
      return XCTFail("mutex setup")
    }

    XCTAssertEqual(
      mutex.lock(thread: 1, context: 101, precedence: 4, ownerRunning: false), .acquired)
    // Threads 2...capacity - 1 queue directly; the rotating tail admission of
    // thread `capacity` happens inside the measured loop.
    for thread in 2..<UInt64(capacity) {
      guard case .queued = mutex.lock(
        thread: thread, context: thread * 100,
        precedence: UInt32(5 + (thread % 7)), ownerRunning: false)
      else { return XCTFail("initial thread \(thread) did not queue") }
    }

    var failed = false
    withUnsafeMutablePointer(to: &mutex) { mutexPointer in
      measure {
        var machine = TimeoutMachine()
        for round in 0..<256 {
          guard mutexPointer.pointee.lockBlocking(
            thread: UInt64(capacity), context: UInt64(40_000 + round),
            precedence: 6, ownerRunning: false, machine: &machine) == .timeout
          else {
            failed = true
            continue
          }
        }
        XCTAssertGreaterThan(machine.mutexPublications, 0)
      }
    }
    XCTAssertFalse(failed)
  }

  /// The reader-writer blocking adapter has the same timeout composition over
  /// writer-preference admission. A standing population of writer waiters
  /// behind one owner makes the rotating tail timeout exact: cancellation
  /// recompute and inheritance publication must stay heap-bounded.
  func testBlockingRwLockWriterTimeoutBenchmarkAtScale() {
    let capacity = 1024
    let state = UnsafeMutablePointer<RwLockState>.allocate(capacity: 1)
    let readers = UnsafeMutableBufferPointer<RwReader>.allocate(capacity: 1)
    let waiters = UnsafeMutableBufferPointer<RwWaiter>.allocate(capacity: capacity)
    state.initialize(to: RwLockState())
    readers.initialize(repeating: RwReader())
    waiters.initialize(repeating: RwWaiter())
    defer {
      state.deinitialize(count: 1)
      state.deallocate()
      readers.deinitialize()
      readers.deallocate()
      waiters.deinitialize()
      waiters.deallocate()
    }
    guard var lock = KernelRwLock(state: state, readers: readers, waiters: waiters) else {
      return XCTFail("rwlock setup")
    }

    XCTAssertEqual(lock.writeLock(thread: 1, context: 101, precedence: 4), .acquired)
    for thread in 2..<UInt64(capacity) {
      guard case .queued = lock.writeLock(
        thread: thread, context: thread * 100, precedence: UInt32(5 + (thread % 7)))
      else { return XCTFail("initial writer \(thread) did not queue") }
    }

    var failed = false
    withUnsafeMutablePointer(to: &lock) { lockPointer in
      measure {
        var machine = TimeoutMachine()
        for round in 0..<256 {
          guard lockPointer.pointee.writeLockBlocking(
            thread: UInt64(capacity), context: UInt64(50_000 + round),
            precedence: 6, machine: &machine) == .timeout
          else {
            failed = true
            continue
          }
        }
        XCTAssertGreaterThan(machine.rwPublications, 0)
      }
    }
    XCTAssertFalse(failed)
  }

  /// Blocking conversion timeout composes conversion admission, scheduler
  /// park resolution, exact ticket cancellation and active-owner inheritance
  /// publication. With a maximum-size writer population already occupying the
  /// shared FIFO/heap storage, repeating that self-restoring timeout must stay
  /// bounded by intrusive heap work rather than a scan of waiter capacity.
  func testBlockingRwLockUpgradeTimeoutBenchmarkAtScale() {
    let capacity = 1024
    let state = UnsafeMutablePointer<RwLockState>.allocate(capacity: 1)
    let readers = UnsafeMutableBufferPointer<RwReader>.allocate(capacity: 2)
    let waiters = UnsafeMutableBufferPointer<RwWaiter>.allocate(capacity: capacity)
    state.initialize(to: RwLockState())
    readers.initialize(repeating: RwReader())
    waiters.initialize(repeating: RwWaiter())
    defer {
      state.deinitialize(count: 1)
      state.deallocate()
      readers.deinitialize()
      readers.deallocate()
      waiters.deinitialize()
      waiters.deallocate()
    }
    guard var lock = KernelRwLock(state: state, readers: readers, waiters: waiters) else {
      return XCTFail("rwlock upgrade benchmark setup")
    }

    XCTAssertEqual(lock.readLock(thread: 1, context: 101, precedence: 4), .acquired)
    XCTAssertEqual(lock.readLock(thread: 2, context: 202, precedence: 5), .acquired)
    for thread in 3..<UInt64(capacity + 2) {
      guard case .queued = lock.writeLock(
        thread: thread, context: thread * 100, precedence: UInt32(6 + (thread % 5)))
      else { return XCTFail("initial writer \(thread) did not queue") }
    }

    var failed = false
    withUnsafeMutablePointer(to: &lock) { lockPointer in
      measure {
        var machine = TimeoutMachine()
        for round in 0..<128 {
          guard lockPointer.pointee.upgradeReadBlocking(
            thread: 1, deadline: UInt64(60_000 + round), machine: &machine) == .timeout
          else {
            failed = true
            continue
          }
        }
        XCTAssertGreaterThan(machine.rwPublications, 0)
      }
    }
    XCTAssertFalse(failed)
  }

  /// Generation completion is the barrier's hot edge: the final arrival
  /// releases the complete committed FIFO batch inside one gate. At fixed
  /// party count the batch work is inherently per-participant; the benchmark
  /// proves admission and release stay constant-time per participant rather
  /// than scanning sleeper storage.
  func testBarrierGenerationTurnoverBenchmarkAtFixedPartyScale() throws {
    let parties = 128
    let fixture = try XCTUnwrap(BarrierFixture(capacity: parties - 1, parties: UInt64(parties)))

    var releases = 0
    var generations = 0
    var failed = false
    measure {
      for index in 1..<parties {
        guard case .queued = fixture.barrier.arrive(
          thread: UInt64(index), context: UInt64(index * 100))
        else {
          failed = true
          continue
        }
      }
      guard case .completed(_, let batch) = fixture.barrier.arrive(
        thread: UInt64(parties), context: UInt64(parties * 100),
        release: { _ in releases &+= 1 })
      else {
        failed = true
        return
      }
      guard batch == UInt32(parties - 1) else {
        failed = true
        return
      }
      generations &+= 1
    }
    XCTAssertFalse(failed)
    XCTAssertGreaterThan(generations, 0)
    XCTAssertEqual(releases, generations * (parties - 1))
    let snapshot = fixture.barrier.snapshot()
    XCTAssertEqual(snapshot.queued, 0)
    XCTAssertEqual(snapshot.arrived, 0)
  }

  /// Auto-reset direct transfer is the event's contended hot path: one signal
  /// releases exactly the oldest waiter and does not latch. Rotating the
  /// granted thread back into the full queue keeps the population exact, so
  /// each iteration measures constant-time FIFO transfer work.
  func testEventAutoResetTransferBenchmarkAtFixedStorageScale() throws {
    let capacity = 512
    let fixture = try XCTUnwrap(EventFixture(capacity: capacity, mode: .autoReset))
    for thread in 1...UInt64(capacity) {
      guard case .queued = fixture.event.wait(thread: thread, context: thread * 100)
      else { return XCTFail("initial thread \(thread) did not queue") }
    }

    var failed = false
    measure {
      for round in 0..<256 {
        var wokenThread: UInt64 = 0
        guard case .set(let grants, let latched) = fixture.event.set(
          wake: { wokenThread = $0.thread })
        else {
          failed = true
          continue
        }
        guard grants == 1, !latched, wokenThread != 0 else {
          failed = true
          continue
        }
        guard case .queued = fixture.event.wait(
          thread: wokenThread, context: UInt64(60_000 + round))
        else {
          failed = true
          continue
        }
      }
    }
    XCTAssertFalse(failed)
    XCTAssertEqual(fixture.event.queuedCount(), capacity)
  }

  /// Manual-reset broadcast releases the complete committed batch in one
  /// signal edge and latches until reset. The full publish/observe/clear
  /// cycle at fixed population is per-participant bounded work; the benchmark
  /// keeps every measurement repetition at the same occupancy.
  func testEventManualResetBroadcastBenchmarkAtFixedStorageScale() throws {
    let capacity = 256
    let fixture = try XCTUnwrap(EventFixture(capacity: capacity, mode: .manualReset))

    var releases = 0
    var cycles = 0
    var failed = false
    measure {
      for thread in 1...UInt64(capacity) {
        guard case .queued = fixture.event.wait(thread: thread, context: thread * 100)
        else {
          failed = true
          continue
        }
      }
      guard case .set(let grants, let latched) = fixture.event.set(
        wake: { _ in releases &+= 1 })
      else {
        failed = true
        return
      }
      guard grants == UInt32(capacity), latched else {
        failed = true
        return
      }
      // The latched signal is observable without queuing until reset.
      guard fixture.event.tryWait() else {
        failed = true
        return
      }
      guard fixture.event.reset() else {
        failed = true
        return
      }
      cycles &+= 1
    }
    XCTAssertFalse(failed)
    XCTAssertGreaterThan(cycles, 0)
    XCTAssertEqual(releases, cycles * capacity)
    XCTAssertEqual(fixture.event.queuedCount(), 0)
  }

  /// An uncontended scoped permit section is exactly one immediate
  /// acquisition and one publication: two constant-time gate round trips
  /// with no park, no wake and no capacity-dependent work. The measured
  /// loop pins the scoped composition to that cost rather than letting the
  /// deferred release grow into a scan or an allocation.
  func testScopedPermitUncontendedTurnoverBenchmark() throws {
    let fixture = try XCTUnwrap(
      SemaphoreFixture(capacity: 8, initialPermits: 1, maximumPermits: 1))
    var machine = SilentWaitMachine()
    var sections = 0
    var failed = false
    measure {
      for _ in 0..<1024 {
        let section: BlockingScopedPermitResult<Void> = fixture.semaphore.withPermitBlocking(
          thread: 1, context: 1, machine: &machine
        ) {}
        guard case .completed = consume section else {
          failed = true
          continue
        }
        sections &+= 1
      }
    }
    XCTAssertFalse(failed)
    XCTAssertGreaterThan(sections, 0)
    XCTAssertEqual(machine.parks, 0)
    XCTAssertEqual(machine.wakes, 0)
    XCTAssertEqual(fixture.semaphore.permitCount(), 1)
    XCTAssertEqual(fixture.semaphore.queuedCount(), 0)
  }

  /// An uncontended scoped try permit section is the same two fixed gates as
  /// blocking scoped publication with neither admission identity nor a park
  /// edge: one empty/free count test and one deferred publication. The loop
  /// pins that composition to constant-time count work with no scheduler
  /// traffic while nobody queues behind the held permit.
  func testScopedTryPermitUncontendedTurnoverBenchmark() throws {
    let fixture = try XCTUnwrap(
      SemaphoreFixture(capacity: 8, initialPermits: 1, maximumPermits: 1))
    var machine = SilentWaitMachine()
    var sections = 0
    var failed = false
    measure {
      for _ in 0..<1024 {
        let section: BlockingScopedSemaphoreTryPermitResult<Void> =
          fixture.semaphore.withTryPermitBlocking(machine: &machine) {}
        guard case .completed = consume section else {
          failed = true
          continue
        }
        sections &+= 1
      }
    }
    XCTAssertFalse(failed)
    XCTAssertGreaterThan(sections, 0)
    XCTAssertEqual(machine.parks, 0)
    XCTAssertEqual(machine.wakes, 0)
    XCTAssertEqual(fixture.semaphore.permitCount(), 1)
    XCTAssertEqual(fixture.semaphore.queuedCount(), 0)
  }

  /// An uncontended scoped work-group section is one batch-validated
  /// admission and one completion that drains an otherwise idle group: two
  /// constant-time gate round trips whose zero transition publishes no wake
  /// because no waiter exists. The measured loop pins the scoped pairing to
  /// that cost across repeated activity epochs.
  func testScopedWorkUncontendedTurnoverBenchmark() throws {
    let fixture = try XCTUnwrap(
      WorkGroupFixture(capacity: 8, initialActive: 0, maximumActive: 1))
    var machine = SilentWaitMachine()
    var sections = 0
    var failed = false
    measure {
      for _ in 0..<1024 {
        let section: BlockingScopedWorkResult<Void> = fixture.group.withActiveWorkBlocking(
          machine: &machine
        ) {}
        guard case .completed = consume section else {
          failed = true
          continue
        }
        sections &+= 1
      }
    }
    XCTAssertFalse(failed)
    XCTAssertGreaterThan(sections, 0)
    XCTAssertEqual(machine.parks, 0)
    XCTAssertEqual(machine.wakes, 0)
    XCTAssertEqual(fixture.group.snapshot().active, 0)
    XCTAssertEqual(fixture.group.snapshot().queued, 0)
  }

  /// An uncontended scoped mutex try section is exactly one immediate
  /// admission and one deferred release: two constant-time gate round trips
  /// with no spin, no park and no wake. The measured loop pins the scoped
  /// try composition to that cost rather than letting it fall back to a
  /// blocking admission or an allocation.
  func testScopedTryMutexUncontendedTurnoverBenchmark() {
    let waiters = UnsafeMutableBufferPointer<MutexWaiter>.allocate(capacity: 8)
    let state = UnsafeMutablePointer<MutexQueueState>.allocate(capacity: 1)
    waiters.initialize(repeating: MutexWaiter())
    state.initialize(to: MutexQueueState())
    defer {
      waiters.deinitialize()
      waiters.deallocate()
      state.deinitialize(count: 1)
      state.deallocate()
    }
    guard var mutex = KernelMutex(waiters: waiters, state: state) else {
      return XCTFail("mutex setup")
    }

    var machine = TimeoutMachine()
    var sections = 0
    var failed = false
    withUnsafeMutablePointer(to: &mutex) { mutexPointer in
      measure {
        for _ in 0..<1024 {
          let section: BlockingScopedMutexTryLockResult<Void> = mutexPointer.pointee.withTryLockBlocking(
            thread: 1, context: 1, precedence: 4, machine: &machine
          ) {}
          guard case .completed = consume section else {
            failed = true
            continue
          }
          sections &+= 1
        }
      }
    }
    XCTAssertFalse(failed)
    XCTAssertGreaterThan(sections, 0)
    XCTAssertEqual(mutex.currentOwner(), 0)
    XCTAssertEqual(
      mutex.tryLock(thread: 9, context: 9, precedence: 1), .acquired)
    XCTAssertEqual(mutex.unlock(thread: 9), .unlocked)
  }

  /// Uncontended scoped shared and exclusive try sections are the reader-
  /// writer lock's hot path: immediate admission plus a deferred release
  /// that publishes no wake because nothing queued behind the body. Both
  /// rotations must stay constant-time regardless of waiter capacity.
  func testScopedTryRwLockUncontendedTurnoverBenchmark() {
    let capacity = 64
    let state = UnsafeMutablePointer<RwLockState>.allocate(capacity: 1)
    let readers = UnsafeMutableBufferPointer<RwReader>.allocate(capacity: 8)
    let waiters = UnsafeMutableBufferPointer<RwWaiter>.allocate(capacity: capacity)
    state.initialize(to: RwLockState())
    readers.initialize(repeating: RwReader())
    waiters.initialize(repeating: RwWaiter())
    defer {
      state.deinitialize(count: 1)
      state.deallocate()
      readers.deinitialize()
      readers.deallocate()
      waiters.deinitialize()
      waiters.deallocate()
    }
    guard var lock = KernelRwLock(state: state, readers: readers, waiters: waiters) else {
      return XCTFail("rwlock setup")
    }

    var machine = TimeoutMachine()
    var sections = 0
    var failed = false
    withUnsafeMutablePointer(to: &lock) { lockPointer in
      measure {
        for round in 0..<512 {
          let shared: BlockingScopedRwTryLockResult<Void> = lockPointer.pointee.withTryReadLockBlocking(
            thread: 1, context: UInt64(round + 1), precedence: 4, machine: &machine
          ) {}
          guard case .completed = consume shared else {
            failed = true
            continue
          }
          let exclusive: BlockingScopedRwTryLockResult<Void> = lockPointer.pointee.withTryWriteLockBlocking(
            thread: 1, context: UInt64(round + 1), precedence: 4, machine: &machine
          ) {}
          guard case .completed = consume exclusive else {
            failed = true
            continue
          }
          sections &+= 2
        }
      }
    }
    XCTAssertFalse(failed)
    XCTAssertGreaterThan(sections, 0)
    XCTAssertEqual(machine.rwWakes, 0)
    XCTAssertEqual(
      lock.tryWriteLock(thread: 9, context: 9, precedence: 1), .acquired)
    XCTAssertEqual(lock.unlockWrite(thread: 9), .unlocked)
  }


  /// Uncontended scoped nonblocking ownership transitions are fixed gate
  /// round trips: shared try admission plus immediate conversion and write
  /// release for an upgrade, or exclusive try admission plus conversion and
  /// shared release for a downgrade. Neither rotation queues, parks, scans
  /// waiter capacity or publishes a wake on an idle lock.
  func testScopedTryRwTransitionUncontendedTurnoverBenchmark() {
    let capacity = 64
    let state = UnsafeMutablePointer<RwLockState>.allocate(capacity: 1)
    let readers = UnsafeMutableBufferPointer<RwReader>.allocate(capacity: 8)
    let waiters = UnsafeMutableBufferPointer<RwWaiter>.allocate(capacity: capacity)
    state.initialize(to: RwLockState())
    readers.initialize(repeating: RwReader())
    waiters.initialize(repeating: RwWaiter())
    defer {
      state.deinitialize(count: 1)
      state.deallocate()
      readers.deinitialize()
      readers.deallocate()
      waiters.deinitialize()
      waiters.deallocate()
    }
    guard var lock = KernelRwLock(state: state, readers: readers, waiters: waiters) else {
      return XCTFail("rwlock setup")
    }

    var machine = TimeoutMachine()
    var sections = 0
    var failed = false
    withUnsafeMutablePointer(to: &lock) { lockPointer in
      measure {
        for round in 0..<256 {
          let context = UInt64(round + 1)
          let upgrade: BlockingScopedRwTryUpgradeResult<Void> =
            lockPointer.pointee.withTryUpgradedWriteLockBlocking(
              thread: 1, context: context, precedence: 4, machine: &machine
            ) {}
          guard case .completed = consume upgrade else {
            failed = true
            continue
          }
          let downgrade: BlockingScopedRwTryDowngradeResult<Void> =
            lockPointer.pointee.withTryDowngradedReadLockBlocking(
              thread: 1, context: context, precedence: 4, machine: &machine
            ) {}
          guard case .completed = consume downgrade else {
            failed = true
            continue
          }
          sections &+= 2
        }
      }
    }
    XCTAssertFalse(failed)
    XCTAssertGreaterThan(sections, 0)
    XCTAssertEqual(machine.rwWakes, 0)
    XCTAssertEqual(
      lock.tryWriteLock(thread: 9, context: 9, precedence: 1), .acquired)
    XCTAssertEqual(lock.unlockWrite(thread: 9), .unlocked)
  }

}
