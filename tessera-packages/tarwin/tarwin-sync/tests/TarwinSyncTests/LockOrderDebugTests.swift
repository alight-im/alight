import Dispatch
import Foundation
import Synchronization
import XCTest

@testable import TarwinSync

// The validator's context for a host thread: each test thread registers the
// context it stands for; a thread that did not is no context (negative).
private let contextKey: pthread_key_t = {
  var key = pthread_key_t()
  pthread_key_create(&key, nil)
  return key
}()

private func hostContext() -> Int { Int(bitPattern: pthread_getspecific(contextKey)) - 1 }
private func becomeContext(_ index: Int?) {
  pthread_setspecific(contextKey, UnsafeRawPointer(bitPattern: (index ?? -1) + 1))
}

private final class Reports: @unchecked Sendable {
  static let shared = Reports()
  private let lock = NSLock()
  private var cycles: [(Int, Int)] = []
  func add(_ held: Int, _ acquiring: Int) { lock.withLock { cycles.append((held, acquiring)) } }
  func take() -> [(Int, Int)] {
    lock.withLock {
      defer { cycles = [] }
      return cycles
    }
  }
}

/// Process-global evidence for the C-convention interrupt hooks passed to
/// `LockOrderDebug.install`. The token sequence makes every restore prove it
/// consumed the exact token its matching mask produced.
private final class InterruptHookEvents: @unchecked Sendable {
  static let shared = InterruptHookEvents()
  private let lock = NSLock()
  private var nextToken: UInt64 = 0
  private var events: [String] = []

  func mask() -> UInt64 {
    lock.withLock {
      nextToken += 1
      events.append("mask:\(nextToken)")
      return nextToken
    }
  }

  func restore(_ token: UInt64) {
    lock.withLock { events.append("restore:\(token)") }
  }

  func take() -> [String] {
    lock.withLock {
      defer {
        events = []
        nextToken = 0
      }
      return events
    }
  }
}

/// Tarwin §15.1: in a debug build the locks themselves record the order in
/// which their classes are taken.
final class LockOrderDebugTests: XCTestCase {
  private final class Installed {
    let validator: UnsafeMutablePointer<LockOrderValidator>
    private let free: () -> Void
    init(classes: Int = 64, contexts: Int = 8, depth: Int = 8, interruptHooks: Bool = false) {
      let edges = UnsafeMutableBufferPointer<LockOrderEdge>.allocate(capacity: classes * classes)
      for i in edges.indices { edges.initializeElement(at: i, to: LockOrderEdge()) }
      let search = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: 2 * classes)
      search.initialize(repeating: 0)
      let depths = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: contexts)
      depths.initialize(repeating: 0)
      let stacks = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: contexts * depth)
      stacks.initialize(repeating: 0)
      let validator = UnsafeMutablePointer<LockOrderValidator>.allocate(capacity: 1)
      validator.initialize(
        to: LockOrderValidator(
          edges: edges, search: search, depths: depths, stacks: stacks, classCount: classes,
          contextCount: contexts, depthLimit: depth)!)
      self.validator = validator
      free = {
        validator.deinitialize(count: 1)
        validator.deallocate()
        edges.deallocate()
        search.deallocate()
        depths.deallocate()
        stacks.deallocate()
      }
      if interruptHooks {
        LockOrderDebug.install(
          UnsafePointer(validator), context: { hostContext() },
          report: { Reports.shared.add($0, $1) },
          mask: { InterruptHookEvents.shared.mask() },
          restore: { InterruptHookEvents.shared.restore($0) })
      } else {
        LockOrderDebug.install(
          UnsafePointer(validator), context: { hostContext() },
          report: { Reports.shared.add($0, $1) })
      }
    }
    deinit {
      LockOrderDebug.uninstall()
      free()
    }
  }

  override func setUp() {
    becomeContext(0)
    _ = Reports.shared.take()
    _ = InterruptHookEvents.shared.take()
  }
  override func tearDown() { becomeContext(nil) }

  private func withClassedMutex(_ lockClass: LockClass, _ body: (borrowing KernelMutex) -> Void) {
    let waiters = UnsafeMutableBufferPointer<MutexWaiter>.allocate(capacity: 2)
    let state = UnsafeMutablePointer<MutexQueueState>.allocate(capacity: 1)
    waiters.initialize(repeating: MutexWaiter())
    state.initialize(to: MutexQueueState())
    defer {
      waiters.deinitialize()
      waiters.deallocate()
      state.deinitialize(count: 1)
      state.deallocate()
    }
    guard let mutex = KernelMutex(waiters: waiters, state: state, class: lockClass) else {
      return XCTFail("mutex setup")
    }
    body(mutex)
  }

  private func withClassedRwLock(_ lockClass: LockClass, _ body: (borrowing KernelRwLock) -> Void) {
    let state = UnsafeMutablePointer<RwLockState>.allocate(capacity: 1)
    let readers = UnsafeMutableBufferPointer<RwReader>.allocate(capacity: 2)
    let waiters = UnsafeMutableBufferPointer<RwWaiter>.allocate(capacity: 2)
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
    guard let lock = KernelRwLock(state: state, readers: readers, waiters: waiters, class: lockClass)
    else { return XCTFail("reader-writer lock setup") }
    body(lock)
  }

  private func withClassedMcsLock(
    _ lockClass: LockClass,
    nodeCount: Int = 2,
    _ body: (borrowing KernelMcsSpinLock) -> Void
  ) {
    let nodes = UnsafeMutableBufferPointer<KernelMcsNode>.allocate(capacity: nodeCount)
    var initialized = 0
    if let base = nodes.baseAddress {
      for index in 0..<nodeCount {
        base.advanced(by: index).initialize(to: KernelMcsNode())
        initialized += 1
      }
    }
    defer {
      if let base = nodes.baseAddress {
        for index in 0..<initialized { base.advanced(by: index).deinitialize(count: 1) }
      }
      nodes.deallocate()
    }
    guard let lock = KernelMcsSpinLock(nodes: nodes, class: lockClass) else {
      return XCTFail("MCS lock setup")
    }
    body(lock)
  }

  func testAClassedLockRecordsTheOrderItIsTakenIn() throws {
    try XCTSkipUnless(LockOrderDebug.compiled)
    let installed = Installed()
    let outer = KernelSpinLock(class: LockClass(20))
    let inner = KernelSpinLock(class: LockClass(21))
    let plain = KernelSpinLock()
    outer.lock()
    plain.lock()
    inner.lock()
    XCTAssertEqual(installed.validator.pointee.heldDepth(context: 0), 2)
    // Released out of order: nothing is left held.
    outer.unlock()
    inner.unlock()
    plain.unlock()
    XCTAssertEqual(installed.validator.pointee.heldDepth(context: 0), 0)
    XCTAssertTrue(installed.validator.pointee.hasEdge(outer: 20, nested: 21))
    XCTAssertFalse(installed.validator.pointee.hasEdge(outer: 21, nested: 20))

    // The opposite order would close a cycle: the acquisition is refused
    // before the lock is entered, and nothing is recorded.
    inner.lock()
    XCTAssertEqual(LockOrderDebug.enter(20), .cycle(held: 21, acquiring: 20))
    XCTAssertFalse(installed.validator.pointee.hasEdge(outer: 21, nested: 20))
    XCTAssertEqual(installed.validator.pointee.heldDepth(context: 0), 1)
    // So is taking a second lock of the class already held.
    XCTAssertEqual(LockOrderDebug.enter(21), .cycle(held: 21, acquiring: 21))
    inner.unlock()
  }

  /// An installation carrying architecture interrupt hooks uses them only
  /// for cold first-edge validation. The first class of a held stack and
  /// every already-recorded nesting remain unmasked hot paths, while the one
  /// cold graph insertion restores the exact token before the lock acquires.
  func testInterruptHookInstallationMasksOnlyColdValidationInsertion() throws {
    try XCTSkipUnless(LockOrderDebug.compiled)
    let installed = Installed(interruptHooks: true)
    let outer = KernelSpinLock(class: LockClass(24))
    let inner = KernelSpinLock(class: LockClass(25))

    outer.lock()
    XCTAssertEqual(InterruptHookEvents.shared.take(), [])
    inner.lock()
    XCTAssertEqual(InterruptHookEvents.shared.take(), ["mask:1", "restore:1"])
    XCTAssertTrue(installed.validator.pointee.hasEdge(outer: 24, nested: 25))
    inner.unlock()
    outer.unlock()

    outer.lock()
    inner.lock()
    XCTAssertEqual(
      InterruptHookEvents.shared.take(), [],
      "the recorded edge must not pay the architecture mask on every acquisition")
    inner.unlock()
    outer.unlock()
    XCTAssertEqual(installed.validator.pointee.heldDepth(context: 0), 0)
  }

  /// Hookless reinstallation is exact lifecycle behavior rather than
  /// inheritance of stale architecture callbacks: uninstalling one validator
  /// and installing the original form leaves cold first-edge validation
  /// unmasked, as the composition explicitly contracted for.
  func testHooklessReinstallationDoesNotInheritInterruptHooks() throws {
    try XCTSkipUnless(LockOrderDebug.compiled)
    do {
      let first = Installed(interruptHooks: true)
      let outer = KernelSpinLock(class: LockClass(28))
      let inner = KernelSpinLock(class: LockClass(29))
      outer.lock()
      inner.lock()
      inner.unlock()
      outer.unlock()
      XCTAssertEqual(InterruptHookEvents.shared.take(), ["mask:1", "restore:1"])
      withExtendedLifetime(first) {}
    }

    let installed = Installed()
    let outer = KernelSpinLock(class: LockClass(28))
    let inner = KernelSpinLock(class: LockClass(29))
    outer.lock()
    inner.lock()
    inner.unlock()
    outer.unlock()
    XCTAssertEqual(InterruptHookEvents.shared.take(), [])
    XCTAssertTrue(installed.validator.pointee.hasEdge(outer: 28, nested: 29))
  }

  /// The scalable queued spinlock participates in validation exactly like
  /// the ticket spinlock: waiting-form acquisition is ordered before the
  /// spin, release removes the class in the owning context, and nested order
  /// is recorded once.
  func testAClassedMcsLockRecordsTheOrderItIsTakenIn() throws {
    try XCTSkipUnless(LockOrderDebug.compiled)
    let installed = Installed()
    withClassedMcsLock(LockClass(52)) { outer in
      withClassedMcsLock(LockClass(53)) { inner in
        guard case .acquired(let outerTicket) = outer.lock(node: 0) else {
          return XCTFail("outer MCS acquisition failed")
        }
        guard case .acquired(let innerTicket) = inner.lock(node: 1) else {
          return XCTFail("inner MCS acquisition failed")
        }
        XCTAssertEqual(installed.validator.pointee.heldDepth(context: 0), 2)
        XCTAssertTrue(installed.validator.pointee.hasEdge(outer: 52, nested: 53))
        XCTAssertEqual(inner.unlock(innerTicket), .released)
        XCTAssertEqual(outer.unlock(outerTicket), .released)
        XCTAssertEqual(installed.validator.pointee.heldDepth(context: 0), 0)
      }
    }
  }

  /// Refused overlapping node admission neither waits nor becomes held. It
  /// must therefore leave no validator edge behind; otherwise the refusal
  /// itself would fabricate lock ordering (or even a self-cycle) that no
  /// acquisition ever created.
  func testARefusedMcsNodeAdmissionRecordsNoOrder() throws {
    try XCTSkipUnless(LockOrderDebug.compiled)
    let installed = Installed()
    withClassedMcsLock(LockClass(56)) { outer in
      withClassedMcsLock(LockClass(57)) { inner in
        guard case .acquired(let outerTicket) = outer.lock(node: 0) else {
          return XCTFail("outer MCS acquisition failed")
        }
        XCTAssertEqual(outer.lock(node: 0), .contextBusy)
        guard case .acquired(let innerTicket) = inner.lock(node: 1) else {
          return XCTFail("inner MCS acquisition failed")
        }
        XCTAssertFalse(installed.validator.pointee.hasEdge(outer: 56, nested: 56))
        XCTAssertTrue(installed.validator.pointee.hasEdge(outer: 56, nested: 57))
        XCTAssertEqual(installed.validator.pointee.heldDepth(context: 0), 2)
        XCTAssertEqual(inner.unlock(innerTicket), .released)
        XCTAssertEqual(outer.unlock(outerTicket), .released)
        XCTAssertEqual(installed.validator.pointee.heldDepth(context: 0), 0)
      }
    }
  }

  /// A successful MCS try acquisition is a held-class event and records the
  /// same nesting edge as a waited acquisition, because later blocking
  /// acquisitions are constrained by every held class.
  func testAClassedMcsTryLockIsHeldAndOrdered() throws {
    try XCTSkipUnless(LockOrderDebug.compiled)
    let installed = Installed()
    withClassedMcsLock(LockClass(54)) { outer in
      withClassedMcsLock(LockClass(55)) { inner in
        guard case .acquired(let outerTicket) = outer.lock(node: 0) else {
          return XCTFail("outer MCS acquisition failed")
        }
        var pauses = 0
        guard case .acquired(let innerTicket) = inner.tryLock(node: 1, pause: { pauses += 1 }) else {
          return XCTFail("inner MCS try acquisition failed")
        }
        XCTAssertEqual(pauses, 0)
        XCTAssertEqual(installed.validator.pointee.heldDepth(context: 0), 2)
        XCTAssertTrue(installed.validator.pointee.hasEdge(outer: 54, nested: 55))
        XCTAssertEqual(inner.unlock(innerTicket), .released)
        XCTAssertEqual(outer.unlock(outerTicket), .released)
        XCTAssertEqual(installed.validator.pointee.heldDepth(context: 0), 0)
      }
    }
  }

  /// Validation receives the same architecture hint as the shaped lock entry
  /// that reached it. The two inner locks below are distinct instances, so
  /// their ticket admissions never contend; observed pauses can come only
  /// from the validator gate shared by the two first-edge insertions.
  func testShapedLockAcquisitionForwardsPauseToValidation() throws {
    try XCTSkipUnless(LockOrderDebug.compiled)
    let classes = 2048
    let installed = Installed(classes: classes, contexts: 4, depth: 2)
    for index in 1..<(classes - 2) {
      XCTAssertEqual(installed.validator.pointee.enter(context: 0, class: index), .entered)
      XCTAssertEqual(installed.validator.pointee.enter(context: 0, class: index + 1), .entered)
      XCTAssertTrue(installed.validator.pointee.exit(context: 0, class: index + 1))
      XCTAssertTrue(installed.validator.pointee.exit(context: 0, class: index))
    }

    let pauses = Atomic<Int>(0)
    DispatchQueue.concurrentPerform(iterations: 2) { context in
      becomeContext(context + 1)
      defer { becomeContext(nil) }
      let outer = KernelSpinLock(class: LockClass(UInt16(classes - 1)))
      let inner = KernelSpinLock(class: LockClass(1))
      outer.lock()
      inner.lock(pause: {
        pauses.wrappingAdd(1, ordering: .relaxed)
      })
      inner.unlock()
      outer.unlock()
    }
    XCTAssertGreaterThan(pauses.load(ordering: .relaxed), 0)
    XCTAssertTrue(installed.validator.pointee.hasEdge(outer: classes - 1, nested: 1))
  }

  /// A successful try-lock is held and ordered before its critical section.
  /// A failed try consumes no held-stack entry or order edge.
  func testATryLockIsHeldAndOrdered() throws {
    try XCTSkipUnless(LockOrderDebug.compiled)
    let installed = Installed()
    let first = KernelSpinLock(class: LockClass(30))
    let second = KernelSpinLock(class: LockClass(31))
    let third = KernelSpinLock(class: LockClass(32))
    first.lock()
    var pauses = 0
    XCTAssertTrue(second.tryLock(pause: { pauses += 1 }))
    XCTAssertFalse(second.tryLock(pause: { pauses += 1 }))
    XCTAssertEqual(pauses, 0)
    XCTAssertEqual(installed.validator.pointee.heldDepth(context: 0), 2)
    XCTAssertTrue(installed.validator.pointee.hasEdge(outer: 30, nested: 31))
    third.withLock {}
    XCTAssertTrue(installed.validator.pointee.hasEdge(outer: 31, nested: 32))
    second.unlock()
    first.unlock()
    XCTAssertEqual(installed.validator.pointee.heldDepth(context: 0), 0)
  }

  /// The module's own primitives are classed: a wait table's bucket is a
  /// class, two buckets nest inside it without an order of their own, and
  /// each context's held classes are its own.
  func testTheWaitTableTakesPartFromEveryThread() throws {
    try XCTSkipUnless(LockOrderDebug.compiled)
    let installed = Installed()
    let buckets = UnsafeMutableBufferPointer<AddressBucket>.allocate(capacity: 8)
    let sleepers = UnsafeMutableBufferPointer<AddressSleeper>.allocate(capacity: 8)
    for i in 0..<8 {
      buckets.initializeElement(at: i, to: AddressBucket())
      sleepers.initializeElement(at: i, to: AddressSleeper())
    }
    defer {
      buckets.deallocate()
      sleepers.deallocate()
    }
    struct Shared: @unchecked Sendable {
      let queue: UnsafeMutablePointer<AddressQueue>
      let outer: UnsafeMutablePointer<KernelSpinLock>
    }
    let shared = Shared(queue: .allocate(capacity: 1), outer: .allocate(capacity: 1))
    shared.queue.initialize(to: AddressQueue(buckets: buckets, sleepers: sleepers, pageBytes: 4096)!)
    shared.outer.initialize(to: KernelSpinLock(class: LockClass(40)))
    defer {
      shared.queue.deallocate()
      shared.outer.deallocate()
    }
    let done = DispatchSemaphore(value: 0)
    for thread in 0..<4 {
      Thread.detachNewThread {
        becomeContext(thread + 1)
        for round in 0..<2_000 {
          let from = WaitAddress(frame: UInt64(round % 16), offset: 0)
          let to = WaitAddress(frame: UInt64(round % 16 + 16), offset: 0)
          let queue = shared.queue
          shared.outer.pointee.withLock {
            _ = queue.pointee.arm(
              slot: thread, key: from, width: 4, expected: 0, deadline: .max, load: { 0 },
              now: { 0 }, change: { _ in })
            _ = queue.pointee.requeue(from: from, wake: 0, to: to, move: 1) { _ in }
            _ = queue.pointee.wake(to, count: .max) { _ in }
            _ = queue.pointee.wake(from, count: .max) { _ in }
          }
        }
        done.signal()
      }
    }
    for _ in 0..<4 { XCTAssertEqual(done.wait(timeout: .now() + 60), .success) }
    XCTAssertTrue(installed.validator.pointee.hasEdge(outer: 40, nested: Int(LockClass.waitBucket.raw)))
    XCTAssertFalse(
      installed.validator.pointee.hasEdge(
        outer: Int(LockClass.waitBucket.raw), nested: Int(LockClass.waitBucket.raw)))
    for context in 1...4 { XCTAssertEqual(installed.validator.pointee.heldDepth(context: context), 0) }
    XCTAssertTrue(Reports.shared.take().isEmpty)
  }

  /// Tarwin §15.1: a mutex is itself a lock class. Its acquisition stays in
  /// the sleeping thread's held stack while it waits, and cancellation driven
  /// by another context removes only that ungranted acquisition.
  func testSleepingMutexCarriesItsClassAcrossSleepAndCancellation() throws {
    try XCTSkipUnless(LockOrderDebug.compiled)
    let installed = Installed()
    withClassedMutex(LockClass(41)) { outer in
      withClassedMutex(LockClass(42)) { inner in
        XCTAssertEqual(outer.lock(thread: 1, context: 101, precedence: 1, ownerRunning: false), .acquired)
        becomeContext(1)
        XCTAssertEqual(inner.lock(thread: 2, context: 202, precedence: 1, ownerRunning: false), .acquired)
        var waiting: MutexTicket?
        switch outer.lock(thread: 2, context: 202, precedence: 2, ownerRunning: false) {
        case .queued(let ticket, _): waiting = ticket
        default: XCTFail("mutex contender did not queue")
        }
        XCTAssertEqual(installed.validator.pointee.heldDepth(context: 1), 2)
        XCTAssertTrue(installed.validator.pointee.hasEdge(outer: 42, nested: 41))
        becomeContext(0)
        guard let ticket = waiting else { return }
        XCTAssertTrue(outer.cancel(ticket))
        XCTAssertEqual(installed.validator.pointee.heldDepth(context: 1), 1)
        XCTAssertEqual(outer.unlock(thread: 1), .unlocked)
        XCTAssertEqual(installed.validator.pointee.heldDepth(context: 0), 0)
        becomeContext(1)
        XCTAssertEqual(inner.unlock(thread: 2), .unlocked)
        XCTAssertEqual(installed.validator.pointee.heldDepth(context: 1), 0)
        becomeContext(0)
      }
    }
  }

  /// Handoff transfers ownership to a waiter whose acquisition is already in
  /// its own context. The old owner's release must not consume that entry;
  /// the awakened owner's unlock does.
  func testSleepingMutexHandoffLeavesOwnershipInTheWaitingContext() throws {
    try XCTSkipUnless(LockOrderDebug.compiled)
    let installed = Installed()
    withClassedMutex(LockClass(43)) { mutex in
      XCTAssertEqual(mutex.lock(thread: 1, context: 101, precedence: 1, ownerRunning: false), .acquired)
      becomeContext(1)
      guard case .queued = mutex.lock(thread: 2, context: 202, precedence: 1, ownerRunning: false)
      else { return XCTFail("mutex contender did not queue") }
      becomeContext(0)
      guard case .handedOff(let handoff) = mutex.unlock(thread: 1)
      else { return XCTFail("missing mutex handoff") }
      XCTAssertEqual(handoff.thread, 2)
      XCTAssertEqual(installed.validator.pointee.heldDepth(context: 0), 0)
      XCTAssertEqual(installed.validator.pointee.heldDepth(context: 1), 1)
      becomeContext(1)
      XCTAssertEqual(mutex.unlock(thread: 2), .unlocked)
      XCTAssertEqual(installed.validator.pointee.heldDepth(context: 1), 0)
      becomeContext(0)
    }
  }

  /// The reader-writer lock uses the same sleeping-waiter rule for both
  /// kinds: cancellation removes an ungranted wait in the waiter's context,
  /// while write handoff leaves the acquisition there to be released by the
  /// writer that received it.
  func testSleepingRwLockCancellationAndWriteHandoffUseTheWaitersContext() throws {
    try XCTSkipUnless(LockOrderDebug.compiled)
    let installed = Installed()
    withClassedRwLock(LockClass(44)) { lock in
      XCTAssertEqual(lock.writeLock(thread: 1, context: 101, precedence: 1), .acquired)
      becomeContext(1)
      var reading: RwTicket?
      switch lock.readLock(thread: 2, context: 202, precedence: 1) {
      case .queued(let ticket): reading = ticket
      default: XCTFail("reader did not queue behind the writer")
      }
      becomeContext(0)
      guard let ticket = reading else { return }
      XCTAssertTrue(lock.cancel(ticket))
      XCTAssertEqual(installed.validator.pointee.heldDepth(context: 1), 0)
      XCTAssertEqual(lock.unlockWrite(thread: 1), .unlocked)
      XCTAssertEqual(installed.validator.pointee.heldDepth(context: 0), 0)

      XCTAssertEqual(lock.writeLock(thread: 1, context: 101, precedence: 1), .acquired)
      becomeContext(1)
      guard case .queued = lock.writeLock(thread: 2, context: 202, precedence: 1)
      else { return XCTFail("writer did not queue") }
      becomeContext(0)
      XCTAssertEqual(lock.unlockWrite(thread: 1), .handedOff)
      XCTAssertEqual(installed.validator.pointee.heldDepth(context: 0), 0)
      XCTAssertEqual(installed.validator.pointee.heldDepth(context: 1), 1)
      becomeContext(1)
      XCTAssertEqual(lock.unlockWrite(thread: 2), .unlocked)
      XCTAssertEqual(installed.validator.pointee.heldDepth(context: 1), 0)
      becomeContext(0)
    }
  }

  /// Read-to-write conversion is continuous ownership in the order validator:
  /// queueing it must not add a second held class, cancellation must not
  /// release the read ownership that remains, and the winning conversion must
  /// already be represented by the original read acquisition in the converting
  /// context. The peer's independent read ownership still enters and leaves in
  /// its own context.
  func testSleepingRwLockUpgradeIsContinuousOrderOwnership() throws {
    try XCTSkipUnless(LockOrderDebug.compiled)
    let installed = Installed()
    withClassedRwLock(LockClass(45)) { lock in
      XCTAssertEqual(lock.readLock(thread: 1, context: 101, precedence: 1), .acquired)
      becomeContext(1)
      XCTAssertEqual(lock.readLock(thread: 2, context: 202, precedence: 1), .acquired)
      becomeContext(0)
      XCTAssertEqual(installed.validator.pointee.heldDepth(context: 0), 1)
      XCTAssertEqual(installed.validator.pointee.heldDepth(context: 1), 1)

      guard case .queued(let first) = lock.upgradeRead(thread: 1)
      else { return XCTFail("first conversion did not queue") }
      XCTAssertEqual(installed.validator.pointee.heldDepth(context: 0), 1)
      XCTAssertTrue(lock.cancel(first))
      XCTAssertEqual(installed.validator.pointee.heldDepth(context: 0), 1)

      guard case .queued = lock.upgradeRead(thread: 1)
      else { return XCTFail("second conversion did not queue") }
      becomeContext(1)
      XCTAssertEqual(lock.unlockRead(thread: 2), .handedOff)
      XCTAssertEqual(installed.validator.pointee.heldDepth(context: 1), 0)
      XCTAssertEqual(installed.validator.pointee.heldDepth(context: 0), 1)
      becomeContext(0)
      XCTAssertEqual(lock.unlockWrite(thread: 1), .unlocked)
      XCTAssertEqual(installed.validator.pointee.heldDepth(context: 0), 0)
    }
  }

  /// A thread that is no context, and a lock taken while nothing is
  /// installed, are left alone.
  func testNothingIsValidatedWithoutAContextOrAValidator() throws {
    try XCTSkipUnless(LockOrderDebug.compiled)
    let a = KernelSpinLock(class: LockClass(50))
    let b = KernelSpinLock(class: LockClass(51))
    b.withLock { a.withLock {} }
    let installed = Installed()
    becomeContext(nil)
    b.withLock { a.withLock {} }
    becomeContext(0)
    XCTAssertFalse(installed.validator.pointee.hasEdge(outer: 51, nested: 50))
    a.withLock { b.withLock {} }
    XCTAssertTrue(installed.validator.pointee.hasEdge(outer: 50, nested: 51))
  }

  /// An acquisition whose order is known reads one matrix cell: a classed
  /// lock costs the same in an image of 16 classes as in one of 4,096 with
  /// every class already ordered before it.
  func testAClassedAcquisitionDoesNotGrowWithTheNumberOfClassesBenchmark() throws {
    try XCTSkipUnless(LockOrderDebug.compiled)
    func cpu() -> UInt64 {
      var ts = timespec()
      clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
      return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
    }
    var costs: [Double] = []
    for classes in [16, 4096] {
      let installed = Installed(classes: classes)
      let outer = KernelSpinLock(class: LockClass(1))
      for other in 2..<classes {
        XCTAssertEqual(installed.validator.pointee.enter(context: 1, class: other), .entered)
        XCTAssertEqual(installed.validator.pointee.enter(context: 1, class: 1), .entered)
        XCTAssertTrue(installed.validator.pointee.exit(context: 1, class: 1))
        XCTAssertTrue(installed.validator.pointee.exit(context: 1, class: other))
      }
      let held = KernelSpinLock(class: LockClass(UInt16(classes - 1)))
      let rounds = 200_000
      var best = UInt64.max
      for _ in 0..<5 {
        let start = cpu()
        for _ in 0..<rounds {
          held.lock()
          outer.lock()
          outer.unlock()
          held.unlock()
        }
        best = min(best, cpu() - start)
      }
      costs.append(Double(best) / Double(rounds))
      print("LockOrderDebugTests.nestedPair with \(classes) classes: \(costs.last!) ns")
    }
    XCTAssertLessThan(costs[1], costs[0] * 4)
  }
}
