import Synchronization
import XCTest
@testable import TarwinSync

final class KernelLockTests: XCTestCase {
  private func withMutex(_ body: (borrowing KernelMutex) -> Void) {
    let waiters = UnsafeMutableBufferPointer<MutexWaiter>.allocate(capacity: 4)
    let state = UnsafeMutablePointer<MutexQueueState>.allocate(capacity: 1)
    waiters.initialize(repeating: MutexWaiter())
    state.initialize(to: MutexQueueState())
    defer {
      waiters.deinitialize()
      waiters.deallocate()
      state.deinitialize(count: 1)
      state.deallocate()
    }
    guard let mutex = KernelMutex(waiters: waiters, state: state) else {
      return XCTFail("mutex setup")
    }
    body(mutex)
  }

  func testMutexHandsOffInFIFOOrderAndInheritsHighestWaiter() {
    withMutex { mutex in
      XCTAssertEqual(
        mutex.lock(thread: 1, context: 101, precedence: 5, ownerRunning: false), .acquired)
      XCTAssertEqual(
        mutex.ownerState(thread: 1),
        MutexOwnerState(
          thread: 1, context: 101, basePrecedence: 5,
          inheritedContext: 101, inheritedPrecedence: 5))
      XCTAssertNil(mutex.ownerState(thread: 2))
      XCTAssertNil(mutex.ownerState(thread: 0))

      var ticket2: MutexTicket?
      var ticket3: MutexTicket?
      switch mutex.lock(thread: 2, context: 202, precedence: 5, ownerRunning: false) {
      case .queued(let ticket, let donation):
        ticket2 = ticket
        XCTAssertNil(donation)
      default: XCTFail("second thread did not queue")
      }
      switch mutex.lock(thread: 3, context: 303, precedence: 9, ownerRunning: false) {
      case .queued(let ticket, let donation):
        ticket3 = ticket
        XCTAssertEqual(donation, MutexDonation(owner: 1, context: 303, precedence: 9))
      default: XCTFail("third thread did not queue")
      }
      guard let first = ticket2, let second = ticket3 else { return }
      XCTAssertEqual(mutex.currentInheritedContext(), 303)

      switch mutex.unlock(thread: 1) {
      case .handedOff(let handoff):
        XCTAssertEqual(handoff.ticket, first)
        XCTAssertEqual(handoff.thread, 2)
        XCTAssertEqual(handoff.context, 202)
        XCTAssertEqual(handoff.inheritedPrecedence, 9)
        XCTAssertEqual(handoff.inheritedContext, 303)
      default: XCTFail("missing FIFO handoff")
      }
      XCTAssertFalse(mutex.cancel(first))
      XCTAssertTrue(mutex.cancel(second))
      XCTAssertEqual(mutex.currentInheritedContext(), 202)
      XCTAssertEqual(mutex.currentInheritedPrecedence(), 5)
      XCTAssertEqual(
        mutex.ownerState(thread: 2),
        MutexOwnerState(
          thread: 2, context: 202, basePrecedence: 5,
          inheritedContext: 202, inheritedPrecedence: 5))
      XCTAssertNil(mutex.ownerState(thread: 1))
      XCTAssertEqual(mutex.unlock(thread: 1), .invalid)
      XCTAssertEqual(mutex.unlock(thread: 2), .unlocked)
    }
  }


  func testMutexHandoffStaysFifoAcrossCancelledSlotReuse() {
    withMutex { mutex in
      XCTAssertEqual(mutex.lock(thread: 1, context: 101, precedence: 5, ownerRunning: false), .acquired)
      var tickets: [MutexTicket] = []
      for thread: UInt64 in [2, 3, 4] {
        guard case .queued(let ticket, _) = mutex.lock(
          thread: thread, context: thread * 100 + 3, precedence: 6, ownerRunning: false)
        else { return XCTFail("thread did not queue") }
        tickets.append(ticket)
      }
      XCTAssertTrue(mutex.cancel(tickets[0]))
      var fifthTicket: MutexTicket?
      guard case .queued(let fifth, _) = mutex.lock(thread: 5, context: 503, precedence: 6, ownerRunning: false)
      else { return XCTFail("cancelled slot was not reusable") }
      fifthTicket = fifth
      XCTAssertNotEqual(fifth, tickets[0])
      XCTAssertEqual(fifth.slot, tickets[0].slot)

      guard case .handedOff(let first) = mutex.unlock(thread: 1)
      else { return XCTFail("missing first handoff") }
      XCTAssertEqual(first.ticket, tickets[1])
      XCTAssertEqual(first.thread, 3)
      guard case .handedOff(let second) = mutex.unlock(thread: 3)
      else { return XCTFail("missing second handoff") }
      XCTAssertEqual(second.ticket, tickets[2])
      XCTAssertEqual(second.thread, 4)
      guard case .handedOff(let third) = mutex.unlock(thread: 4)
      else { return XCTFail("missing third handoff") }
      XCTAssertEqual(third.ticket, fifthTicket!)
      XCTAssertEqual(third.thread, 5)
      XCTAssertEqual(mutex.unlock(thread: 5), .unlocked)
    }
  }

  func testMutexInheritanceFollowsHighestRemainingWaiterAfterHeapRemovals() {
    withMutex { mutex in
      XCTAssertEqual(mutex.lock(thread: 1, context: 101, precedence: 5, ownerRunning: false), .acquired)
      var tickets: [MutexTicket] = []
      let arrivals: [(UInt64, UInt64, UInt32)] = [(2, 202, 5), (3, 303, 9), (4, 404, 7), (5, 505, 8)]
      for item in arrivals {
        guard case .queued(let ticket, _) = mutex.lock(
          thread: item.0, context: item.1, precedence: item.2, ownerRunning: false)
        else { return XCTFail("thread did not queue") }
        tickets.append(ticket)
      }
      XCTAssertEqual(mutex.currentInheritedPrecedence(), 9)
      XCTAssertTrue(mutex.cancel(tickets[1]))
      XCTAssertEqual(mutex.currentInheritedPrecedence(), 8)
      XCTAssertEqual(mutex.currentInheritedContext(), 505)
      XCTAssertTrue(mutex.cancel(tickets[3]))
      XCTAssertEqual(mutex.currentInheritedPrecedence(), 7)
      XCTAssertEqual(mutex.currentInheritedContext(), 404)
      XCTAssertTrue(mutex.cancel(tickets[2]))
      XCTAssertEqual(mutex.currentInheritedPrecedence(), 5)
      XCTAssertEqual(mutex.currentInheritedContext(), 101)
    }
  }

  func testMutexCancellationPublishesExactOwnerStateInsideTheGate() {
    withMutex { mutex in
      XCTAssertEqual(mutex.lock(thread: 1, context: 101, precedence: 5, ownerRunning: false), .acquired)
      var low: MutexTicket?
      var high: MutexTicket?
      guard case .queued(let lowTicket, _) = mutex.lock(
        thread: 2, context: 202, precedence: 5, ownerRunning: false),
        case .queued(let highTicket, _) = mutex.lock(
          thread: 3, context: 303, precedence: 9, ownerRunning: false)
      else { return XCTFail("waiters did not queue") }
      low = lowTicket
      high = highTicket
      guard case .handedOff(let handoff) = mutex.unlock(thread: 1)
      else { return XCTFail("missing handoff") }
      XCTAssertEqual(handoff.ticket, low!)
      XCTAssertEqual(handoff.thread, 2)

      var publications: [MutexOwnerState] = []
      XCTAssertTrue(mutex.cancel(high!, publishInheritance: { publications.append($0) }))
      XCTAssertEqual(publications, [
        MutexOwnerState(
          thread: 2, context: 202, basePrecedence: 5,
          inheritedContext: 202, inheritedPrecedence: 5)
      ])
      publications.removeAll()
      XCTAssertFalse(mutex.cancel(high!, publishInheritance: { publications.append($0) }))
      XCTAssertTrue(publications.isEmpty)
      XCTAssertFalse(mutex.cancel(low!))
      XCTAssertEqual(mutex.unlock(thread: 2), .unlocked)
    }
  }

  func testMutexAdaptiveSpinIsBoundedByOwnerRunningState() {
    XCTAssertEqual(KernelMutex.adaptiveSpinLimit(ownerRunning: true), 64)
    XCTAssertEqual(KernelMutex.adaptiveSpinLimit(ownerRunning: false), 0)
  }

  /// A try acquisition never queues and therefore can never overtake the
  /// sleeping FIFO chain. Contention leaves handoff to the earliest sleeper,
  /// while success after release has exactly normal ownership and release.
  func testMutexTryLockNeverOvertakesQueuedWaiter() {
    withMutex { mutex in
      XCTAssertEqual(mutex.tryLock(thread: 1, context: 101, precedence: 5), .acquired)
      XCTAssertEqual(mutex.tryLock(thread: 1, context: 101, precedence: 5), .invalid)
      XCTAssertEqual(mutex.tryLock(thread: 3, context: 303, precedence: 9), .contended)
      guard case .queued(let ticket, _) = mutex.lock(
        thread: 2, context: 202, precedence: 6, ownerRunning: false)
      else { return XCTFail("second thread did not queue") }
      XCTAssertEqual(mutex.tryLock(thread: 3, context: 303, precedence: 9), .contended)
      guard case .handedOff(let handoff) = mutex.unlock(thread: 1)
      else { return XCTFail("missing handoff") }
      XCTAssertEqual(handoff.ticket, ticket)
      XCTAssertEqual(handoff.thread, 2)
      XCTAssertFalse(mutex.cancel(ticket))
      XCTAssertEqual(mutex.unlock(thread: 2), .unlocked)
      XCTAssertEqual(mutex.tryLock(thread: 3, context: 303, precedence: 9), .acquired)
      XCTAssertEqual(mutex.currentOwner(), 3)
      XCTAssertEqual(mutex.unlock(thread: 3), .unlocked)
    }
  }

  /// The interrupt form is the same nonblocking acquisition with the exact
  /// caller token restored around only the mutex state gate.
  func testMutexTryLockInterruptsRestoresExactToken() {
    withMutex { mutex in
      var events: [String] = []
      XCTAssertEqual(
        mutex.tryLockInterrupts(
          thread: 1, context: 101, precedence: 5,
          mask: {
            events.append("mask")
            return 44
          },
          restore: { events.append("restore:\($0)") }),
        .acquired)
      XCTAssertEqual(events, ["mask", "restore:44"])
      XCTAssertEqual(mutex.unlock(thread: 1), .unlocked)
    }
  }

  /// Concurrent exercise rig for a primitive whose correctness is the test
  /// subject. The pointer is shared only because Foundation threads require a
  /// sendable capture; every thread is joined before storage is deinitialized.
  private final class MutexStressRig: @unchecked Sendable {
    let mutex: UnsafeMutablePointer<KernelMutex>
    let waiters: UnsafeMutableBufferPointer<MutexWaiter>
    let state: UnsafeMutablePointer<MutexQueueState>
    let failure = Atomic<UInt64>(0)

    init?() {
      waiters = UnsafeMutableBufferPointer<MutexWaiter>.allocate(capacity: 4)
      state = UnsafeMutablePointer<MutexQueueState>.allocate(capacity: 1)
      waiters.initialize(repeating: MutexWaiter())
      state.initialize(to: MutexQueueState())
      guard let value = KernelMutex(waiters: waiters, state: state) else {
        return nil
      }
      mutex = UnsafeMutablePointer<KernelMutex>.allocate(capacity: 1)
      mutex.initialize(to: value)
    }

    deinit {
      mutex.deinitialize(count: 1)
      mutex.deallocate()
      waiters.deinitialize()
      waiters.deallocate()
      state.deinitialize(count: 1)
      state.deallocate()
    }

    func exercise(thread: UInt64, context: UInt64, iterations: Int) {
      for _ in 0..<iterations {
        if failure.load(ordering: .acquiring) != 0 { return }
        switch mutex.pointee.lock(thread: thread, context: context, precedence: 100, ownerRunning: true) {
        case .acquired:
          if mutex.pointee.currentInheritedContext() != context
            || mutex.pointee.currentInheritedPrecedence() != 100
          {
            failure.store(thread, ordering: .releasing)
            return
          }
          _ = mutex.pointee.unlock(thread: thread)
        case .queued(let ticket, _):
          if !mutex.pointee.cancel(ticket), mutex.pointee.currentOwner() == thread {
            if mutex.pointee.currentInheritedContext() != context
              || mutex.pointee.currentInheritedPrecedence() != 100
            {
              failure.store(thread, ordering: .releasing)
              return
            }
            _ = mutex.pointee.unlock(thread: thread)
          }
        case .full, .invalid:
          failure.store(thread | 0x100, ordering: .releasing)
          return
        }
      }
    }
  }

  func testMutexOwnershipPublicationPreservesInheritedStateUnderContention() {
    guard let rig = MutexStressRig() else { return XCTFail("stress mutex setup") }
    let first = Thread { rig.exercise(thread: 1, context: 101, iterations: 20_000) }
    let second = Thread { rig.exercise(thread: 2, context: 202, iterations: 20_000) }
    first.start()
    second.start()
    while !first.isFinished || !second.isFinished {
      Thread.sleep(forTimeInterval: 0.001)
    }
    XCTAssertEqual(rig.failure.load(ordering: .acquiring), 0)
  }

  private func withRwLock(_ body: (borrowing KernelRwLock) -> Void) {
    let state = UnsafeMutablePointer<RwLockState>.allocate(capacity: 1)
    let readers = UnsafeMutableBufferPointer<RwReader>.allocate(capacity: 2)
    let waiters = UnsafeMutableBufferPointer<RwWaiter>.allocate(capacity: 4)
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
    guard let lock = KernelRwLock(state: state, readers: readers, waiters: waiters) else {
      return XCTFail("rwlock setup")
    }
    body(lock)
  }

  /// Heap-pinned mutex for a deterministic gate-contention race. The
  /// noncopyable primitive stays in pinned storage while the sendable test
  /// object is captured by the contending thread.
  private final class MutexGatePauseRig: @unchecked Sendable {
    let state: UnsafeMutablePointer<MutexQueueState>
    let waiters: UnsafeMutableBufferPointer<MutexWaiter>
    let mutex: UnsafeMutablePointer<KernelMutex>
    let pauses = Atomic<Int>(0)
    let contenderSawContention = Atomic<Int>(0)

    init?() {
      state = UnsafeMutablePointer<MutexQueueState>.allocate(capacity: 1)
      waiters = UnsafeMutableBufferPointer<MutexWaiter>.allocate(capacity: 3)
      state.initialize(to: MutexQueueState())
      waiters.initialize(repeating: MutexWaiter())
      guard let value = KernelMutex(waiters: waiters, state: state) else {
        state.deinitialize(count: 1)
        state.deallocate()
        waiters.deinitialize()
        waiters.deallocate()
        return nil
      }
      mutex = UnsafeMutablePointer<KernelMutex>.allocate(capacity: 1)
      mutex.initialize(to: value)
    }

    deinit {
      mutex.deinitialize(count: 1)
      mutex.deallocate()
      state.deinitialize(count: 1)
      state.deallocate()
      waiters.deinitialize()
      waiters.deallocate()
    }

    func contendForGate() {
      if mutex.pointee.tryLock(
        pause: { pauses.wrappingAdd(1, ordering: .relaxed) },
        thread: 3, context: 303, precedence: 6) == .contended
      {
        contenderSawContention.store(1, ordering: .relaxed)
      }
    }
  }

  /// The mutex's relaxation hint shapes both adaptive ownership spinning and
  /// contention on the short internal state gate. Uncontended try admission
  /// and release remain silent. Holding the gate inside cancellation's
  /// inheritance publication makes the retry exact: the competing try cannot
  /// enter except through the caller-shaped gate-contention path, and it then
  /// observes the still-active owner rather than queueing.
  func testMutexPauseShapesInternalGateContentionOnly() {
    guard let rig = MutexGatePauseRig() else { return XCTFail("mutex pause rig setup") }
    var fastPauses = 0
    XCTAssertEqual(
      rig.mutex.pointee.tryLock(
        pause: { fastPauses += 1 },
        thread: 4, context: 404, precedence: 2),
      .acquired)
    XCTAssertEqual(
      rig.mutex.pointee.unlock(pause: { fastPauses += 1 }, thread: 4), .unlocked)
    XCTAssertEqual(fastPauses, 0)

    XCTAssertEqual(
      rig.mutex.pointee.lock(thread: 1, context: 101, precedence: 4, ownerRunning: false),
      .acquired)
    guard case .queued(let ticket, _) = rig.mutex.pointee.lock(
      thread: 2, context: 202, precedence: 7, ownerRunning: false)
    else { return XCTFail("waiter did not queue") }

    let contender = Thread { rig.contendForGate() }
    var observedPauseInsideGate = false
    XCTAssertTrue(
      rig.mutex.pointee.cancel(ticket) { _ in
        contender.start()
        var spins = 0
        while rig.pauses.load(ordering: .relaxed) == 0, spins < 200_000_000 {
          spins += 1
        }
        observedPauseInsideGate = rig.pauses.load(ordering: .relaxed) != 0
      })
    while !contender.isFinished { Thread.sleep(forTimeInterval: 0.001) }

    XCTAssertTrue(observedPauseInsideGate)
    XCTAssertGreaterThan(rig.pauses.load(ordering: .relaxed), 0)
    XCTAssertEqual(rig.contenderSawContention.load(ordering: .relaxed), 1)
    XCTAssertEqual(rig.mutex.pointee.unlock(thread: 1), .unlocked)
  }

  /// Heap-pinned reader-writer lock for a deterministic gate-contention race.
  /// Foundation threads require a sendable capture; every thread is joined
  /// before this storage is deinitialized.
  private final class RwGatePauseRig: @unchecked Sendable {
    let state: UnsafeMutablePointer<RwLockState>
    let readers: UnsafeMutableBufferPointer<RwReader>
    let waiters: UnsafeMutableBufferPointer<RwWaiter>
    let lock: UnsafeMutablePointer<KernelRwLock>
    let pauses = Atomic<Int>(0)
    let contenderQueued = Atomic<Int>(0)

    init?() {
      state = UnsafeMutablePointer<RwLockState>.allocate(capacity: 1)
      readers = UnsafeMutableBufferPointer<RwReader>.allocate(capacity: 3)
      waiters = UnsafeMutableBufferPointer<RwWaiter>.allocate(capacity: 4)
      state.initialize(to: RwLockState())
      readers.initialize(repeating: RwReader())
      waiters.initialize(repeating: RwWaiter())
      guard let value = KernelRwLock(state: state, readers: readers, waiters: waiters) else {
        state.deinitialize(count: 1)
        state.deallocate()
        readers.deinitialize()
        readers.deallocate()
        waiters.deinitialize()
        waiters.deallocate()
        return nil
      }
      lock = UnsafeMutablePointer<KernelRwLock>.allocate(capacity: 1)
      lock.initialize(to: value)
    }

    deinit {
      lock.deinitialize(count: 1)
      lock.deallocate()
      state.deinitialize(count: 1)
      state.deallocate()
      readers.deinitialize()
      readers.deallocate()
      waiters.deinitialize()
      waiters.deallocate()
    }

    func contendForGate() {
      if case .queued = lock.pointee.readLock(
        pause: { pauses.wrappingAdd(1, ordering: .relaxed) },
        thread: 4, context: 404, precedence: 3)
      {
        contenderQueued.store(1, ordering: .relaxed)
      }
    }
  }

  /// The shaped hint belongs to the short internal state gate, not to
  /// reader-writer ownership waiting. An uncontended admission, release and
  /// even semantic queueing remain silent. Holding the gate inside wake
  /// publication then makes the race exact: the competing admission cannot
  /// enter except through the caller-shaped retry path.
  func testRwLockPauseShapesInternalGateContentionOnly() {
    guard let rig = RwGatePauseRig() else { return XCTFail("rwlock pause rig setup") }
    var fastPauses = 0
    XCTAssertEqual(
      rig.lock.pointee.readLock(
        pause: { fastPauses += 1 },
        thread: 5, context: 505, precedence: 2),
      .acquired)
    XCTAssertEqual(
      rig.lock.pointee.unlockRead(pause: { fastPauses += 1 }, thread: 5), .unlocked)
    XCTAssertEqual(fastPauses, 0)

    XCTAssertEqual(rig.lock.pointee.readLock(thread: 1, context: 101, precedence: 4), .acquired)
    var queuedPauses = 0
    guard case .queued = rig.lock.pointee.writeLock(
      pause: { queuedPauses += 1 },
      thread: 3, context: 303, precedence: 8)
    else { return XCTFail("writer did not queue") }
    XCTAssertEqual(queuedPauses, 0)

    let contender = Thread { rig.contendForGate() }
    var observedPauseInsideGate = false
    XCTAssertEqual(
      rig.lock.pointee.unlockRead(thread: 1) { _ in
        contender.start()
        var spins = 0
        while rig.pauses.load(ordering: .relaxed) == 0, spins < 200_000_000 {
          spins += 1
        }
        observedPauseInsideGate = rig.pauses.load(ordering: .relaxed) != 0
      },
      .handedOff)
    while !contender.isFinished { Thread.sleep(forTimeInterval: 0.001) }

    XCTAssertTrue(observedPauseInsideGate)
    XCTAssertGreaterThan(rig.pauses.load(ordering: .relaxed), 0)
    XCTAssertEqual(rig.contenderQueued.load(ordering: .relaxed), 1)

    var wakes: [RwWake] = []
    XCTAssertEqual(rig.lock.pointee.unlockWrite(thread: 3, wake: { wakes.append($0) }), .handedOff)
    XCTAssertEqual(wakes.map(\.thread), [4])
    XCTAssertEqual(rig.lock.pointee.unlockRead(thread: 4), .unlocked)
  }

  /// Nonblocking shared admission uses the same fixed owner storage as a
  /// sleeping fast-path reader, reports capacity separately from contention
  /// and then honors writer preference instead of overtaking the writer.
  func testRwTryReadDistinguishesCapacityAndWriterPreference() {
    withRwLock { lock in
      XCTAssertEqual(lock.tryReadLock(thread: 1, context: 101, precedence: 4), .acquired)
      XCTAssertEqual(lock.tryReadLock(thread: 2, context: 202, precedence: 5), .acquired)
      XCTAssertEqual(lock.tryReadLock(thread: 3, context: 303, precedence: 6), .full)
      guard case .queued = lock.writeLock(thread: 4, context: 404, precedence: 8)
      else { return XCTFail("writer did not queue") }
      XCTAssertEqual(lock.unlockRead(thread: 1), .unlocked)
      XCTAssertEqual(lock.tryReadLock(thread: 3, context: 303, precedence: 6), .contended)
      var wakes: [RwWake] = []
      XCTAssertEqual(lock.unlockRead(thread: 2) { wakes.append($0) }, .handedOff)
      XCTAssertEqual(wakes.map(\.thread), [4])
      XCTAssertEqual(lock.tryWriteLock(thread: 5, context: 505, precedence: 7), .contended)
      XCTAssertEqual(lock.unlockWrite(thread: 4), .unlocked)
      XCTAssertEqual(lock.tryWriteLock(thread: 5, context: 505, precedence: 7), .acquired)
      XCTAssertEqual(lock.tryWriteLock(thread: 5, context: 505, precedence: 7), .invalid)
      XCTAssertEqual(lock.tryReadLock(thread: 6, context: 606, precedence: 3), .contended)
      XCTAssertEqual(lock.unlockWrite(thread: 5), .unlocked)
      XCTAssertEqual(lock.tryReadLock(thread: 6, context: 606, precedence: 3), .acquired)
      XCTAssertEqual(lock.tryReadLock(thread: 6, context: 606, precedence: 3), .invalid)
      XCTAssertEqual(lock.unlockRead(thread: 6), .unlocked)
    }
  }

  /// Interrupt-safe try forms preserve exact token pairing. Success is real
  /// ownership, and failure neither consumes waiter storage nor wakes or
  /// reorders any sleeper.
  func testRwTryLockInterruptsRestoreExactTokens() {
    withRwLock { lock in
      var events: [String] = []
      XCTAssertEqual(
        lock.tryWriteLockInterrupts(
          thread: 1, context: 101, precedence: 4,
          mask: {
            events.append("mask")
            return 55
          },
          restore: { events.append("restore:\($0)") }),
        .acquired)
      XCTAssertEqual(events, ["mask", "restore:55"])
      XCTAssertEqual(
        lock.tryReadLockInterrupts(
          thread: 2, context: 202, precedence: 5,
          mask: {
            events.append("mask")
            return 56
          },
          restore: { events.append("restore:\($0)") }),
        .contended)
      XCTAssertEqual(events, ["mask", "restore:55", "mask", "restore:56"])
      XCTAssertEqual(lock.unlockWrite(thread: 1), .unlocked)
    }
  }

  func testRwLockPrefersWriterAndThenWakesQueuedReaders() {
    withRwLock { lock in
      XCTAssertEqual(lock.readLock(thread: 1, context: 101, precedence: 4), .acquired)
      XCTAssertEqual(lock.readLock(thread: 2, context: 202, precedence: 5), .acquired)

      var donations: [RwDonation] = []
      var writerTicket: RwTicket?
      switch lock.writeLock(thread: 3, context: 303, precedence: 8, donate: { donations.append($0) }) {
      case .queued(let ticket): writerTicket = ticket
      default: XCTFail("writer did not queue")
      }
      XCTAssertEqual(donations, [
        RwDonation(owner: 1, context: 303, precedence: 8),
        RwDonation(owner: 2, context: 303, precedence: 8),
      ])

      var readerTicket: RwTicket?
      switch lock.readLock(thread: 4, context: 404, precedence: 3) {
      case .queued(let ticket): readerTicket = ticket
      default: XCTFail("reader bypassed waiting writer")
      }

      var wakes: [RwWake] = []
      XCTAssertEqual(lock.unlockRead(thread: 1, wake: { wakes.append($0) }), .unlocked)
      XCTAssertTrue(wakes.isEmpty)
      XCTAssertEqual(lock.unlockRead(thread: 2, wake: { wakes.append($0) }), .handedOff)
      XCTAssertEqual(wakes, [RwWake(ticket: writerTicket!, kind: .write, thread: 3, context: 303, inheritedContext: 303, inheritedPrecedence: 8)])

      wakes.removeAll()
      XCTAssertEqual(lock.unlockWrite(thread: 3, wake: { wakes.append($0) }), .handedOff)
      XCTAssertEqual(wakes, [RwWake(ticket: readerTicket!, kind: .read, thread: 4, context: 404, inheritedContext: 404, inheritedPrecedence: 3)])
      XCTAssertEqual(lock.unlockRead(thread: 4), .unlocked)
    }
  }

  func testRwLockReaderOwnerSlotsAreNotASemanticReaderLimit() {
    withRwLock { lock in
      XCTAssertEqual(lock.readLock(thread: 1, context: 101, precedence: 4), .acquired)
      XCTAssertEqual(lock.readLock(thread: 2, context: 202, precedence: 4), .acquired)
      var thirdTicket: RwTicket?
      var fourthTicket: RwTicket?
      guard case .queued(let third) = lock.readLock(thread: 3, context: 303, precedence: 4),
        case .queued(let fourth) = lock.readLock(thread: 4, context: 404, precedence: 4)
      else { return XCTFail("readers did not wait for owner slots") }
      thirdTicket = third
      fourthTicket = fourth

      var wakes: [RwWake] = []
      XCTAssertEqual(lock.unlockRead(thread: 1, wake: { wakes.append($0) }), .handedOff)
      XCTAssertEqual(wakes, [RwWake(ticket: thirdTicket!, kind: .read, thread: 3, context: 303, inheritedContext: 303, inheritedPrecedence: 4)])
      XCTAssertEqual(lock.unlockRead(thread: 2, wake: { wakes.append($0) }), .handedOff)
      XCTAssertEqual(wakes, [
        RwWake(ticket: thirdTicket!, kind: .read, thread: 3, context: 303, inheritedContext: 303, inheritedPrecedence: 4),
        RwWake(ticket: fourthTicket!, kind: .read, thread: 4, context: 404, inheritedContext: 404, inheritedPrecedence: 4),
      ])
      XCTAssertEqual(lock.unlockRead(thread: 3), .unlocked)
      XCTAssertEqual(lock.unlockRead(thread: 4), .unlocked)
    }
  }

  func testRwLockCancellingOnlyWriterWakesReadersBlockedByWriterPreference() {
    withRwLock { lock in
      XCTAssertEqual(lock.readLock(thread: 1, context: 101, precedence: 4), .acquired)
      var writerTicket: RwTicket?
      switch lock.writeLock(thread: 2, context: 202, precedence: 6) {
      case .queued(let ticket): writerTicket = ticket
      default: return XCTFail("writer did not queue")
      }
      var readerTicket: RwTicket?
      guard case .queued(let queuedReader) = lock.readLock(thread: 3, context: 303, precedence: 4)
      else { return XCTFail("reader did not queue behind writer") }
      readerTicket = queuedReader
      guard let writerTicket else { return XCTFail("writer ticket missing") }

      var wakes: [RwWake] = []
      XCTAssertTrue(lock.cancel(writerTicket, wake: { wakes.append($0) }))
      XCTAssertEqual(wakes, [RwWake(ticket: readerTicket!, kind: .read, thread: 3, context: 303, inheritedContext: 303, inheritedPrecedence: 4)])
      XCTAssertEqual(lock.unlockRead(thread: 1), .unlocked)
      XCTAssertEqual(lock.unlockRead(thread: 3), .unlocked)
    }
  }

  func testRwLockCancellationPublishesExistingOwnersBeforeGrantWakes() {
    withRwLock { lock in
      XCTAssertEqual(lock.readLock(thread: 1, context: 101, precedence: 4), .acquired)
      var writer: RwTicket?
      var highReader: RwTicket?
      guard case .queued(let writerTicket) = lock.writeLock(thread: 2, context: 202, precedence: 6),
        case .queued(let cancelledReader) = lock.readLock(thread: 3, context: 303, precedence: 9),
        case .queued(let readerTicket) = lock.readLock(thread: 4, context: 404, precedence: 7),
        case .queued = lock.readLock(thread: 5, context: 505, precedence: 8)
      else { return XCTFail("waiters did not queue") }
      writer = writerTicket
      highReader = readerTicket

      var publications: [RwOwnerState] = []
      var wakes: [RwWake] = []
      XCTAssertTrue(lock.cancel(
        cancelledReader,
        wake: { wakes.append($0) },
        publishInheritance: { publications.append($0) }))
      XCTAssertEqual(publications, [
        RwOwnerState(
          thread: 1, context: 101, basePrecedence: 4,
          inheritedContext: 505, inheritedPrecedence: 8)
      ])
      XCTAssertTrue(wakes.isEmpty)

      var events: [String] = []
      publications.removeAll()
      XCTAssertTrue(lock.cancel(
        writer!,
        wake: {
          wakes.append($0)
          events.append("wake\($0.thread)")
        },
        publishInheritance: {
          publications.append($0)
          events.append("publish\($0.thread)")
        }))
      // Reader capacity 2 leaves thread 5 queued when thread 4 takes the
      // final owner slot. Both active owners therefore keep thread 5's exact
      // donation, and thread 4's wake carries that same serialized state.
      XCTAssertEqual(events, ["publish1", "publish4", "wake4"])
      XCTAssertEqual(publications, [
        RwOwnerState(
          thread: 1, context: 101, basePrecedence: 4,
          inheritedContext: 505, inheritedPrecedence: 8),
        RwOwnerState(
          thread: 4, context: 404, basePrecedence: 7,
          inheritedContext: 505, inheritedPrecedence: 8),
      ])
      XCTAssertEqual(wakes, [
        RwWake(
          ticket: readerTicket, kind: .read, thread: 4, context: 404,
          inheritedContext: 505, inheritedPrecedence: 8)
      ])

      events.removeAll()
      publications.removeAll()
      XCTAssertFalse(lock.cancel(
        writer!,
        publishInheritance: {
          publications.append($0)
          events.append("publish\($0.thread)")
        }))
      XCTAssertTrue(events.isEmpty)
      XCTAssertTrue(publications.isEmpty)
      XCTAssertNotNil(highReader)
      XCTAssertEqual(lock.unlockRead(thread: 1), .handedOff)
      XCTAssertEqual(lock.unlockRead(thread: 4), .unlocked)
      XCTAssertEqual(lock.unlockRead(thread: 5), .unlocked)
    }
  }

  func testRwLockWritersStayFifoAcrossCancelledSlotReuse() {
    withRwLock { lock in
      XCTAssertEqual(lock.readLock(thread: 1, context: 101, precedence: 4), .acquired)
      XCTAssertEqual(lock.readLock(thread: 2, context: 202, precedence: 4), .acquired)

      var tickets: [RwTicket] = []
      for thread: UInt64 in [3, 4, 5] {
        guard case .queued(let ticket) = lock.writeLock(
          thread: thread, context: thread * 100 + 3, precedence: 6)
        else { return XCTFail("writer did not queue") }
        tickets.append(ticket)
      }
      XCTAssertTrue(lock.cancel(tickets[0]))
      var sixthTicket: RwTicket?
      guard case .queued(let sixth) = lock.writeLock(thread: 6, context: 603, precedence: 6)
      else { return XCTFail("cancelled writer slot was not reusable") }
      sixthTicket = sixth
      XCTAssertNotEqual(sixth, tickets[0])
      XCTAssertEqual(sixth.slot, tickets[0].slot)

      var wakes: [RwWake] = []
      XCTAssertEqual(lock.unlockRead(thread: 1, wake: { wakes.append($0) }), .unlocked)
      XCTAssertEqual(lock.unlockRead(thread: 2, wake: { wakes.append($0) }), .handedOff)
      XCTAssertEqual(wakes, [RwWake(ticket: tickets[1], kind: .write, thread: 4, context: 403, inheritedContext: 403, inheritedPrecedence: 6)])

      wakes.removeAll()
      XCTAssertEqual(lock.unlockWrite(thread: 4, wake: { wakes.append($0) }), .handedOff)
      XCTAssertEqual(wakes, [RwWake(ticket: tickets[2], kind: .write, thread: 5, context: 503, inheritedContext: 503, inheritedPrecedence: 6)])

      wakes.removeAll()
      XCTAssertEqual(lock.unlockWrite(thread: 5, wake: { wakes.append($0) }), .handedOff)
      XCTAssertEqual(wakes, [RwWake(ticket: sixthTicket!, kind: .write, thread: 6, context: 603, inheritedContext: 603, inheritedPrecedence: 6)])
      XCTAssertEqual(lock.unlockWrite(thread: 6), .unlocked)
    }
  }

  func testRwLockCancellationRestoresOwnerInheritance() {
    withRwLock { lock in
      XCTAssertEqual(lock.readLock(thread: 1, context: 101, precedence: 4), .acquired)
      XCTAssertEqual(lock.readLock(thread: 2, context: 202, precedence: 5), .acquired)

      var writerTicket: RwTicket?
      switch lock.writeLock(thread: 3, context: 303, precedence: 8) {
      case .queued(let ticket): writerTicket = ticket
      default: XCTFail("writer did not queue")
      }
      var readerTicket: RwTicket?
      switch lock.readLock(thread: 4, context: 404, precedence: 9) {
      case .queued(let ticket): readerTicket = ticket
      default: XCTFail("reader did not queue behind writer")
      }
      guard let writerTicket, let readerTicket else { return }

      XCTAssertEqual(
        lock.ownerState(thread: 1),
        RwOwnerState(
          thread: 1, context: 101, basePrecedence: 4,
          inheritedContext: 404, inheritedPrecedence: 9))
      XCTAssertEqual(lock.ownerState(thread: 2)?.inheritedPrecedence, 9)

      XCTAssertTrue(lock.cancel(readerTicket))
      XCTAssertEqual(
        lock.ownerState(thread: 1),
        RwOwnerState(
          thread: 1, context: 101, basePrecedence: 4,
          inheritedContext: 303, inheritedPrecedence: 8))
      XCTAssertEqual(
        lock.ownerState(thread: 2),
        RwOwnerState(
          thread: 2, context: 202, basePrecedence: 5,
          inheritedContext: 303, inheritedPrecedence: 8))

      XCTAssertTrue(lock.cancel(writerTicket))
      XCTAssertEqual(
        lock.ownerState(thread: 1),
        RwOwnerState(
          thread: 1, context: 101, basePrecedence: 4,
          inheritedContext: 101, inheritedPrecedence: 4))
      XCTAssertEqual(
        lock.ownerState(thread: 2),
        RwOwnerState(
          thread: 2, context: 202, basePrecedence: 5,
          inheritedContext: 202, inheritedPrecedence: 5))
      XCTAssertFalse(lock.cancel(writerTicket))

      var owners: [RwOwnerState] = []
      lock.forEachOwner { owners.append($0) }
      XCTAssertEqual(owners.map(\.thread), [1, 2])
      XCTAssertEqual(owners.map(\.inheritedPrecedence), [4, 5])
      XCTAssertEqual(lock.unlockRead(thread: 1), .unlocked)
      XCTAssertEqual(lock.unlockRead(thread: 2), .unlocked)
    }
  }

  func testRwLockReaderIndexSurvivesRandomReleaseAndReacquisition() {
    let capacity = 256
    let state = UnsafeMutablePointer<RwLockState>.allocate(capacity: 1)
    let readers = UnsafeMutableBufferPointer<RwReader>.allocate(capacity: capacity)
    let waiters = UnsafeMutableBufferPointer<RwWaiter>.allocate(capacity: 1)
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
    guard let lock = KernelRwLock(state: state, readers: readers, waiters: waiters) else {
      return XCTFail("rwlock stress setup")
    }

    var active: [UInt64] = []
    var removed: [UInt64] = []
    active.reserveCapacity(capacity)
    for thread in 1...UInt64(capacity) {
      XCTAssertEqual(lock.readLock(thread: thread, context: thread &+ 1000, precedence: 4), .acquired)
      active.append(thread)
    }

    var random: UInt64 = 0x9E37_79B9_7F4A_7C15
    for _ in 0..<capacity / 2 {
      random ^= random << 13
      random ^= random >> 7
      random ^= random << 17
      let index = Int(random % UInt64(active.count))
      let thread = active.remove(at: index)
      XCTAssertEqual(lock.unlockRead(thread: thread), .unlocked)
      XCTAssertEqual(lock.unlockRead(thread: thread), .invalid)
      removed.append(thread)
    }

    for thread in removed {
      XCTAssertEqual(lock.readLock(thread: thread, context: thread &+ 1000, precedence: 4), .acquired)
      XCTAssertEqual(lock.readLock(thread: thread, context: thread &+ 1000, precedence: 4), .invalid)
      active.append(thread)
    }
    for thread in active {
      XCTAssertEqual(lock.ownerState(thread: thread)?.thread, thread)
    }
    for thread in active {
      XCTAssertEqual(lock.unlockRead(thread: thread), .unlocked)
    }
    for thread in active {
      XCTAssertNil(lock.ownerState(thread: thread))
    }
  }

  /// Downgrade is an ownership conversion rather than an unlock/relock pair:
  /// a waiting writer still has preference, the converting thread becomes
  /// directly unreadable as a writer and readable as a shared owner, and the
  /// highest queued donation is republished against that exact owner shape.
  func testRwDowngradePreservesOwnershipAndWriterPreference() {
    withRwLock { lock in
      XCTAssertEqual(lock.writeLock(thread: 1, context: 101, precedence: 4), .acquired)
      var writerTicket: RwTicket?
      var readerTicket: RwTicket?
      guard case .queued(let queuedWriter) = lock.writeLock(
        thread: 2, context: 202, precedence: 7),
        case .queued(let queuedReader) = lock.readLock(
          thread: 3, context: 303, precedence: 9)
      else { return XCTFail("waiters did not queue") }
      writerTicket = queuedWriter
      readerTicket = queuedReader

      var wakes: [RwWake] = []
      var publications: [RwOwnerState] = []
      XCTAssertEqual(
        lock.downgradeWrite(
          thread: 1,
          wake: { wakes.append($0) },
          publishInheritance: { publications.append($0) }),
        .downgraded)
      XCTAssertTrue(wakes.isEmpty)
      XCTAssertEqual(publications, [
        RwOwnerState(
          thread: 1, context: 101, basePrecedence: 4,
          inheritedContext: 303, inheritedPrecedence: 9)
      ])
      XCTAssertEqual(lock.unlockWrite(thread: 1), .invalid)
      XCTAssertEqual(lock.writeLock(thread: 1, context: 101, precedence: 4), .invalid)
      XCTAssertEqual(lock.readLock(thread: 1, context: 101, precedence: 4), .invalid)
      XCTAssertEqual(
        lock.ownerState(thread: 1),
        RwOwnerState(
          thread: 1, context: 101, basePrecedence: 4,
          inheritedContext: 303, inheritedPrecedence: 9))

      wakes.removeAll()
      XCTAssertEqual(lock.unlockRead(thread: 1, wake: { wakes.append($0) }), .handedOff)
      XCTAssertEqual(wakes, [
        RwWake(
          ticket: writerTicket!, kind: .write, thread: 2, context: 202,
          inheritedContext: 303, inheritedPrecedence: 9)
      ])
      XCTAssertFalse(lock.cancel(writerTicket!))

      wakes.removeAll()
      XCTAssertEqual(lock.unlockWrite(thread: 2, wake: { wakes.append($0) }), .handedOff)
      XCTAssertEqual(wakes, [
        RwWake(
          ticket: readerTicket!, kind: .read, thread: 3, context: 303,
          inheritedContext: 303, inheritedPrecedence: 9)
      ])
      XCTAssertFalse(lock.cancel(readerTicket!))
      XCTAssertEqual(lock.unlockRead(thread: 3), .unlocked)
    }
  }

  /// With no writer waiting, downgrade atomically admits the existing reader
  /// batch. Fixed active-owner storage is exact: the downgraded owner consumes
  /// one slot, so only the readers that fit become owners and the remaining
  /// head of the reader FIFO keeps donating to the whole active batch.
  func testRwDowngradeActivatesReaderBatchWithinFixedCapacity() {
    withRwLock { lock in
      XCTAssertEqual(lock.writeLock(thread: 1, context: 101, precedence: 4), .acquired)
      var firstReaderTicket: RwTicket?
      guard case .queued(let firstReader) = lock.readLock(thread: 2, context: 202, precedence: 5),
        case .queued = lock.readLock(thread: 3, context: 303, precedence: 6),
        case .queued = lock.readLock(thread: 4, context: 404, precedence: 8)
      else { return XCTFail("readers did not queue behind writer") }
      firstReaderTicket = firstReader

      var events: [String] = []
      var wakes: [RwWake] = []
      var publications: [RwOwnerState] = []
      XCTAssertEqual(
        lock.downgradeWrite(
          thread: 1,
          wake: {
            wakes.append($0)
            events.append("wake\($0.thread)")
          },
          publishInheritance: {
            publications.append($0)
            events.append("publish\($0.thread)")
          }),
        .downgradedWithGrants)
      XCTAssertEqual(events, ["publish1", "publish2", "wake2"])
      XCTAssertEqual(publications, [
        RwOwnerState(
          thread: 1, context: 101, basePrecedence: 4,
          inheritedContext: 404, inheritedPrecedence: 8),
        RwOwnerState(
          thread: 2, context: 202, basePrecedence: 5,
          inheritedContext: 404, inheritedPrecedence: 8),
      ])
      XCTAssertEqual(wakes, [
        RwWake(
          ticket: firstReaderTicket!, kind: .read, thread: 2, context: 202,
          inheritedContext: 404, inheritedPrecedence: 8)
      ])

      wakes.removeAll()
      XCTAssertEqual(lock.unlockRead(thread: 1, wake: { wakes.append($0) }), .handedOff)
      XCTAssertEqual(wakes.map(\.thread), [3])
      wakes.removeAll()
      XCTAssertEqual(lock.unlockRead(thread: 2, wake: { wakes.append($0) }), .handedOff)
      XCTAssertEqual(wakes.map(\.thread), [4])
      XCTAssertEqual(lock.unlockRead(thread: 3), .unlocked)
      XCTAssertEqual(lock.unlockRead(thread: 4), .unlocked)
    }
  }

  /// Failed downgrades are non-destructive: a non-owner changes no writer
  /// state, while the interrupt form restores the exact caller token around
  /// the whole conversion edge.
  func testRwDowngradeValidationAndInterruptToken() {
    withRwLock { lock in
      XCTAssertEqual(lock.downgradeWrite(thread: 1), .invalid)
      XCTAssertEqual(lock.writeLock(thread: 1, context: 101, precedence: 4), .acquired)
      XCTAssertEqual(lock.downgradeWrite(thread: 2), .invalid)
      XCTAssertEqual(lock.unlockWrite(thread: 1), .unlocked)

      XCTAssertEqual(lock.writeLock(thread: 1, context: 101, precedence: 4), .acquired)
      var events: [String] = []
      XCTAssertEqual(
        lock.downgradeWriteInterrupts(
          thread: 1,
          mask: {
            events.append("mask")
            return 77
          },
          restore: { events.append("restore:\($0)") }),
        .downgraded)
      XCTAssertEqual(events, ["mask", "restore:77"])
      XCTAssertEqual(lock.unlockRead(thread: 1), .unlocked)
    }
  }

  /// Scale evidence for the atomic conversion edge: a large reader batch is
  /// activated in FIFO order in the same downgrade, with no allocation and no
  /// resampling of owner shape after the gate.
  func testRwDowngradeActivatesLargeReaderBatchInFIFOOrder() {
    let readerCapacity = 128
    let queuedReaders = 64
    let state = UnsafeMutablePointer<RwLockState>.allocate(capacity: 1)
    let readers = UnsafeMutableBufferPointer<RwReader>.allocate(capacity: readerCapacity)
    let waiters = UnsafeMutableBufferPointer<RwWaiter>.allocate(capacity: queuedReaders)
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
    guard let lock = KernelRwLock(state: state, readers: readers, waiters: waiters) else {
      return XCTFail("large rwlock setup")
    }

    XCTAssertEqual(lock.writeLock(thread: 1, context: 101, precedence: 4), .acquired)
    for thread in 2...UInt64(queuedReaders + 1) {
      guard case .queued = lock.readLock(
        thread: thread, context: thread + 1000, precedence: UInt32(thread + 10))
      else { return XCTFail("reader \(thread) did not queue") }
    }

    var wakes: [RwWake] = []
    XCTAssertEqual(
      lock.downgradeWrite(thread: 1, wake: { wakes.append($0) }),
      .downgradedWithGrants)
    XCTAssertEqual(wakes.count, queuedReaders)
    XCTAssertEqual(wakes.map(\.kind), Array(repeating: .read, count: queuedReaders))
    XCTAssertEqual(wakes.map(\.thread), Array(2...UInt64(queuedReaders + 1)))
    XCTAssertEqual(
      wakes.map(\.inheritedPrecedence),
      (2...UInt64(queuedReaders + 1)).map { UInt32($0 + 10) })

    for thread in 1...UInt64(queuedReaders + 1) {
      XCTAssertEqual(lock.unlockRead(thread: thread), .unlocked)
    }
  }

  /// Immediate upgrade is continuous ownership, not an unlock/relock pair:
  /// it succeeds even with writers queued because those writers are only
  /// admissions, publishes the exact post-conversion inheritance and then
  /// releases through the writer path in ordinary FIFO order.
  func testRwTryUpgradeConvertsSoleReaderAheadOfUngrantedWriters() {
    withRwLock { lock in
      XCTAssertEqual(lock.readLock(thread: 1, context: 101, precedence: 4), .acquired)
      var writerTicket: RwTicket?
      guard case .queued(let queuedWriter) = lock.writeLock(thread: 2, context: 202, precedence: 8)
      else { return XCTFail("writer did not queue behind reader") }
      writerTicket = queuedWriter

      var publications: [RwOwnerState] = []
      XCTAssertEqual(
        lock.tryUpgradeRead(
          thread: 1,
          publishInheritance: { publications.append($0) }),
        .upgraded)
      XCTAssertEqual(publications, [
        RwOwnerState(
          thread: 1, context: 101, basePrecedence: 4,
          inheritedContext: 202, inheritedPrecedence: 8)
      ])
      XCTAssertEqual(
        lock.ownerState(thread: 1),
        RwOwnerState(
          thread: 1, context: 101, basePrecedence: 4,
          inheritedContext: 202, inheritedPrecedence: 8))
      XCTAssertEqual(lock.unlockRead(thread: 1), .invalid)
      XCTAssertEqual(lock.tryUpgradeRead(thread: 1), .invalid)

      var wakes: [RwWake] = []
      XCTAssertEqual(lock.unlockWrite(thread: 1, wake: { wakes.append($0) }), .handedOff)
      XCTAssertEqual(wakes, [
        RwWake(
          ticket: writerTicket!, kind: .write, thread: 2, context: 202,
          inheritedContext: 202, inheritedPrecedence: 8)
      ])
      XCTAssertFalse(lock.cancel(writerTicket!))
      XCTAssertEqual(lock.unlockWrite(thread: 2), .unlocked)
    }
  }

  /// Downgrade and upgrade compose without an unlocked edge. A thread that
  /// deliberately shared its writer ownership can become the sole reader and
  /// convert back while earlier writer admissions remain queued behind the
  /// continuous owner; it never occupies the reader and writer owner sets at
  /// once.
  func testRwDowngradeTryUpgradeRoundTripPreservesContinuousOwnership() {
    withRwLock { lock in
      XCTAssertEqual(lock.writeLock(thread: 1, context: 101, precedence: 4), .acquired)
      var writerTicket: RwTicket?
      guard case .queued(let queuedWriter) = lock.writeLock(thread: 2, context: 202, precedence: 8)
      else { return XCTFail("writer did not queue") }
      writerTicket = queuedWriter
      XCTAssertEqual(lock.downgradeWrite(thread: 1), .downgraded)
      XCTAssertEqual(lock.ownerState(thread: 1)?.inheritedPrecedence, 8)

      var publications: [RwOwnerState] = []
      XCTAssertEqual(
        lock.tryUpgradeRead(
          thread: 1,
          publishInheritance: { publications.append($0) }),
        .upgraded)
      XCTAssertEqual(publications, [
        RwOwnerState(
          thread: 1, context: 101, basePrecedence: 4,
          inheritedContext: 202, inheritedPrecedence: 8)
      ])
      XCTAssertEqual(lock.unlockRead(thread: 1), .invalid)

      var wakes: [RwWake] = []
      XCTAssertEqual(lock.unlockWrite(thread: 1, wake: { wakes.append($0) }), .handedOff)
      XCTAssertEqual(wakes.map(\.ticket), [writerTicket!])
      XCTAssertEqual(wakes.map(\.thread), [2])
      XCTAssertEqual(lock.unlockWrite(thread: 2), .unlocked)
    }
  }

  /// The nonblocking fast path is exact: while another reader is active it
  /// cannot manufacture exclusive ownership, consume waiter storage or
  /// disturb either shared owner.
  func testRwTryUpgradeRefusesSharedOwnershipWithoutMutation() {
    withRwLock { lock in
      XCTAssertEqual(lock.readLock(thread: 1, context: 101, precedence: 4), .acquired)
      XCTAssertEqual(lock.readLock(thread: 2, context: 202, precedence: 5), .acquired)
      var publications = 0
      XCTAssertEqual(
        lock.tryUpgradeRead(thread: 1, publishInheritance: { _ in publications += 1 }),
        .contended)
      XCTAssertEqual(publications, 0)
      XCTAssertEqual(lock.ownerState(thread: 1)?.inheritedPrecedence, 4)
      XCTAssertEqual(lock.ownerState(thread: 2)?.inheritedPrecedence, 5)
      XCTAssertEqual(lock.unlockRead(thread: 1), .unlocked)
      XCTAssertEqual(lock.unlockRead(thread: 2), .unlocked)
    }
  }

  /// A queued conversion remains a shared owner while it waits for every
  /// other reader to drain. It donates only to those other owners, blocks
  /// later readers as a writer-preference edge, converts ahead of ungranted
  /// writers (which otherwise could never be reached) and carries its exact
  /// ticket into write wake evidence.
  func testRwQueuedUpgradeDrainsReadersAndConvertsBeforeWriters() {
    withRwLock { lock in
      XCTAssertEqual(lock.readLock(thread: 1, context: 101, precedence: 9), .acquired)
      XCTAssertEqual(lock.readLock(thread: 2, context: 202, precedence: 4), .acquired)
      var writerTicket: RwTicket?
      guard case .queued(let queuedWriter) = lock.writeLock(thread: 3, context: 303, precedence: 8)
      else { return XCTFail("writer did not queue") }
      writerTicket = queuedWriter

      var upgradeTicket: RwTicket?
      var donations: [RwDonation] = []
      switch lock.upgradeRead(
        thread: 1,
        donate: { donations.append($0) }) {
      case .queued(let ticket): upgradeTicket = ticket
      default: return XCTFail("upgrade did not queue")
      }
      XCTAssertEqual(donations, [RwDonation(owner: 2, context: 101, precedence: 9)])
      XCTAssertEqual(lock.ownerState(thread: 1)?.inheritedPrecedence, 9)
      XCTAssertEqual(lock.ownerState(thread: 2)?.inheritedContext, 101)
      XCTAssertEqual(lock.unlockRead(thread: 1), .invalid)

      var readerTicket: RwTicket?
      guard case .queued(let queuedReader) = lock.readLock(thread: 4, context: 404, precedence: 7)
      else { return XCTFail("new reader did not queue behind conversion") }
      readerTicket = queuedReader

      var wakes: [RwWake] = []
      XCTAssertEqual(lock.unlockRead(thread: 2, wake: { wakes.append($0) }), .handedOff)
      XCTAssertEqual(wakes, [
        RwWake(
          ticket: upgradeTicket!, kind: .write, thread: 1, context: 101,
          inheritedContext: 101, inheritedPrecedence: 9)
      ])
      XCTAssertFalse(lock.cancel(upgradeTicket!))
      XCTAssertEqual(
        lock.ownerState(thread: 1),
        RwOwnerState(
          thread: 1, context: 101, basePrecedence: 9,
          inheritedContext: 101, inheritedPrecedence: 9))

      wakes.removeAll()
      XCTAssertEqual(lock.unlockWrite(thread: 1, wake: { wakes.append($0) }), .handedOff)
      XCTAssertEqual(wakes, [
        RwWake(
          ticket: writerTicket!, kind: .write, thread: 3, context: 303,
          inheritedContext: 303, inheritedPrecedence: 8)
      ])
      wakes.removeAll()
      XCTAssertEqual(lock.unlockWrite(thread: 3, wake: { wakes.append($0) }), .handedOff)
      XCTAssertEqual(wakes, [
        RwWake(
          ticket: readerTicket!, kind: .read, thread: 4, context: 404,
          inheritedContext: 404, inheritedPrecedence: 7)
      ])
      XCTAssertEqual(lock.unlockRead(thread: 4), .unlocked)
    }
  }

  /// Two readers must never both wait for conversion while retaining read
  /// ownership: the second admission is refused. Cancelling the first
  /// conversion retracts only that request — the reader remains an owner —
  /// after which another reader can make the same conversion attempt and win
  /// when the remaining shared owner releases.
  func testRwUpgradeCompetitionIsRefusedAndCancellationPreservesReadOwnership() {
    withRwLock { lock in
      XCTAssertEqual(lock.readLock(thread: 1, context: 101, precedence: 4), .acquired)
      XCTAssertEqual(lock.readLock(thread: 2, context: 202, precedence: 5), .acquired)
      var firstTicket: RwTicket?
      guard case .queued(let first) = lock.upgradeRead(thread: 1)
      else { return XCTFail("first upgrade did not queue") }
      firstTicket = first
      XCTAssertEqual(lock.upgradeRead(thread: 2), .upgradeContended)
      XCTAssertEqual(lock.upgradeRead(thread: 1), .invalid)

      var publications: [RwOwnerState] = []
      XCTAssertTrue(lock.cancel(
        firstTicket!,
        publishInheritance: { publications.append($0) }))
      XCTAssertEqual(publications, [
        RwOwnerState(
          thread: 1, context: 101, basePrecedence: 4,
          inheritedContext: 101, inheritedPrecedence: 4),
        RwOwnerState(
          thread: 2, context: 202, basePrecedence: 5,
          inheritedContext: 202, inheritedPrecedence: 5),
      ])
      XCTAssertEqual(lock.ownerState(thread: 1)?.inheritedPrecedence, 4)

      var secondTicket: RwTicket?
      guard case .queued(let second) = lock.upgradeRead(thread: 2)
      else { return XCTFail("second upgrade did not queue after the first was cancelled") }
      secondTicket = second
      var wakes: [RwWake] = []
      XCTAssertEqual(lock.unlockRead(thread: 1, wake: { wakes.append($0) }), .handedOff)
      XCTAssertEqual(wakes.map(\.ticket), [secondTicket!])
      XCTAssertEqual(wakes.map(\.thread), [2])
      XCTAssertEqual(lock.unlockWrite(thread: 2), .unlocked)
    }
  }

  /// A conversion ticket is exact across fixed-slot reuse. Cancelling it and
  /// admitting an ordinary writer over the same slot must not let the stale
  /// conversion evidence retract that newer writer admission.
  func testRwUpgradeTicketSerialProtectsCancelledSlotReuse() {
    withRwLock { lock in
      XCTAssertEqual(lock.readLock(thread: 1, context: 101, precedence: 4), .acquired)
      XCTAssertEqual(lock.readLock(thread: 2, context: 202, precedence: 5), .acquired)
      guard case .queued(let upgrade) = lock.upgradeRead(thread: 1)
      else { return XCTFail("upgrade did not queue") }
      XCTAssertTrue(lock.cancel(upgrade))

      var writers: [RwTicket] = []
      var reused = false
      for thread: UInt64 in 3...6 {
        guard case .queued(let writer) = lock.writeLock(
          thread: thread, context: thread * 100, precedence: 6)
        else { return XCTFail("writer \(thread) did not queue") }
        reused = reused || writer.slot == upgrade.slot
        writers.append(writer)
      }
      XCTAssertTrue(reused)
      XCTAssertFalse(lock.cancel(upgrade))
      for writer in writers { XCTAssertTrue(lock.cancel(writer)) }
      XCTAssertEqual(lock.unlockRead(thread: 1), .unlocked)
      XCTAssertEqual(lock.unlockRead(thread: 2), .unlocked)
    }
  }

  /// The previous test's final immediate-conversion path is exercised
  /// explicitly so both forms are pinned: queued while peers exist, immediate
  /// once they have drained.
  func testRwUpgradeBecomesImmediateAfterPeerReleases() {
    withRwLock { lock in
      XCTAssertEqual(lock.readLock(thread: 1, context: 101, precedence: 4), .acquired)
      XCTAssertEqual(lock.readLock(thread: 2, context: 202, precedence: 5), .acquired)
      guard case .queued = lock.upgradeRead(thread: 1)
      else { return XCTFail("upgrade did not queue while a peer was active") }
      var wakes: [RwWake] = []
      XCTAssertEqual(lock.unlockRead(thread: 2, wake: { wakes.append($0) }), .handedOff)
      XCTAssertEqual(wakes.map(\.thread), [1])
      XCTAssertEqual(lock.unlockWrite(thread: 1), .unlocked)

      XCTAssertEqual(lock.readLock(thread: 1, context: 101, precedence: 4), .acquired)
      XCTAssertEqual(lock.tryUpgradeRead(thread: 1), .upgraded)
      XCTAssertEqual(lock.unlockWrite(thread: 1), .unlocked)
    }
  }

  /// Cancelling a conversion reopens reader admission exactly as cancelling
  /// the writer-preference edge does, while ownership publications include
  /// the still-active converting reader and every reader activated in the
  /// same gate edge. This fixture needs three active-owner slots, so it is
  /// deliberately larger than the shared two-reader fixture.
  func testRwUpgradeCancellationReadmitsQueuedReadersWithExactPublications() {
    let state = UnsafeMutablePointer<RwLockState>.allocate(capacity: 1)
    let readers = UnsafeMutableBufferPointer<RwReader>.allocate(capacity: 3)
    let waiters = UnsafeMutableBufferPointer<RwWaiter>.allocate(capacity: 4)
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
    guard let lock = KernelRwLock(state: state, readers: readers, waiters: waiters) else {
      return XCTFail("rwlock upgrade cancellation setup")
    }

    XCTAssertEqual(lock.readLock(thread: 1, context: 101, precedence: 4), .acquired)
    XCTAssertEqual(lock.readLock(thread: 2, context: 202, precedence: 5), .acquired)
    var upgradeTicket: RwTicket?
    guard case .queued(let upgrade) = lock.upgradeRead(thread: 1)
    else { return XCTFail("upgrade did not queue") }
    upgradeTicket = upgrade
    var readerTicket: RwTicket?
    guard case .queued(let reader) = lock.readLock(thread: 3, context: 303, precedence: 6)
    else { return XCTFail("reader did not queue behind conversion") }
    readerTicket = reader

    var wakes: [RwWake] = []
    var publications: [RwOwnerState] = []
    XCTAssertTrue(lock.cancel(
      upgradeTicket!,
      wake: { wakes.append($0) },
      publishInheritance: { publications.append($0) }))
    XCTAssertEqual(publications, [
      RwOwnerState(
        thread: 1, context: 101, basePrecedence: 4,
        inheritedContext: 101, inheritedPrecedence: 4),
      RwOwnerState(
        thread: 2, context: 202, basePrecedence: 5,
        inheritedContext: 202, inheritedPrecedence: 5),
      RwOwnerState(
        thread: 3, context: 303, basePrecedence: 6,
        inheritedContext: 303, inheritedPrecedence: 6),
    ])
    XCTAssertEqual(wakes, [
      RwWake(
        ticket: readerTicket!, kind: .read, thread: 3, context: 303,
        inheritedContext: 303, inheritedPrecedence: 6)
    ])
    XCTAssertEqual(lock.unlockRead(thread: 1), .unlocked)
    XCTAssertEqual(lock.unlockRead(thread: 2), .unlocked)
    XCTAssertEqual(lock.unlockRead(thread: 3), .unlocked)
  }

  /// Interrupt forms wrap exactly one conversion-admission state-gate edge.
  /// The queued form restores before the scheduler would park, while the
  /// sole-reader form converts without consuming a waiter.
  func testRwUpgradeInterruptFormsRestoreExactTokens() {
    withRwLock { lock in
      XCTAssertEqual(lock.readLock(thread: 1, context: 101, precedence: 4), .acquired)
      XCTAssertEqual(lock.readLock(thread: 2, context: 202, precedence: 5), .acquired)
      var events: [String] = []
      var ticket: RwTicket?
      switch lock.upgradeReadInterrupts(
        thread: 1,
        mask: {
          events.append("mask")
          return 66
        },
        restore: { events.append("restore:\($0)") }) {
      case .queued(let queued): ticket = queued
      default: XCTFail("interrupt upgrade did not queue")
      }
      XCTAssertEqual(events, ["mask", "restore:66"])
      guard let ticket else { return }
      XCTAssertTrue(lock.cancel(ticket))
      XCTAssertEqual(lock.unlockRead(thread: 2), .unlocked)

      events.removeAll()
      XCTAssertEqual(
        lock.tryUpgradeReadInterrupts(
          thread: 1,
          mask: {
            events.append("mask")
            return 67
          },
          restore: { events.append("restore:\($0)") }),
        .upgraded)
      XCTAssertEqual(events, ["mask", "restore:67"])
      XCTAssertEqual(lock.unlockWrite(thread: 1), .unlocked)
    }
  }

  /// Conversion admission is capacity-exact: fixed waiter exhaustion is a
  /// non-destructive `.full`, not silent loss or partial insertion. Once a
  /// waiter slot is cancelled the same conversion can be admitted.
  func testRwUpgradeReportsFixedWaiterExhaustionAtomically() {
    withRwLock { lock in
      XCTAssertEqual(lock.readLock(thread: 1, context: 101, precedence: 4), .acquired)
      XCTAssertEqual(lock.readLock(thread: 2, context: 202, precedence: 5), .acquired)
      var tickets: [RwTicket] = []
      for thread: UInt64 in [3, 4, 5, 6] {
        guard case .queued(let ticket) = lock.writeLock(
          thread: thread, context: thread * 100, precedence: 6)
        else { return XCTFail("writer \(thread) did not queue") }
        tickets.append(ticket)
      }
      XCTAssertEqual(lock.upgradeRead(thread: 1), .full)
      XCTAssertEqual(lock.ownerState(thread: 1)?.inheritedPrecedence, 6)
      XCTAssertTrue(lock.cancel(tickets[0]))
      guard case .queued = lock.upgradeRead(thread: 1)
      else { return XCTFail("upgrade did not queue after capacity was released") }
    }
  }

  private func withWaitQueue(_ body: (borrowing KernelWaitQueue) -> Void) {
    let sleepers = UnsafeMutableBufferPointer<WaitQueueSleeper>.allocate(capacity: 3)
    let head = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let tail = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    sleepers.initialize(repeating: WaitQueueSleeper())
    head.initialize(to: -1)
    tail.initialize(to: -1)
    defer {
      sleepers.deinitialize()
      sleepers.deallocate()
      head.deinitialize(count: 1)
      head.deallocate()
      tail.deinitialize(count: 1)
      tail.deallocate()
    }
    guard let queue = KernelWaitQueue(sleepers: sleepers, head: head, tail: tail) else {
      return XCTFail("wait queue setup")
    }
    body(queue)
  }

  func testWaitQueueIsFIFOAndTicketsAreNotReused() {
    withWaitQueue { queue in
      XCTAssertEqual(queue.capacity(), 3)
      guard let first = queue.prepare(thread: 1, context: 101),
        let second = queue.prepare(thread: 2, context: 202)
      else { return XCTFail("waiters did not queue") }
      XCTAssertTrue(queue.cancel(first))
      XCTAssertFalse(queue.cancel(first))
      guard let third = queue.prepare(thread: 3, context: 303) else {
        return XCTFail("slot was not reusable")
      }
      XCTAssertNotEqual(first, third)

      var wakes: [WaitWake] = []
      XCTAssertEqual(queue.wake(count: 1, ready: { wakes.append($0) }), 1)
      XCTAssertEqual(wakes.map(\.thread), [2])
      XCTAssertFalse(queue.cancel(second))
      XCTAssertEqual(queue.wake(count: .max, ready: { wakes.append($0) }), 1)
      XCTAssertEqual(wakes.map(\.thread), [2, 3])
    }
  }

  func testWaitQueuePrepareUnlessIsOneLockedQueueDecision() {
    withWaitQueue { queue in
      XCTAssertEqual(
        queue.prepareUnless(thread: 1, context: 101, exclude: { true }), .excluded)
      XCTAssertEqual(queue.queuedCount(), 0)
      guard case .queued(let first) = queue.prepareUnless(
        thread: 1, context: 101, exclude: { false })
      else { return XCTFail("first conditional waiter missing") }
      guard case .queued = queue.prepareUnless(thread: 2, context: 202, exclude: { false }),
        case .queued = queue.prepareUnless(thread: 3, context: 303, exclude: { false })
      else { return XCTFail("conditional waiters missing") }
      XCTAssertEqual(
        queue.prepareUnless(thread: 4, context: 404, exclude: { false }), .full)
      XCTAssertTrue(queue.cancel(first))
      XCTAssertEqual(
        queue.prepareUnless(thread: 4, context: 404, exclude: { true }), .excluded)
      XCTAssertEqual(
        queue.prepareUnless(thread: 0, context: 404, exclude: { false }), .invalid)
    }
  }

  private func withCompletion(_ body: (borrowing KernelCompletion) -> Void) {
    let sleepers = UnsafeMutableBufferPointer<WaitQueueSleeper>.allocate(capacity: 3)
    let head = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let tail = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    sleepers.initialize(repeating: WaitQueueSleeper())
    head.initialize(to: -1)
    tail.initialize(to: -1)
    defer {
      sleepers.deinitialize()
      sleepers.deallocate()
      head.deinitialize(count: 1)
      head.deallocate()
      tail.deinitialize(count: 1)
      tail.deallocate()
    }
    guard let queue = KernelWaitQueue(sleepers: sleepers, head: head, tail: tail) else {
      return XCTFail("wait queue setup")
    }
    let completion = KernelCompletion(queue: consume queue)
    body(completion)
  }

  func testCompletionWakesEveryWaiterAndStaysComplete() {
    withCompletion { completion in
      guard case .queued(let first) = completion.wait(thread: 1, context: 101) else {
        return XCTFail("first completion waiter missing")
      }
      guard case .queued = completion.wait(thread: 2, context: 202) else {
        return XCTFail("second completion waiter missing")
      }
      var wakes: [WaitWake] = []
      XCTAssertEqual(completion.complete(ready: { wakes.append($0) }), 2)
      XCTAssertEqual(wakes.map(\.thread), [1, 2])
      XCTAssertFalse(completion.cancel(first))
      XCTAssertEqual(completion.wait(thread: 3, context: 303), .alreadyComplete)
    }
  }

  func testSeqLockInvalidatesReadsAcrossWritePublication() {
    let lock = KernelSeqLock()
    guard let begin = lock.readBegin() else { return XCTFail("initial sequence odd") }
    lock.writeBegin()
    XCTAssertNil(lock.readBegin())
    lock.writeEnd()
    XCTAssertFalse(lock.readValidate(begin))
    guard let after = lock.readBegin() else { return XCTFail("final sequence odd") }
    XCTAssertTrue(lock.readValidate(after))
    XCTAssertEqual(lock.read { 41 + 1 }, 42)
  }

  private func withAddressQueue(_ body: (borrowing AddressQueue) -> Void) {
    let buckets = UnsafeMutableBufferPointer<AddressBucket>.allocate(capacity: 1)
    let sleepers = UnsafeMutableBufferPointer<AddressSleeper>.allocate(capacity: 3)
    for i in buckets.indices {
      buckets.baseAddress!.advanced(by: i).initialize(to: AddressBucket())
    }
    for i in sleepers.indices {
      sleepers.baseAddress!.advanced(by: i).initialize(to: AddressSleeper())
    }
    defer {
      for i in buckets.indices {
        buckets.baseAddress!.advanced(by: i).deinitialize(count: 1)
      }
      for i in sleepers.indices {
        sleepers.baseAddress!.advanced(by: i).deinitialize(count: 1)
      }
      buckets.deallocate()
      sleepers.deallocate()
    }
    guard let queue = AddressQueue(buckets: buckets, sleepers: sleepers, pageBytes: 4096) else {
      return XCTFail("address queue setup")
    }
    body(queue)
  }

  func testAddressQueueWakeTimeoutAndRequeueUseExactPhysicalKeys() {
    let first = WaitAddress(frame: 7, offset: 0)
    let colliding = WaitAddress(frame: 9, offset: 8)
    let target = WaitAddress(frame: 11, offset: 4)
    let piWord = UInt64(0x8000_0000) | 19
    withAddressQueue { queue in
      var blocked: [(slot: Int, owner: UInt64)] = []
      var ready: [(slot: Int, reason: WaitEnd)] = []
      var movedOwners: [(old: UInt64, new: UInt64)] = []
      let change: (AddressChange) -> Void = { event in
        switch event {
        case .block(let ticket, _, let owner): blocked.append((ticket.slot, owner))
        case .ready(let ticket, _, _, let reason): ready.append((ticket.slot, reason))
        case .move(_, _, _, let oldOwner, let newOwner): movedOwners.append((oldOwner, newOwner))
        }
      }
      switch queue.arm(
        slot: 0, key: first, width: 4, expected: piWord, deadline: .max, owner: 19,
        load: { 6 }, now: { 0 }, change: change)
      {
      case .badState: break
      default: XCTFail("changed physical word armed a waiter")
      }

      switch queue.arm(
        slot: 0, key: first, width: 4, expected: piWord, deadline: .max, owner: 20,
        load: { piWord }, now: { 0 }, change: change)
      {
      case .invalidArgument: break
      default: XCTFail("forged PI owner armed a waiter")
      }

      var firstTicket: SleepTicket?
      switch queue.arm(
        slot: 0, key: first, width: 4, expected: piWord, deadline: .max, owner: 19,
        load: { piWord }, now: { 0 }, change: change)
      {
      case .blocked(let ticket): firstTicket = ticket
      default: XCTFail("first waiter did not block")
      }
      guard case .blocked = queue.arm(
        slot: 1, key: colliding, width: 8, expected: 7, deadline: .max,
        load: { 7 }, now: { 0 }, change: change)
      else { return XCTFail("colliding waiter did not block") }
      XCTAssertEqual(blocked.map(\.owner), [19, 0])

      XCTAssertEqual(queue.wake(first, count: 1, change: change), 1)
      XCTAssertEqual(ready.map(\.slot), [0])
      XCTAssertEqual(ready.map(\.reason), [.woken])
      if let firstTicket { XCTAssertFalse(queue.finish(firstTicket, reason: .timeout, change: change)) }

      // A 64-bit waiter consumed by wakeCount never moves to the target, so
      // a merely 32-bit-aligned target cannot invalidate the requeue. The
      // width rule applies to exactly the FIFO waiters selected for movement,
      // not to every waiter that happens to share the source address.
      guard case .blocked(let wideTicket) = queue.arm(
        slot: 2, key: first, width: 8, expected: 7, deadline: .max,
        load: { 7 }, now: { 0 }, change: change)
      else { return XCTFail("wide waiter did not block") }
      let consumedWide = queue.requeue(from: first, wake: 1, to: target, move: 1, change: change)
      XCTAssertEqual(consumedWide?.woken, 1)
      XCTAssertEqual(consumedWide?.moved, 0)
      XCTAssertFalse(queue.finish(wideTicket, reason: .timeout, change: change))

      // A naturally aligned 64-bit target can receive a wide waiter, but the
      // owner-Identifier PI encoding exists only for 32-bit wait words.
      let wideTarget = WaitAddress(frame: 12, offset: 8)
      guard case .blocked(let wideMoveTicket) = queue.arm(
        slot: 2, key: first, width: 8, expected: 7, deadline: .max,
        load: { 7 }, now: { 0 }, change: change)
      else { return XCTFail("wide requeue waiter did not block") }
      var wideOwnerSamples = 0
      let wideResult = queue.requeue(
        from: first, wake: 0, to: wideTarget, move: 1,
        newOwner: {
          wideOwnerSamples += 1
          return 23
        }, change: change)
      XCTAssertEqual(wideResult?.woken, 0)
      XCTAssertEqual(wideResult?.moved, 1)
      XCTAssertEqual(wideOwnerSamples, 0)
      XCTAssertEqual(movedOwners.last?.new, 0)
      XCTAssertEqual(queue.wake(wideTarget, count: 1, change: change), 1)
      XCTAssertFalse(queue.finish(wideMoveTicket, reason: .cancelled, change: change))

      guard case .blocked(let requeueTicket) = queue.arm(
        slot: 0, key: first, width: 4, expected: piWord, deadline: .max, owner: 19,
        load: { piWord }, now: { 0 }, change: change)
      else { return XCTFail("requeue waiter did not block") }
      var ownerSamples = 0
      let result = queue.requeue(
        from: first, wake: 0, to: target, move: 1,
        newOwner: {
          ownerSamples += 1
          return 23
        }, change: change)
      XCTAssertEqual(result?.woken, 0)
      XCTAssertEqual(result?.moved, 1)
      XCTAssertEqual(ownerSamples, 1)
      XCTAssertEqual(movedOwners.count, 2)
      XCTAssertEqual(movedOwners.last?.new, 23)
      XCTAssertEqual(queue.wake(first, count: 1, change: change), 0)
      XCTAssertEqual(queue.wake(target, count: 1, change: change), 1)
      XCTAssertFalse(queue.finish(requeueTicket, reason: .cancelled, change: change))

      guard case .blocked(let timeoutTicket) = queue.arm(
        slot: 0, key: first, width: 4, expected: 5, deadline: .max,
        load: { 5 }, now: { 0 }, change: change)
      else { return XCTFail("timeout waiter did not block") }
      XCTAssertTrue(queue.finish(timeoutTicket, reason: .timeout, change: change))
      XCTAssertFalse(queue.finish(timeoutTicket, reason: .timeout, change: change))
      XCTAssertTrue(ready.contains { $0.slot == 0 && $0.reason == .timeout })
    }
  }

  func testRequeueWidthValidationFollowsExactFifoMoveSelection() {
    let source = WaitAddress(frame: 20, offset: 0)
    let target = WaitAddress(frame: 21, offset: 4)
    withAddressQueue { queue in
      let change: (AddressChange) -> Void = { _ in }

      // A wide waiter selected for movement rejects a target that is only
      // 32-bit aligned. The rejection happens before either side effect.
      guard case .blocked(let selectedWide) = queue.arm(
        slot: 0, key: source, width: 8, expected: 7, deadline: .max,
        load: { 7 }, now: { 0 }, change: change)
      else { return XCTFail("selected wide waiter did not block") }
      XCTAssertNil(queue.requeue(from: source, wake: 0, to: target, move: 1, change: change))
      XCTAssertTrue(queue.finish(selectedWide, reason: .timeout, change: change))

      // FIFO selection matters: when only the leading narrow waiter fits in
      // requeueCount, a later wide waiter at the same source is outside the
      // operation and cannot make it InvalidArgument.
      guard case .blocked = queue.arm(
        slot: 0, key: source, width: 4, expected: 5, deadline: .max,
        load: { 5 }, now: { 0 }, change: change)
      else { return XCTFail("leading narrow waiter did not block") }
      guard case .blocked(let trailingWide) = queue.arm(
        slot: 1, key: source, width: 8, expected: 7, deadline: .max,
        load: { 7 }, now: { 0 }, change: change)
      else { return XCTFail("trailing wide waiter did not block") }
      let movedNarrow = queue.requeue(from: source, wake: 0, to: target, move: 1, change: change)
      XCTAssertEqual(movedNarrow?.woken, 0)
      XCTAssertEqual(movedNarrow?.moved, 1)
      XCTAssertEqual(queue.wake(source, count: 1, change: change), 1)
      XCTAssertFalse(queue.finish(trailingWide, reason: .timeout, change: change))
      XCTAssertEqual(queue.wake(target, count: 1, change: change), 1)
    }
  }

  func testObjectWakeSelectsMatchingSignalMasksInArmingOrder() {
    let objectKey = WaitAddress(frame: 17, offset: 0)
    withAddressQueue { queue in
      var ready: [Int] = []
      let change: (AddressChange) -> Void = { event in
        if case .ready(let ticket, _, _, _) = event { ready.append(ticket.slot) }
      }
      var tickets: [Int: SleepTicket] = [:]
      for (slot, mask) in [(0, UInt32(0x8)), (1, UInt32(0x2)), (2, UInt32(0xa))] {
        guard case .blocked(let ticket) = queue.armObject(
          slot: slot, key: objectKey, objectMask: mask, deadline: .max,
          load: { 0 }, now: { 0 }, change: change)
        else { return XCTFail("object waiter \(slot) did not block") }
        tickets[slot] = ticket
        XCTAssertNil(queue.objectWakeSnapshot(ticket))
      }

      XCTAssertEqual(queue.wakeObject(objectKey, signals: 0x4, change: change), 0)
      XCTAssertEqual(ready, [])
      XCTAssertNil(queue.objectWakeSnapshot(tickets[0]!))
      XCTAssertEqual(queue.wakeObject(objectKey, signals: 0x2, change: change), 2)
      XCTAssertEqual(ready, [1, 2])
      XCTAssertEqual(queue.objectWakeSnapshot(tickets[1]!), 0x2)
      XCTAssertEqual(queue.objectWakeSnapshot(tickets[2]!), 0x2)
      XCTAssertNil(queue.objectWakeSnapshot(tickets[0]!))

      guard case .blocked(let ticket) = queue.armObject(
        slot: 1, key: objectKey, objectMask: 0x8, deadline: .max,
        load: { 0 }, now: { 0 }, change: change)
      else { return XCTFail("rearmed object waiter did not block") }
      XCTAssertEqual(queue.wakeObject(objectKey, signals: 0x8, change: change), 2)
      XCTAssertEqual(ready, [1, 2, 0, 1])
      XCTAssertEqual(queue.objectWakeSnapshot(ticket), 0x8)
      XCTAssertFalse(queue.finish(ticket, reason: .timeout, change: change))
    }
  }

  func testObjectArmIsLevelTriggeredAcrossSignalChanges() {
    let objectKey = WaitAddress(frame: 19, offset: 0)
    withAddressQueue { queue in
      var word: UInt64 = 0x2
      let change: (AddressChange) -> Void = { _ in }
      guard case .blocked(let ticket) = queue.armObject(
        slot: 0, key: objectKey, objectMask: 0x4, deadline: .max,
        load: { word }, now: { 0 }, change: change)
      else { return XCTFail("unmatched object signals did not queue") }
      XCTAssertEqual(queue.wakeObject(objectKey, signals: 0x2, change: change), 0)
      XCTAssertTrue(queue.finish(ticket, reason: .cancelled, change: change))

      word = 0x6
      switch queue.armObject(
        slot: 0, key: objectKey, objectMask: 0x4, deadline: .max,
        load: { word }, now: { 0 }, change: change)
      {
      case .ready(let signals): XCTAssertEqual(signals, 0x6)
      default: XCTFail("matching level did not complete immediately")
      }
      XCTAssertEqual(
        queue.armObject(
          slot: 0, key: objectKey, objectMask: 0, deadline: .max,
          load: { word }, now: { 0 }, change: change),
        .invalidArgument)
    }
  }

  func testObjectArmRechecksSignalsAfterEnqueueBeforeCommittingBlock() {
    let objectKey = WaitAddress(frame: 23, offset: 0)
    withAddressQueue { queue in
      var stale = true
      var events = 0
      let change: (AddressChange) -> Void = { _ in events += 1 }
      switch queue.armObject(
        slot: 0, key: objectKey, objectMask: 0x4, deadline: .max,
        load: {
          if stale {
            stale = false
            return 0
          }
          return 0x4
        }, now: { 0 }, change: change)
      {
      case .ready(let signals): XCTAssertEqual(signals, 0x4)
      default: XCTFail("a publication before queue insertion was not rechecked")
      }
      XCTAssertEqual(events, 0)
      XCTAssertEqual(queue.wakeObject(objectKey, signals: 0x4, change: change), 0)

      var loads = 0
      switch queue.armObject(
        slot: 0, key: objectKey, objectMask: 0x4, deadline: .max,
        load: {
          loads += 1
          return loads == 1 ? 0 : nil
        }, now: { 0 }, change: change)
      {
      case .fault: break
      default: XCTFail("a failed post-enqueue sample did not fault")
      }
      XCTAssertEqual(events, 0)
      guard case .blocked(let ticket) = queue.armObject(
        slot: 0, key: objectKey, objectMask: 0x4, deadline: .max,
        load: { 0 }, now: { 0 }, change: change)
      else { return XCTFail("retracted slot did not rearm") }
      XCTAssertEqual(events, 1)
      XCTAssertTrue(queue.finish(ticket, reason: .cancelled, change: change))
    }
  }

  func testPhysicalWakeAndRequeueDoNotTouchCollidingObjectWaiters() {
    let colliding = WaitAddress(frame: 31, offset: 0)
    let target = WaitAddress(frame: 32, offset: 0)
    withAddressQueue { queue in
      var readySlots: [Int] = []
      let change: (AddressChange) -> Void = { event in
        if case .ready(let ticket, _, _, _) = event { readySlots.append(ticket.slot) }
      }
      guard case .blocked(let objectTicket) = queue.armObject(
        slot: 0, key: colliding, objectMask: 0x4, deadline: .max,
        load: { 0 }, now: { 0 }, change: change)
      else { return XCTFail("colliding object waiter did not block") }
      guard case .blocked = queue.arm(
        slot: 1, key: colliding, width: 4, expected: 5, deadline: .max,
        load: { 5 }, now: { 0 }, change: change)
      else { return XCTFail("colliding physical waiter did not block") }

      XCTAssertEqual(queue.wake(colliding, count: 1, change: change), 1)
      XCTAssertEqual(readySlots, [1])
      XCTAssertTrue(queue.finish(objectTicket, reason: .cancelled, change: change))
      readySlots.removeAll()

      guard case .blocked(let rearmedObject) = queue.armObject(
        slot: 0, key: colliding, objectMask: 0x4, deadline: .max,
        load: { 0 }, now: { 0 }, change: change)
      else { return XCTFail("object waiter did not rearm") }
      let moved = queue.requeue(
        from: colliding, wake: 1, to: target, move: 1, change: change)
      XCTAssertEqual(moved?.woken, 0)
      XCTAssertEqual(moved?.moved, 0)
      XCTAssertEqual(readySlots, [])
      XCTAssertEqual(queue.wakeObject(colliding, signals: 0x4, change: change), 1)
      XCTAssertEqual(readySlots, [0])
      XCTAssertFalse(queue.finish(rearmedObject, reason: .timeout, change: change))
    }
  }

}
