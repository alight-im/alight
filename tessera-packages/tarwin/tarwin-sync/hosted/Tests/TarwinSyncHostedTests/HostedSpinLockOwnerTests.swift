import Dispatch
import Foundation
import Synchronization
import TarwinSync
import TarwinSyncHosted
import XCTest

private struct HostedMcsScopedFailure: Error {}

/// Host instrumentation for MCS mutual exclusion. The atomic depth is outside
/// the lock under test, so overlapping critical sections remain observable;
/// the protected count is mutated only while the primitive owns the section.
private final class HostedMcsCriticalProbe: @unchecked Sendable {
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

private final class HostedMcsResultBox<Value>: @unchecked Sendable {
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

/// Run one short-lived host thread. Pthread teardown is adjacent to, rather
/// than identical with, the body completion edge, so destructor-sensitive
/// tests poll for the recycled state after this helper returns.
private func runHostedMcsThread<Value: Sendable>(
  _ body: @escaping @Sendable () -> Value
) -> Value? {
  let box = HostedMcsResultBox<Value>()
  let done = DispatchSemaphore(value: 0)
  let thread = Thread {
    box.store(body())
    done.signal()
  }
  thread.start()
  guard done.wait(timeout: .now() + 10) == .success else { return nil }
  return box.load()
}

final class HostedSpinLockOwnerTests: XCTestCase {
  /// Zero node storage cannot represent even one execution context. Positive
  /// storage is adopted exactly and invalid node evidence remains the
  /// primitive's rather than being reinterpreted by the owner.
  func testHostedMcsSpinLockConstructionAndExactNodeAdmission() throws {
    XCTAssertNil(HostedMcsSpinLock(capacity: 0))
    let owner = try XCTUnwrap(HostedMcsSpinLock(capacity: 2))
    XCTAssertEqual(owner.capacity, 2)
    XCTAssertEqual(owner.lock.capacity(), 2)
    XCTAssertEqual(owner.lock.lock(node: -1), .invalid)
    XCTAssertEqual(owner.lock.lock(node: 2), .invalid)
    XCTAssertEqual(owner.lock.tryLock(node: 2), .invalid)
  }

  /// The owner keeps the execution-context node live across exact ticketed
  /// ownership and reuse. A second overlapping use of that same node is a
  /// typed refusal rather than recursive or corrupt queue admission.
  func testHostedMcsSpinLockOwnerPreservesExactNodeLifecycle() throws {
    let owner = try XCTUnwrap(HostedMcsSpinLock(capacity: 1))
    guard case .acquired(let first) = owner.lock.lock(node: 0) else {
      return XCTFail("initial MCS acquisition failed")
    }
    XCTAssertEqual(owner.lock.lock(node: 0), .contextBusy)
    XCTAssertEqual(owner.lock.tryLock(node: 0), .contextBusy)
    XCTAssertEqual(owner.lock.unlock(first), .released)
    XCTAssertEqual(owner.lock.unlock(first), .stale)

    guard case .acquired(let second) = owner.lock.tryLock(node: 0) else {
      return XCTFail("node reuse after release failed")
    }
    XCTAssertEqual(owner.lock.unlock(second), .released)
  }

  /// Concurrent host workers use distinct fixed nodes through the owner. The
  /// primitive's local-node queue must preserve mutual exclusion while every
  /// worker eventually acquires and releases without copying node storage.
  func testHostedMcsSpinLockOwnerConcurrentMutualExclusion() throws {
    let workerCount = 4
    let iterations = 500
    let owner = try XCTUnwrap(HostedMcsSpinLock(capacity: workerCount))
    let probe = HostedMcsCriticalProbe()

    DispatchQueue.concurrentPerform(iterations: workerCount) { node in
      for _ in 0..<iterations {
        guard case .acquired(let ticket) = owner.lock.lock(node: node) else {
          XCTFail("worker MCS acquisition failed")
          continue
        }
        probe.enter()
        probe.mutate()
        probe.exit()
        XCTAssertEqual(owner.lock.unlock(ticket), .released)
      }
    }

    XCTAssertEqual(probe.protectedCount, workerCount * iterations)
    XCTAssertEqual(probe.maximumObservedDepth, 1)
  }

  /// Explicit binding validates node shape and preserves one-owner-per-node
  /// and one-node-per-host-thread exclusion. Automatic binding returns an
  /// existing binding unchanged and otherwise allocates the lowest free node;
  /// fixed capacity exhaustion is nil rather than silently sharing a context.
  func testHostedMcsBindingRejectsInvalidDuplicateAndExhaustion() throws {
    struct ProbeResult: Sendable {
      var duplicate: Bool
      var automatic: Int?
    }

    let owner = try XCTUnwrap(HostedMcsSpinLock(capacity: 2))
    XCTAssertFalse(owner.bindCurrentThread(node: -1))
    XCTAssertFalse(owner.bindCurrentThread(node: 2))
    XCTAssertTrue(owner.bindCurrentThread(node: 1))
    XCTAssertTrue(owner.bindCurrentThread(node: 1))
    XCTAssertFalse(owner.bindCurrentThread(node: 0))
    XCTAssertEqual(owner.bindCurrentThread(), 1)
    XCTAssertEqual(owner.currentBoundNode(), 1)

    let workerBound = DispatchSemaphore(value: 0)
    let releaseWorker = DispatchSemaphore(value: 0)
    let workerDone = DispatchSemaphore(value: 0)
    let probeResult = HostedMcsResultBox<ProbeResult>()
    let worker = Thread {
      let duplicate = owner.bindCurrentThread(node: 1)
      let automatic = owner.bindCurrentThread()
      probeResult.store(ProbeResult(duplicate: duplicate, automatic: automatic))
      workerBound.signal()
      _ = releaseWorker.wait(timeout: .now() + 2)
      XCTAssertTrue(owner.unbindCurrentThread())
      workerDone.signal()
    }
    worker.start()
    XCTAssertEqual(workerBound.wait(timeout: .now() + 2), .success)
    XCTAssertEqual(probeResult.load()?.duplicate, false)
    XCTAssertEqual(probeResult.load()?.automatic, 0)

    guard case .some(let exhaustedBinding) = runHostedMcsThread({ owner.bindCurrentThread() })
    else {
      return XCTFail("automatic-capacity probe thread did not finish")
    }
    XCTAssertNil(exhaustedBinding)
    releaseWorker.signal()
    XCTAssertEqual(workerDone.wait(timeout: .now() + 2), .success)
    XCTAssertTrue(owner.unbindCurrentThread())
  }

  /// Current-thread acquisition uses exactly the bound node. The binding is
  /// execution-context lifetime ownership, so it cannot end while the ticket
  /// issued through it is live; release retires that evidence and makes the
  /// node recyclable rather than transferring its queue serial to a successor.
  func testHostedMcsCurrentThreadAcquisitionTracksLiveTicket() throws {
    let owner = try XCTUnwrap(HostedMcsSpinLock(capacity: 1))
    XCTAssertEqual(owner.lockCurrentThread(), .unbound)
    XCTAssertEqual(owner.tryLockCurrentThread(), .unbound)

    var maskCalls = 0
    var restores: [UInt64] = []
    XCTAssertEqual(
      owner.lockCurrentThreadInterrupts(
        mask: {
          maskCalls += 1
          return 7
        },
        restore: { restores.append($0) }),
      .unbound)
    XCTAssertEqual(maskCalls, 0)
    XCTAssertEqual(restores, [])

    XCTAssertEqual(owner.bindCurrentThread(), 0)
    guard case .acquired(let ticket) = owner.lockCurrentThread() else {
      return XCTFail("bound MCS acquisition failed")
    }
    XCTAssertEqual(ticket.node, 0)
    XCTAssertFalse(owner.unbindCurrentThread())
    XCTAssertEqual(owner.lockCurrentThread(), .contextBusy)
    XCTAssertEqual(owner.unlock(ticket), .released)
    XCTAssertTrue(owner.unbindCurrentThread())

    XCTAssertEqual(owner.bindCurrentThread(), 0)
    XCTAssertTrue(owner.unbindCurrentThread())
  }

  /// Interrupt-safe convenience acquisition forwards the architecture mask
  /// and relaxation hint through the primitive, carries exact ticket/token
  /// ownership and restores the token only after the release edge. Live
  /// interrupt-carrying ownership prevents unbinding exactly as a plain
  /// convenience ticket does.
  func testHostedMcsCurrentInterruptAcquisitionRestoresExactToken() throws {
    let owner = try XCTUnwrap(HostedMcsSpinLock(capacity: 1))
    XCTAssertEqual(owner.bindCurrentThread(), 0)

    var maskCalls = 0
    var restoreTokens: [UInt64] = []
    let result = owner.lockCurrentThreadInterrupts(
      mask: {
        maskCalls += 1
        return 77
      },
      restore: { restoreTokens.append($0) })
    guard case .acquired(let interruptTicket) = result else {
      return XCTFail("interrupt MCS acquisition failed")
    }
    XCTAssertEqual(maskCalls, 1)
    XCTAssertEqual(interruptTicket.token, 77)
    XCTAssertEqual(interruptTicket.ticket.node, 0)
    XCTAssertFalse(owner.unbindCurrentThread())
    XCTAssertEqual(restoreTokens, [])

    XCTAssertEqual(
      owner.unlockInterrupts(interruptTicket, restore: { restoreTokens.append($0) }),
      .released)
    XCTAssertEqual(restoreTokens, [77])
    XCTAssertTrue(owner.unbindCurrentThread())
  }

  /// A contended interrupt-safe try neither consumes the bound node nor
  /// leaves binding-lifetime evidence behind: the primitive restores the
  /// exact mask token before returning `.contended`, and the still-idle
  /// binding can end normally.
  func testHostedMcsInterruptTryContentionRestoresAndDoesNotBindTicket() throws {
    let owner = try XCTUnwrap(HostedMcsSpinLock(capacity: 2))
    guard case .acquired(let manual) = owner.lock.lock(node: 1) else {
      return XCTFail("manual contender acquisition failed")
    }
    XCTAssertTrue(owner.bindCurrentThread(node: 0))

    var restoreTokens: [UInt64] = []
    XCTAssertEqual(
      owner.tryLockCurrentThreadInterrupts(
        mask: { 9 },
        restore: { restoreTokens.append($0) }),
      .contended)
    XCTAssertEqual(restoreTokens, [9])
    XCTAssertTrue(owner.unbindCurrentThread())
    XCTAssertEqual(owner.lock.unlock(manual), .released)
  }

  /// Scoped current-thread acquisition keeps its convenience ticket hidden
  /// but still uses the owner's live-ticket binding evidence: unbind is
  /// refused inside the body and becomes possible immediately after the
  /// deferred release. An unbound thread receives exact evidence without
  /// running the body.
  func testHostedMcsScopedCurrentThreadTracksBindingAcrossExactScope() throws {
    let owner = try XCTUnwrap(HostedMcsSpinLock(capacity: 1))
    var unboundBodyRuns = 0
    let unbound: HostedMcsCurrentScopedLockResult<Int> = owner.withLockCurrentThread {
      unboundBodyRuns += 1
      return 0
    }
    switch consume unbound {
    case .completed:
      XCTFail("unbound scoped acquisition ran its body")
    case .contextBusy:
      XCTFail("unbound scoped acquisition was reported busy")
    case .unbound:
      break
    }
    XCTAssertEqual(unboundBodyRuns, 0)

    XCTAssertEqual(owner.bindCurrentThread(), 0)
    let result: HostedMcsCurrentScopedLockResult<Int> = owner.withLockCurrentThread {
      XCTAssertFalse(owner.unbindCurrentThread())
      return 44
    }
    switch consume result {
    case .completed(let value):
      XCTAssertEqual(value, 44)
    case .contextBusy:
      XCTFail("bound uncontended scoped acquisition was busy")
    case .unbound:
      XCTFail("bound scoped acquisition was unbound")
    }
    XCTAssertTrue(owner.unbindCurrentThread())
  }

  /// A throwing scoped body must retire both MCS ownership and the hosted
  /// binding's live-ticket evidence before the error escapes. Rebinding is
  /// therefore exact rather than depending on a caller-visible ticket.
  func testHostedMcsScopedCurrentThreadReleasesAcrossThrowingBody() throws {
    let owner = try XCTUnwrap(HostedMcsSpinLock(capacity: 1))
    XCTAssertEqual(owner.bindCurrentThread(), 0)
    var bodyRuns = 0

    do {
      let result: HostedMcsCurrentScopedLockResult<Int> = try owner.withLockCurrentThread { () -> Int in
        bodyRuns += 1
        throw HostedMcsScopedFailure()
      }
      _ = consume result
      XCTFail("throwing hosted scoped body returned normally")
    } catch {
      XCTAssertTrue(error is HostedMcsScopedFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertTrue(owner.unbindCurrentThread())
    XCTAssertEqual(owner.bindCurrentThread(), 0)
    XCTAssertTrue(owner.unbindCurrentThread())
  }

  /// Interrupt-scoped hosted acquisition hides the ticket and token while
  /// preserving their exact interval. The body runs after mask admission and
  /// before ownership release plus token restoration; a contended scoped try
  /// restores immediately and records no live binding evidence.
  func testHostedMcsScopedInterruptFormsPreserveExactTokenAndContention() throws {
    let owner = try XCTUnwrap(HostedMcsSpinLock(capacity: 2))
    guard case .acquired(let manual) = owner.lock.lock(node: 1) else {
      return XCTFail("manual contender acquisition failed")
    }
    XCTAssertTrue(owner.bindCurrentThread(node: 0))

    let token = UInt64(63)
    var events: [String] = []
    let mask = {
      events.append("mask")
      return token
    }
    let restore: (UInt64) -> Void = { events.append("restore:\($0)") }
    var refusedBodyRuns = 0
    let refused: HostedMcsCurrentScopedTryLockResult<Int> = owner.withTryLockCurrentThreadInterrupts(
      mask: mask, restore: restore
    ) {
      refusedBodyRuns += 1
      return 0
    }
    switch consume refused {
    case .completed:
      XCTFail("contended hosted scoped try ran its body")
    case .contended:
      break
    case .contextBusy:
      XCTFail("contended hosted scoped try was busy")
    case .unbound:
      XCTFail("contended hosted scoped try was unbound")
    }
    XCTAssertEqual(refusedBodyRuns, 0)
    XCTAssertEqual(events, ["mask", "restore:\(token)"])
    XCTAssertEqual(owner.lock.unlock(manual), .released)

    events = []
    let result: HostedMcsCurrentScopedLockResult<Int> = owner.withLockCurrentThreadInterrupts(
      mask: mask, restore: restore
    ) {
      events.append("body")
      XCTAssertFalse(owner.unbindCurrentThread())
      return 9
    }
    switch consume result {
    case .completed(let value):
      XCTAssertEqual(value, 9)
    case .contextBusy:
      XCTFail("uncontended hosted interrupt scope was busy")
    case .unbound:
      XCTFail("bound hosted interrupt scope was unbound")
    }
    XCTAssertEqual(events, ["mask", "body", "restore:\(token)"])
    XCTAssertTrue(owner.unbindCurrentThread())
  }

  /// Binding ownership ends with the host thread even without an explicit
  /// unbind. The test polls because pthread body completion and TLS teardown
  /// are adjacent rather than one edge; recycling before teardown would be
  /// exactly the numeric-thread-identifier reuse hazard being closed.
  func testHostedMcsThreadExitReleasesUnunboundNode() throws {
    let owner = try XCTUnwrap(HostedMcsSpinLock(capacity: 1))
    guard case .some(let boundNode) = runHostedMcsThread({ owner.bindCurrentThread() })
    else {
      return XCTFail("binding thread did not finish")
    }
    XCTAssertEqual(boundNode, 0)

    var recycled = false
    for _ in 0..<500 {
      if owner.bindCurrentThread(node: 0) {
        recycled = true
        break
      }
      Thread.sleep(forTimeInterval: 0.001)
    }
    XCTAssertTrue(recycled)
    XCTAssertTrue(owner.unbindCurrentThread())
  }

  /// A live binding owns the hosted object as execution-context state. The
  /// creator can drop its reference without destroying pinned node storage
  /// beneath the binding; explicit unbind ends that ownership.
  func testHostedMcsLiveBindingRetainsOwnerUntilUnbind() throws {
    var owner: HostedMcsSpinLock? = try XCTUnwrap(HostedMcsSpinLock(capacity: 1))
    weak var weakOwner = owner
    XCTAssertEqual(try XCTUnwrap(owner).bindCurrentThread(), 0)
    owner = nil

    let retained = try XCTUnwrap(weakOwner)
    XCTAssertEqual(retained.currentBoundNode(), 0)
    XCTAssertTrue(retained.unbindCurrentThread())
  }

  /// Concurrent host workers using automatic bindings exercise the complete
  /// composition rather than manually selected nodes. Every critical section
  /// remains exclusive and every worker unbinds only after its final ticket
  /// has been released.
  func testHostedMcsAutomaticBindingConcurrentMutualExclusion() throws {
    let workerCount = 4
    let iterations = 250
    let owner = try XCTUnwrap(HostedMcsSpinLock(capacity: workerCount))
    let probe = HostedMcsCriticalProbe()

    DispatchQueue.concurrentPerform(iterations: workerCount) { _ in
      guard owner.bindCurrentThread() != nil else {
        XCTFail("automatic MCS node allocation failed")
        return
      }
      for _ in 0..<iterations {
        guard case .acquired(let ticket) = owner.lockCurrentThread() else {
          XCTFail("bound worker MCS acquisition failed")
          continue
        }
        probe.enter()
        probe.mutate()
        probe.exit()
        XCTAssertEqual(owner.unlock(ticket), .released)
      }
      XCTAssertTrue(owner.unbindCurrentThread())
    }

    XCTAssertEqual(probe.protectedCount, workerCount * iterations)
    XCTAssertEqual(probe.maximumObservedDepth, 1)
  }
}
