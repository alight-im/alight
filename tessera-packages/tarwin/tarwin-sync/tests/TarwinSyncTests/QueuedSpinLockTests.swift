import Dispatch
import Foundation
import Synchronization
import XCTest

@testable import TarwinSync

/// Host pinning box for one fixed-node MCS lock. Production storage remains
/// caller-pinned and noncopyable; the object only keeps the test allocation
/// alive and shareable between host worker threads.
private final class McsLockFixture: @unchecked Sendable {
  let nodes: UnsafeMutableBufferPointer<KernelMcsNode>
  let lock: KernelMcsSpinLock

  init?(count: Int) {
    let nodes = UnsafeMutableBufferPointer<KernelMcsNode>.allocate(capacity: count)
    var initialized = 0
    if let base = nodes.baseAddress {
      for index in 0..<count {
        base.advanced(by: index).initialize(to: KernelMcsNode())
        initialized += 1
      }
    }
    guard let lock = KernelMcsSpinLock(nodes: nodes) else {
      if let base = nodes.baseAddress {
        for index in 0..<initialized { base.advanced(by: index).deinitialize(count: 1) }
      }
      nodes.deallocate()
      return nil
    }
    self.nodes = nodes
    self.lock = lock
  }

  deinit {
    if let base = nodes.baseAddress {
      for index in nodes.indices { base.advanced(by: index).deinitialize(count: 1) }
    }
    nodes.deallocate()
  }
}

private struct ScopedBodyFailure: Error {}

private final class OrderRecorder: @unchecked Sendable {
  private let gate = NSLock()
  private var values: [Int] = []

  func append(_ value: Int) {
    gate.lock()
    values.append(value)
    gate.unlock()
  }

  var snapshot: [Int] {
    gate.lock()
    defer { gate.unlock() }
    return values
  }
}

/// Host instrumentation for mutual-exclusion behavior. The atomic depth is
/// outside the lock under test, so overlapping critical sections are visible
/// even if the implementation regresses; the protected count is mutated only
/// inside the critical section and read after every worker has finished.
private final class CriticalSectionProbe: @unchecked Sendable {
  private let depth = Atomic<Int>(0)
  private let maximumDepth = Atomic<Int>(0)
  private(set) var protectedCount = 0

  func enter() {
    depth.wrappingAdd(1, ordering: .sequentiallyConsistent)
    let current = depth.load(ordering: .sequentiallyConsistent)
    while true {
      let maximum = maximumDepth.load(ordering: .sequentiallyConsistent)
      guard current > maximum else { break }
      if maximumDepth.compareExchange(
        expected: maximum, desired: current, ordering: .sequentiallyConsistent
      ).exchanged { break }
    }
  }

  func mutate() {
    protectedCount += 1
  }

  func exit() {
    depth.wrappingSubtract(1, ordering: .sequentiallyConsistent)
  }

  var maximumObservedDepth: Int {
    maximumDepth.load(ordering: .sequentiallyConsistent)
  }
}

final class QueuedSpinLockTests: XCTestCase {
  private func acquire(
    _ result: KernelMcsAcquireResult,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws -> KernelMcsTicket {
    guard case .acquired(let ticket) = result else {
      XCTFail("expected MCS acquisition, got \(result)", file: file, line: line)
      throw XCTSkip("acquisition precondition failed")
    }
    return ticket
  }

  private func acquire(
    _ result: KernelMcsTryAcquireResult,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws -> KernelMcsTicket {
    guard case .acquired(let ticket) = result else {
      XCTFail("expected MCS try acquisition, got \(result)", file: file, line: line)
      throw XCTSkip("try acquisition precondition failed")
    }
    return ticket
  }

  func testEmptyStorageAndInvalidNodeAreRefused() throws {
    XCTAssertNil(McsLockFixture(count: 0))
    let fixture = try XCTUnwrap(McsLockFixture(count: 2))
    XCTAssertEqual(fixture.lock.capacity(), 2)
    XCTAssertEqual(fixture.lock.lock(node: -1), .invalid)
    XCTAssertEqual(fixture.lock.lock(node: 2), .invalid)
    XCTAssertEqual(fixture.lock.tryLock(node: 2), .invalid)
    XCTAssertEqual(
      fixture.lock.unlock(KernelMcsTicket(node: 2, serial: 1)),
      .invalid)
  }

  func testUncontendedAcquisitionReleaseAndNodeReuse() throws {
    let fixture = try XCTUnwrap(McsLockFixture(count: 1))
    for _ in 0..<1_000 {
      let ticket = try acquire(fixture.lock.lock(node: 0))
      XCTAssertEqual(fixture.lock.unlock(ticket), .released)
    }
    XCTAssertEqual(fixture.lock.diagnosticTail, 0)
  }

  func testOverlappingUseOfOneNodeIsRefusedWithoutQueueingIt() throws {
    let fixture = try XCTUnwrap(McsLockFixture(count: 2))
    let owner = try acquire(fixture.lock.lock(node: 0))
    XCTAssertEqual(fixture.lock.lock(node: 0), .contextBusy)
    XCTAssertEqual(fixture.lock.tryLock(node: 0), .contextBusy)
    XCTAssertEqual(fixture.lock.unlock(owner), .released)

    let reused = try acquire(fixture.lock.lock(node: 0))
    XCTAssertEqual(fixture.lock.unlock(reused), .released)
  }

  func testTryLockIsNonDestructiveWhenContendedAndExactWhenFree() throws {
    let fixture = try XCTUnwrap(McsLockFixture(count: 2))
    let owner = try acquire(fixture.lock.lock(node: 0))
    XCTAssertEqual(fixture.lock.tryLock(node: 1), .contended)
    XCTAssertEqual(fixture.lock.unlock(owner), .released)

    let winner = try acquire(fixture.lock.tryLock(node: 1))
    XCTAssertEqual(fixture.lock.unlock(winner), .released)
    XCTAssertEqual(fixture.lock.diagnosticTail, 0)
  }

  func testStaleTicketCannotReleaseReusedNodeOrOpenOwnedLock() throws {
    let fixture = try XCTUnwrap(McsLockFixture(count: 2))
    let first = try acquire(fixture.lock.lock(node: 0))
    XCTAssertEqual(fixture.lock.unlock(first), .released)
    let second = try acquire(fixture.lock.lock(node: 0))

    XCTAssertEqual(fixture.lock.unlock(first), .stale)
    XCTAssertEqual(fixture.lock.tryLock(node: 1), .contended)
    XCTAssertEqual(fixture.lock.unlock(second), .released)
    XCTAssertEqual(fixture.lock.unlock(second), .stale)
  }

  /// A ticket is a copyable value at the language level, so release authority
  /// itself must be atomic. Racing copies must not both pass liveness
  /// validation and perform two queue mutations: exactly one copy is the
  /// release edge and every other copy is stale evidence.
  func testConcurrentDuplicateReleaseHasExactlyOneWinner() throws {
    let fixture = try XCTUnwrap(McsLockFixture(count: 2))
    let ticket = try acquire(fixture.lock.lock(node: 0))
    let released = Atomic<Int>(0)
    let stale = Atomic<Int>(0)

    DispatchQueue.concurrentPerform(iterations: 8) { _ in
      switch fixture.lock.unlock(ticket) {
      case .released:
        released.wrappingAdd(1, ordering: .sequentiallyConsistent)
      case .stale:
        stale.wrappingAdd(1, ordering: .sequentiallyConsistent)
      case .invalid:
        XCTFail("a valid node was reported invalid")
      }
    }

    XCTAssertEqual(released.load(ordering: .sequentiallyConsistent), 1)
    XCTAssertEqual(stale.load(ordering: .sequentiallyConsistent), 7)
    XCTAssertEqual(fixture.lock.diagnosticTail, 0)
    let next = try acquire(fixture.lock.tryLock(node: 0))
    XCTAssertEqual(fixture.lock.unlock(next), .released)
  }

  /// Queue formation is made deterministic by waiting for each successor's
  /// tail exchange before starting the next waiter. Release then has only one
  /// correct behavioral order: the exact tail-insertion order.
  func testQueuedWaitersReceiveOwnershipInFifoOrder() throws {
    let fixture = try XCTUnwrap(McsLockFixture(count: 4))
    let owner = try acquire(fixture.lock.lock(node: 0))
    let recorder = OrderRecorder()
    let group = DispatchGroup()

    for node in 1...3 {
      group.enter()
      DispatchQueue.global().async {
        defer { group.leave() }
        guard case .acquired(let ticket) = fixture.lock.lock(node: node) else { return }
        recorder.append(node)
        XCTAssertEqual(fixture.lock.unlock(ticket), .released)
      }
      let deadline = Date().addingTimeInterval(2)
      while fixture.lock.diagnosticTail != UInt64(node + 1), Date() < deadline {}
      XCTAssertEqual(fixture.lock.diagnosticTail, UInt64(node + 1))
    }

    XCTAssertEqual(fixture.lock.unlock(owner), .released)
    XCTAssertEqual(group.wait(timeout: .now() + 5), .success)
    XCTAssertEqual(recorder.snapshot, [1, 2, 3])
  }

  /// The contended path must be a mutual-exclusion primitive, not merely a
  /// queue that eventually returns. Workers use distinct fixed nodes and the
  /// atomic depth instrumentation detects overlap independently of the lock.
  func testConcurrentCriticalSectionsNeverOverlapAtScale() throws {
    let workers = 8
    let iterations = 1_000
    let fixture = try XCTUnwrap(McsLockFixture(count: workers))
    let probe = CriticalSectionProbe()

    DispatchQueue.concurrentPerform(iterations: workers) { worker in
      for _ in 0..<iterations {
        guard case .acquired(let ticket) = fixture.lock.lock(node: worker) else {
          XCTFail("worker \(worker) could not acquire its distinct node")
          return
        }
        probe.enter()
        probe.mutate()
        probe.exit()
        XCTAssertEqual(fixture.lock.unlock(ticket), .released)
      }
    }

    XCTAssertEqual(probe.protectedCount, workers * iterations)
    XCTAssertEqual(probe.maximumObservedDepth, 1)
    XCTAssertEqual(fixture.lock.diagnosticTail, 0)
  }

  /// Failed try acquisition retires the node completely. This repeated race
  /// shape catches the edge in which a failed tail compare-exchange leaves
  /// the node occupied or linked without an owner.
  func testTryContentionAndNodeRetirementTurnoverAtScale() throws {
    let fixture = try XCTUnwrap(McsLockFixture(count: 2))
    for _ in 0..<5_000 {
      let owner = try acquire(fixture.lock.lock(node: 0))
      XCTAssertEqual(fixture.lock.tryLock(node: 1), .contended)
      XCTAssertEqual(fixture.lock.unlock(owner), .released)
      let retry = try acquire(fixture.lock.tryLock(node: 1))
      XCTAssertEqual(fixture.lock.unlock(retry), .released)
    }
    XCTAssertEqual(fixture.lock.diagnosticTail, 0)
  }

  func testInterruptFormsCarryExactTokenAndRestoreFailedAdmission() throws {
    enum Event: Equatable {
      case mask(UInt64)
      case restore(UInt64)
      case critical
    }

    let fixture = try XCTUnwrap(McsLockFixture(count: 1))
    var events: [Event] = []
    let token = UInt64(0xA5A5)
    let restore: (UInt64) -> Void = { events.append(.restore($0)) }

    switch fixture.lock.lockInterrupts(
      node: 0,
      mask: {
        events.append(.mask(token))
        return token
      },
      restore: restore
    ) {
    case .acquired(let interruptTicket):
      events.append(.critical)
      XCTAssertEqual(fixture.lock.unlockInterrupts(interruptTicket, restore: restore), .released)
    case .contextBusy, .invalid:
      XCTFail("uncontended interrupt acquisition failed")
    }
    XCTAssertEqual(events, [.mask(token), .critical, .restore(token)])

    events.removeAll()
    XCTAssertEqual(
      fixture.lock.lockInterrupts(
        node: 9,
        mask: {
          events.append(.mask(token))
          return token
        },
        restore: restore),
      .invalid)
    XCTAssertEqual(events, [.mask(token), .restore(token)])
  }

  func testInterruptTryFailureRestoresAndSuccessTransfersExactTicket() throws {
    let fixture = try XCTUnwrap(McsLockFixture(count: 2))
    let owner = try acquire(fixture.lock.lock(node: 0))
    var restored: UInt64?
    let token = UInt64(0x5A)
    let restore: (UInt64) -> Void = { restored = $0 }

    var pauses = 0
    XCTAssertEqual(
      fixture.lock.tryLockInterrupts(
        node: 1,
        pause: { pauses += 1 },
        mask: { token },
        restore: restore),
      .contended)
    XCTAssertEqual(pauses, 0)
    XCTAssertEqual(restored, token)
    XCTAssertEqual(fixture.lock.unlock(owner), .released)

    restored = nil
    guard case .acquired(let interruptTicket) = fixture.lock.tryLockInterrupts(
      node: 1,
      mask: { token },
      restore: restore
    ) else {
      XCTFail("free interrupt try acquisition did not acquire")
      return
    }
    XCTAssertNil(restored)
    XCTAssertEqual(fixture.lock.unlockInterrupts(interruptTicket, restore: restore), .released)
    XCTAssertEqual(restored, token)
  }

  /// Caller-shaped waiting is an edge only behind an earlier owner. Immediate
  /// acquisition and empty-tail release must not pay or observe a pause at
  /// all; contention must keep FIFO ownership while the architecture hint is
  /// active in the local-node wait.
  func testShapedAcquisitionPauseRunsOnlyBehindEarlierOwner() throws {
    let fixture = try XCTUnwrap(McsLockFixture(count: 2))
    let immediatePauses = Atomic<Int>(0)
    let immediate = try acquire(fixture.lock.lock(node: 0, pause: {
      immediatePauses.wrappingAdd(1, ordering: .sequentiallyConsistent)
    }))
    XCTAssertEqual(immediatePauses.load(ordering: .sequentiallyConsistent), 0)

    let waitingPauses = Atomic<Int>(0)
    let entered = Atomic<Bool>(false)
    let acquired = Atomic<Bool>(false)
    let group = DispatchGroup()
    group.enter()
    DispatchQueue.global().async {
      defer { group.leave() }
      guard case .acquired(let ticket) = fixture.lock.lock(node: 1, pause: {
        waitingPauses.wrappingAdd(1, ordering: .sequentiallyConsistent)
      }) else {
        XCTFail("shaped contended acquisition failed")
        return
      }
      entered.store(true, ordering: .sequentiallyConsistent)
      acquired.store(true, ordering: .sequentiallyConsistent)
      XCTAssertEqual(fixture.lock.unlock(ticket), .released)
    }

    let deadline = Date().addingTimeInterval(2)
    while waitingPauses.load(ordering: .sequentiallyConsistent) == 0, Date() < deadline {}
    XCTAssertGreaterThan(waitingPauses.load(ordering: .sequentiallyConsistent), 0)
    XCTAssertFalse(entered.load(ordering: .sequentiallyConsistent))
    XCTAssertEqual(fixture.lock.unlock(immediate), .released)
    XCTAssertEqual(group.wait(timeout: .now() + 2), .success)
    XCTAssertTrue(acquired.load(ordering: .sequentiallyConsistent))
  }

  /// The release pause is scoped to the successor-link window. Retiring an
  /// unlinked tail is the hot empty-release edge and must never invoke it,
  /// while the interrupt-carrying shaped forms still preserve exact mask and
  /// restore ownership ordering.
  func testShapedReleaseAndInterruptFormsPreserveEmptyEdgeAndTokens() throws {
    let fixture = try XCTUnwrap(McsLockFixture(count: 1))
    let releasePauses = Atomic<Int>(0)
    let token = UInt64(0xC3)
    var events: [String] = []
    let restore: (UInt64) -> Void = { events.append("restore:\($0)") }

    guard case .acquired(let interruptTicket) = fixture.lock.lockInterrupts(
      node: 0,
      mask: {
        events.append("mask")
        return token
      },
      pause: {
        releasePauses.wrappingAdd(1, ordering: .sequentiallyConsistent)
      },
      restore: restore
    ) else {
      return XCTFail("uncontended shaped interrupt acquisition failed")
    }
    XCTAssertEqual(
      fixture.lock.unlockInterrupts(
        interruptTicket,
        pause: {
          releasePauses.wrappingAdd(1, ordering: .sequentiallyConsistent)
        },
        restore: restore),
      .released)
    XCTAssertEqual(events, ["mask", "restore:\(token)"])
    XCTAssertEqual(releasePauses.load(ordering: .sequentiallyConsistent), 0)
    XCTAssertEqual(fixture.lock.diagnosticTail, 0)
  }

  /// Scoped acquisition returns the body's value while keeping the ticket
  /// inside the primitive. Ownership is visible during the body and retired
  /// before the result is consumed; invalid admission runs no body.
  func testScopedLockReturnsBodyValueAndRetiresExactOwnership() throws {
    let fixture = try XCTUnwrap(McsLockFixture(count: 1))
    var invalidBodyRuns = 0

    let result: KernelMcsScopedLockResult<Int> = fixture.lock.withLock(node: 0) {
      XCTAssertNotEqual(fixture.lock.diagnosticTail, 0)
      return 37
    }
    switch consume result {
    case .completed(let value):
      XCTAssertEqual(value, 37)
    case .contextBusy:
      XCTFail("uncontended scoped acquisition was busy")
    case .invalid:
      XCTFail("uncontended scoped acquisition was invalid")
    }
    XCTAssertEqual(fixture.lock.diagnosticTail, 0)

    let invalid: KernelMcsScopedLockResult<Int> = fixture.lock.withLock(node: 1) {
      invalidBodyRuns += 1
      return 0
    }
    switch consume invalid {
    case .completed:
      XCTFail("invalid scoped acquisition ran its body")
    case .contextBusy:
      XCTFail("invalid node was reported as overlapping use")
    case .invalid:
      break
    }
    XCTAssertEqual(invalidBodyRuns, 0)
  }

  /// A throwing body must not strand MCS ownership. The scoped form is the
  /// only place the ticket exists, so its deferred release is the exact owner
  /// edge before the error escapes.
  func testScopedLockReleasesAcrossThrowingBody() throws {
    let fixture = try XCTUnwrap(McsLockFixture(count: 1))
    var bodyRuns = 0

    do {
      let result: KernelMcsScopedLockResult<Int> = try fixture.lock.withLock(node: 0) { () -> Int in
        bodyRuns += 1
        throw ScopedBodyFailure()
      }
      _ = consume result
      XCTFail("throwing scoped body returned normally")
    } catch {
      XCTAssertTrue(error is ScopedBodyFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(fixture.lock.diagnosticTail, 0)

    guard case .acquired(let ticket) = fixture.lock.lock(node: 0) else {
      return XCTFail("node was not reusable after a throwing scoped body")
    }
    XCTAssertEqual(fixture.lock.unlock(ticket), .released)
  }

  /// Interrupt-safe scoped acquisition places the whole body inside the exact
  /// mask token interval and restores it after ownership release. A throwing
  /// body receives the same restoration, so no architecture token leaks with
  /// the error path.
  func testScopedInterruptLockBracketsBodyAndRestoresAcrossThrow() throws {
    let fixture = try XCTUnwrap(McsLockFixture(count: 1))
    let token = UInt64(91)
    var events: [String] = []
    let mask = {
      events.append("mask")
      return token
    }
    let restore: (UInt64) -> Void = { events.append("restore:\($0)") }

    do {
      let result: KernelMcsScopedLockResult<Int> = try fixture.lock.withLockInterrupts(
        node: 0, mask: mask, restore: restore
      ) { () -> Int in
        events.append("body")
        throw ScopedBodyFailure()
      }
      _ = consume result
      XCTFail("throwing interrupt-scoped body returned normally")
    } catch {
      XCTAssertTrue(error is ScopedBodyFailure)
    }
    XCTAssertEqual(events, ["mask", "body", "restore:\(token)"])
    XCTAssertEqual(fixture.lock.diagnosticTail, 0)
  }

  /// Scoped try acquisition preserves exact nonblocking refusals. A nested
  /// attempt on the live node is `.contextBusy` without waiting, contention
  /// runs no body, and the uncontended case returns the body's evidence after
  /// releasing the tail.
  func testScopedTryLockPreservesContentionAndBusyEvidence() throws {
    let fixture = try XCTUnwrap(McsLockFixture(count: 2))
    var bodyRuns = 0

    let first = try acquire(fixture.lock.lock(node: 0))
    let contended: KernelMcsScopedTryLockResult<Int> = fixture.lock.withTryLock(node: 1) {
      bodyRuns += 1
      return 0
    }
    switch consume contended {
    case .completed:
      XCTFail("occupied tail was acquired by scoped try")
    case .contended:
      break
    case .contextBusy:
      XCTFail("occupied tail was reported as overlapping node use")
    case .invalid:
      XCTFail("occupied tail was reported as invalid")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(fixture.lock.unlock(first), .released)

    let nested: KernelMcsScopedTryLockResult<Bool> = fixture.lock.withTryLock(node: 0) {
      let nested: KernelMcsScopedTryLockResult<Int> = fixture.lock.withTryLock(node: 0) {
        bodyRuns += 1
        return 1
      }
      switch consume nested {
      case .completed:
        return false
      case .contended:
        return false
      case .invalid:
        return false
      case .contextBusy:
        return true
      }
    }
    switch consume nested {
    case .completed(let wasBusy):
      XCTAssertTrue(wasBusy)
    case .contended:
      XCTFail("outer uncontended scoped try was contended")
    case .contextBusy:
      XCTFail("outer uncontended scoped try was busy")
    case .invalid:
      XCTFail("outer uncontended scoped try was invalid")
    }

    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(fixture.lock.diagnosticTail, 0)
  }

  /// Interrupt-safe scoped try acquisition restores immediately for a
  /// contention refusal, while success keeps the body and ownership release
  /// inside the exact token interval before restoring.
  func testScopedTryInterruptLockRestoresAcrossContentionAndSuccess() throws {
    let fixture = try XCTUnwrap(McsLockFixture(count: 2))
    let token = UInt64(73)
    var events: [String] = []
    let mask = {
      events.append("mask")
      return token
    }
    let restore: (UInt64) -> Void = { events.append("restore:\($0)") }

    let first = try acquire(fixture.lock.lock(node: 0))
    let refused: KernelMcsScopedTryLockResult<Int> = fixture.lock.withTryLockInterrupts(
      node: 1, mask: mask, restore: restore
    ) {
      XCTFail("contended scoped try ran its body")
      return 0
    }
    switch consume refused {
    case .completed:
      XCTFail("occupied tail was acquired by interrupt-scoped try")
    case .contended:
      break
    case .contextBusy:
      XCTFail("occupied tail was reported as overlapping node use")
    case .invalid:
      XCTFail("occupied tail was reported as invalid")
    }
    XCTAssertEqual(events, ["mask", "restore:\(token)"])
    XCTAssertEqual(fixture.lock.unlock(first), .released)

    events = []
    let acquired: KernelMcsScopedTryLockResult<Int> = fixture.lock.withTryLockInterrupts(
      node: 1, mask: mask, restore: restore
    ) {
      events.append("body")
      return 5
    }
    switch consume acquired {
    case .completed(let value):
      XCTAssertEqual(value, 5)
    case .contended:
      XCTFail("uncontended interrupt-scoped try was contended")
    case .contextBusy:
      XCTFail("uncontended interrupt-scoped try was busy")
    case .invalid:
      XCTFail("uncontended interrupt-scoped try was invalid")
    }
    XCTAssertEqual(events, ["mask", "body", "restore:\(token)"])
    XCTAssertEqual(fixture.lock.diagnosticTail, 0)
  }

  /// The uncontended hot path is one tail exchange plus one tail retirement;
  /// it must not scan capacity or take another gate. This benchmark exists to
  /// catch a regression toward capacity-shaped or allocation-shaped work.
  func testUncontendedTurnoverBenchmark() throws {
    let fixture = try XCTUnwrap(McsLockFixture(count: 1))
    measure {
      for _ in 0..<20_000 {
        guard case .acquired(let ticket) = fixture.lock.lock(node: 0) else {
          XCTFail("uncontended benchmark acquisition failed")
          return
        }
        guard fixture.lock.unlock(ticket) == .released else {
          XCTFail("uncontended benchmark release failed")
          return
        }
      }
    }
  }

  /// Fixed-node contended turnover at machine scale exercises the successor
  /// publication edge rather than a no-queue fast path. The test measures
  /// behavior but asserts only correctness: every iteration is protected,
  /// never overlapping, and every owner releases exactly once.
  func testContendedTurnoverBenchmarkAtFixedNodeScale() throws {
    let workers = 8
    let iterations = 300
    let fixture = try XCTUnwrap(McsLockFixture(count: workers))
    let probe = CriticalSectionProbe()

    measure {
      DispatchQueue.concurrentPerform(iterations: workers) { worker in
        for _ in 0..<iterations {
          guard case .acquired(let ticket) = fixture.lock.lock(node: worker) else {
            XCTFail("contended benchmark acquisition failed")
            return
          }
          probe.enter()
          probe.mutate()
          probe.exit()
          guard fixture.lock.unlock(ticket) == .released else {
            XCTFail("contended benchmark release failed")
            return
          }
        }
      }
    }
    XCTAssertEqual(probe.maximumObservedDepth, 1)
  }
}
