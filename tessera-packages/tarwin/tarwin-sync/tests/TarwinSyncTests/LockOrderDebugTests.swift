import Foundation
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

/// Tarwin §15.1: in a debug build the locks themselves record the order in
/// which their classes are taken.
final class LockOrderDebugTests: XCTestCase {
  private final class Installed {
    let validator: UnsafeMutablePointer<LockOrderValidator>
    private let free: () -> Void
    init(classes: Int = 64, contexts: Int = 8, depth: Int = 8) {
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
      LockOrderDebug.install(
        UnsafePointer(validator), context: { hostContext() },
        report: { Reports.shared.add($0, $1) })
    }
    deinit {
      LockOrderDebug.uninstall()
      free()
    }
  }

  override func setUp() {
    becomeContext(0)
    _ = Reports.shared.take()
  }
  override func tearDown() { becomeContext(nil) }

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

  /// A try-lock never waits, so succeeding out of order is no violation; what
  /// is then waited for inside it is ordered after it.
  func testATryLockIsHeldButNotOrdered() throws {
    try XCTSkipUnless(LockOrderDebug.compiled)
    let installed = Installed()
    let first = KernelSpinLock(class: LockClass(30))
    let second = KernelSpinLock(class: LockClass(31))
    let third = KernelSpinLock(class: LockClass(32))
    first.withLock { second.withLock {} }
    second.lock()
    XCTAssertTrue(first.tryLock())
    XCTAssertFalse(first.tryLock())
    XCTAssertEqual(installed.validator.pointee.heldDepth(context: 0), 2)
    XCTAssertFalse(installed.validator.pointee.hasEdge(outer: 31, nested: 30))
    third.withLock {}
    XCTAssertTrue(installed.validator.pointee.hasEdge(outer: 30, nested: 32))
    first.unlock()
    second.unlock()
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
