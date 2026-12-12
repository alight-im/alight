import Dispatch
import Foundation
import TarwinSync
import TarwinSyncHosted
import XCTest

private final class HostedOrderInterruptHooks: @unchecked Sendable {
  static let shared = HostedOrderInterruptHooks()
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

private func hostedOrderInterruptMask() -> UInt64 {
  HostedOrderInterruptHooks.shared.mask()
}

private func hostedOrderInterruptRestore(_ token: UInt64) {
  HostedOrderInterruptHooks.shared.restore(token)
}

private final class HostedOrderResultBox<Value>: @unchecked Sendable {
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

private final class HostedOrderAsyncResult<Value>: @unchecked Sendable {
  let box = HostedOrderResultBox<Value>()
  let done = DispatchSemaphore(value: 0)
}

private func runHostedOrderAsync<Value: Sendable>(
  _ body: @escaping @Sendable () -> Value
) -> HostedOrderAsyncResult<Value> {
  let result = HostedOrderAsyncResult<Value>()
  DispatchQueue.global().async {
    result.box.store(body())
    result.done.signal()
  }
  return result
}

private func finishHostedOrder<Value>(
  _ result: HostedOrderAsyncResult<Value>, file: StaticString = #filePath, line: UInt = #line
) -> Value? {
  guard result.done.wait(timeout: .now() + 2) == .success else {
    XCTFail("host thread did not finish", file: file, line: line)
    return nil
  }
  return result.box.load()
}

/// Run one short-lived pthread-backed host thread. Tests that need the
/// thread-exit destructor poll after joining the body because body completion
/// and pthread teardown are adjacent but not the same instant.
private func runHostedOrderThread<Value: Sendable>(
  _ body: @escaping @Sendable () -> Value
) -> Value? {
  let box = HostedOrderResultBox<Value>()
  let done = DispatchSemaphore(value: 0)
  let thread = Thread {
    box.store(body())
    done.signal()
  }
  thread.start()
  guard done.wait(timeout: .now() + 10) == .success else { return nil }
  return box.load()
}

final class HostedLockOrderValidatorTests: XCTestCase {
  /// Binding a host thread supplies the dense context that classed kernel
  /// locks need. Nesting records the exact class edge, arbitrary release
  /// order unwinds the held stack, and a context cannot be recycled while a
  /// class is still held.
  func testBoundThreadValidatesClassedLockNesting() throws {
    try XCTSkipUnless(LockOrderDebug.compiled)
    let order = try XCTUnwrap(
      HostedLockOrderValidator(classCount: 64, contextCount: 2, depthLimit: 4))
    defer { order.close() }

    XCTAssertNil(order.currentContext())
    XCTAssertTrue(order.bindCurrentThread(41))
    XCTAssertEqual(order.currentContext(), 0)
    XCTAssertEqual(order.currentBoundThread(), 41)
    XCTAssertEqual(order.context(forKernelThread: 41), 0)
    XCTAssertEqual(order.boundContextCount, 1)

    let outer = KernelSpinLock(class: LockClass(32))
    let inner = KernelSpinLock(class: LockClass(33))
    outer.lock()
    inner.lock()
    order.withValidator { validator in
      XCTAssertEqual(validator.heldDepth(context: 0), 2)
      XCTAssertTrue(validator.hasEdge(outer: 32, nested: 33))
      XCTAssertFalse(validator.hasEdge(outer: 33, nested: 32))
    }
    XCTAssertFalse(order.unbindCurrentThread())

    // Release order is deliberately not nesting order: leaving may remove a
    // class from wherever it is held because release order cannot deadlock.
    outer.unlock()
    inner.unlock()
    order.withValidator { validator in
      XCTAssertEqual(validator.heldDepth(context: 0), 0)
    }
    XCTAssertTrue(order.unbindCurrentThread())
    XCTAssertNil(order.currentContext())
    XCTAssertNil(order.currentBoundThread())
    XCTAssertEqual(order.boundContextCount, 0)
  }

  /// A hosted installation can carry the architecture interrupt hooks through
  /// to process-wide classed-lock validation. The outermost acquisition and
  /// recorded-edge reacquisition stay unmasked, cold first-edge insertion
  /// restores the exact token, and a half-installed hook pair is refused
  /// rather than becoming an unpaired mask or restore.
  func testInterruptHookInstallationMasksOnlyColdValidationInsertion() throws {
    try XCTSkipUnless(LockOrderDebug.compiled)
    XCTAssertNil(
      HostedLockOrderValidator(
        classCount: 16, contextCount: 2, depthLimit: 2,
        interruptMask: hostedOrderInterruptMask))
    let order = try XCTUnwrap(
      HostedLockOrderValidator(
        classCount: 64, contextCount: 2, depthLimit: 4,
        interruptMask: hostedOrderInterruptMask,
        interruptRestore: hostedOrderInterruptRestore))
    defer { order.close() }
    _ = HostedOrderInterruptHooks.shared.take()

    XCTAssertTrue(order.bindCurrentThread(91))
    let outer = KernelSpinLock(class: LockClass(34))
    let inner = KernelSpinLock(class: LockClass(35))
    outer.lock()
    XCTAssertEqual(HostedOrderInterruptHooks.shared.take(), [])
    inner.lock()
    XCTAssertEqual(HostedOrderInterruptHooks.shared.take(), ["mask:1", "restore:1"])
    order.withValidator { validator in
      XCTAssertTrue(validator.hasEdge(outer: 34, nested: 35))
    }
    inner.unlock()
    outer.unlock()

    outer.lock()
    inner.lock()
    XCTAssertEqual(HostedOrderInterruptHooks.shared.take(), [])
    inner.unlock()
    outer.unlock()
    XCTAssertTrue(order.unbindCurrentThread())
  }

  /// Simultaneous host threads receive distinct dense contexts even though
  /// both execute the same class nesting. Context zero is not special-cased
  /// or shared, and both stacks unwind independently.
  func testConcurrentHostThreadsReceiveIndependentContexts() throws {
    try XCTSkipUnless(LockOrderDebug.compiled)
    let order = try XCTUnwrap(
      HostedLockOrderValidator(classCount: 64, contextCount: 4, depthLimit: 4))
    defer { order.close() }

    struct BindingOutcome: Sendable {
      var context: Int?
      var depthAfterUnlock: Int?
      var unbound: Bool
    }

    let bound = DispatchSemaphore(value: 0)
    let workerHeld = DispatchSemaphore(value: 0)
    let workerRelease = DispatchSemaphore(value: 0)
    let worker = runHostedOrderAsync { () -> BindingOutcome in
      guard order.bindCurrentThread(52) else {
        return BindingOutcome(context: nil, depthAfterUnlock: nil, unbound: false)
      }
      let context = order.currentContext()
      bound.signal()
      let outer = KernelSpinLock(class: LockClass(40))
      let inner = KernelSpinLock(class: LockClass(41))
      outer.lock()
      inner.lock()
      workerHeld.signal()
      _ = workerRelease.wait(timeout: .now() + 2)
      inner.unlock()
      outer.unlock()
      let depth = order.withValidator { validator in
        context.map { validator.heldDepth(context: $0) } ?? -1
      }
      return BindingOutcome(
        context: context, depthAfterUnlock: depth,
        unbound: order.unbindCurrentThread())
    }

    XCTAssertTrue(order.bindCurrentThread(51))
    let mainContext = order.currentContext()
    XCTAssertEqual(bound.wait(timeout: .now() + 2), .success)
    XCTAssertEqual(order.boundContextCount, 2)
    XCTAssertEqual(workerHeld.wait(timeout: .now() + 2), .success)

    // Both dense contexts are live and the worker is inside its nested
    // critical section while the main thread executes the same class order in
    // independent lock instances. Main-thread participation avoids depending
    // on Dispatch creating two concurrent workers in a small test process.
    let outer = KernelSpinLock(class: LockClass(40))
    let inner = KernelSpinLock(class: LockClass(41))
    outer.lock()
    inner.lock()
    inner.unlock()
    outer.unlock()
    order.withValidator { validator in
      XCTAssertEqual(mainContext.map { validator.heldDepth(context: $0) } ?? -1, 0)
    }
    workerRelease.signal()
    XCTAssertTrue(order.unbindCurrentThread())

    guard let workerOutcome = finishHostedOrder(worker) else { return }
    XCTAssertNotNil(mainContext)
    XCTAssertNotNil(workerOutcome.context)
    XCTAssertNotEqual(mainContext, workerOutcome.context)
    XCTAssertEqual(workerOutcome.depthAfterUnlock, 0)
    XCTAssertTrue(workerOutcome.unbound)
    order.withValidator { validator in
      XCTAssertTrue(validator.hasEdge(outer: 40, nested: 41))
      XCTAssertEqual(mainContext.map { validator.heldDepth(context: $0) } ?? -1, 0)
      XCTAssertEqual(workerOutcome.context.map { validator.heldDepth(context: $0) } ?? -1, 0)
    }
    XCTAssertEqual(order.boundContextCount, 0)
  }

  /// Two live host threads cannot claim the same kernel-thread identity:
  /// exact validation requires one dense context for one execution context.
  /// After the owner unbinds, another thread may use the identity and the
  /// dense context storage can be reused.
  func testDuplicateKernelThreadBindingIsRefusedUntilUnbound() throws {
    let order = try XCTUnwrap(
      HostedLockOrderValidator(classCount: 16, contextCount: 2, depthLimit: 2))
    defer { order.close() }

    let ownerBound = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let bound = runHostedOrderAsync { () -> Bool in
      guard order.bindCurrentThread(61) else {
        ownerBound.signal()
        return false
      }
      ownerBound.signal()
      _ = release.wait(timeout: .now() + 2)
      return order.unbindCurrentThread()
    }
    XCTAssertEqual(ownerBound.wait(timeout: .now() + 2), .success)
    struct Probe: Sendable { var duplicateAccepted: Bool }
    let probe = runHostedOrderAsync { () -> Probe in
      Probe(duplicateAccepted: order.bindCurrentThread(61))
    }
    guard let probeOutcome = finishHostedOrder(probe) else {
      release.signal()
      _ = finishHostedOrder(bound)
      return
    }
    XCTAssertFalse(probeOutcome.duplicateAccepted)
    release.signal()
    XCTAssertEqual(finishHostedOrder(bound), true)

    let replacement = runHostedOrderAsync { () -> Bool in
      guard order.bindCurrentThread(61) else { return false }
      defer { _ = order.unbindCurrentThread() }
      return order.context(forKernelThread: 61) == 0
    }
    XCTAssertEqual(finishHostedOrder(replacement), true)
  }

  /// The hosted composition supplies the advanced iterative witness and
  /// longest-chain algorithms with exact storage. A pair whose reverse edge
  /// would close a cycle reconstructs the path through recorded edges without
  /// ever taking that forbidden edge in-process.
  func testWitnessAndDepthAnalysisExplainRecordedGraph() throws {
    try XCTSkipUnless(LockOrderDebug.compiled)
    let order = try XCTUnwrap(
      HostedLockOrderValidator(classCount: 32, contextCount: 2, depthLimit: 4))
    defer { order.close() }

    XCTAssertTrue(order.bindCurrentThread(70))
    order.withValidator { validator in
      XCTAssertEqual(validator.enter(context: 0, class: 10), .entered)
      XCTAssertEqual(validator.enter(context: 0, class: 11), .entered)
      XCTAssertTrue(validator.leave(context: 0, class: 10))
      XCTAssertTrue(validator.leave(context: 0, class: 11))
      XCTAssertEqual(validator.enter(context: 0, class: 11), .entered)
      XCTAssertEqual(validator.enter(context: 0, class: 12), .entered)
      XCTAssertTrue(validator.leave(context: 0, class: 11))
      XCTAssertTrue(validator.leave(context: 0, class: 12))
    }

    XCTAssertEqual(
      order.witnessCycle(held: 12, acquiring: 10),
      .witness(path: [12, 10, 11, 12]))
    guard case .acyclic(let report, let path) = order.depthAnalysis() else {
      XCTFail("recorded graph must remain acyclic")
      return
    }
    XCTAssertEqual(report.edgeCount, 2)
    XCTAssertEqual(report.chainNodes, 3)
    XCTAssertEqual(report.chainPathNodes, 3)
    XCTAssertEqual(path, [10, 11, 12])
    XCTAssertTrue(order.unbindCurrentThread())
  }

  /// Live-depth audit reports every dense context in order at a stopped
  /// checkpoint. Classed lock releases then return the exact same audit to
  /// zero rather than merely clearing the calling thread's local binding.
  func testLiveDepthAuditReportsExactHeldStacks() throws {
    try XCTSkipUnless(LockOrderDebug.compiled)
    let order = try XCTUnwrap(
      HostedLockOrderValidator(classCount: 32, contextCount: 3, depthLimit: 4))
    defer { order.close() }

    XCTAssertTrue(order.bindCurrentThread(71))
    let outer = KernelSpinLock(class: LockClass(20))
    let inner = KernelSpinLock(class: LockClass(21))
    outer.lock()
    inner.lock()

    let held = try XCTUnwrap(order.liveDepthAudit())
    XCTAssertEqual(held.report.maxDepth, 2)
    XCTAssertEqual(held.report.deepestContext, 0)
    XCTAssertEqual(held.report.totalHeld, 2)
    XCTAssertEqual(held.report.contextsAtLimit, 0)
    XCTAssertEqual(Array(held.depths.prefix(3)), [2, 0, 0])

    inner.unlock()
    outer.unlock()
    let empty = try XCTUnwrap(order.liveDepthAudit())
    XCTAssertEqual(empty.report.maxDepth, 0)
    XCTAssertEqual(empty.report.deepestContext, -1)
    XCTAssertEqual(empty.report.totalHeld, 0)
    XCTAssertEqual(Array(empty.depths.prefix(3)), [0, 0, 0])
    XCTAssertTrue(order.unbindCurrentThread())
  }

  /// The validator itself still answers nonfatal cycle evidence when entered
  /// directly. Using the validator rather than taking the reverse classed
  /// lock keeps the fatal pre-trap lock path out of the test process while
  /// proving that the hosted installation wires the exact kernel graph.
  func testDirectValidatorEntryKeepsExactCycleEvidence() throws {
    let order = try XCTUnwrap(
      HostedLockOrderValidator(classCount: 48, contextCount: 2, depthLimit: 4))
    defer { order.close() }

    XCTAssertTrue(order.bindCurrentThread(71))
    defer { XCTAssertTrue(order.unbindCurrentThread()) }
    let context = try XCTUnwrap(order.currentContext())

    order.withValidator { validator in
      XCTAssertEqual(validator.enter(context: context, class: 20), .entered)
      XCTAssertEqual(validator.enter(context: context, class: 21), .entered)
      XCTAssertEqual(
        validator.enter(context: context, class: 20),
        .cycle(held: 21, acquiring: 20))
      XCTAssertTrue(validator.hasEdge(outer: 20, nested: 21))
      XCTAssertFalse(validator.hasEdge(outer: 21, nested: 20))
      XCTAssertTrue(validator.leave(context: context, class: 20))
      XCTAssertTrue(validator.leave(context: context, class: 21))
      XCTAssertEqual(validator.heldDepth(context: context), 0)
    }
  }

  /// Closing an installation invalidates thread-local evidence tagged with
  /// its generation. A replacement cannot accidentally inherit a stale dense
  /// context on a thread that never unbound from the closed installation.
  func testCloseInvalidatesStaleThreadLocalGeneration() throws {
    try XCTSkipUnless(LockOrderDebug.compiled)
    let first = try XCTUnwrap(
      HostedLockOrderValidator(classCount: 16, contextCount: 2, depthLimit: 2))
    XCTAssertTrue(first.bindCurrentThread(81))
    XCTAssertEqual(first.currentContext(), 0)
    first.close()

    XCTAssertNil(first.currentContext())
    let second = try XCTUnwrap(
      HostedLockOrderValidator(classCount: 16, contextCount: 2, depthLimit: 2))
    defer { second.close() }
    XCTAssertTrue(second.bindCurrentThread(82))
    XCTAssertEqual(second.currentContext(), 0)

    // Unbinding the closed installation removes only its generation-tagged
    // word. It must not erase the replacement's live context on the same host
    // thread merely because both bindings use dense context zero in their own
    // matrices.
    XCTAssertTrue(first.unbindCurrentThread())
    XCTAssertEqual(second.currentContext(), 0)

    let lock = KernelSpinLock(class: LockClass(8))
    lock.lock()
    second.withValidator { validator in
      XCTAssertEqual(validator.heldDepth(context: 0), 1)
    }
    lock.unlock()
    XCTAssertTrue(second.unbindCurrentThread())
  }

  /// Only one process-wide kernel validation installation can be exact. A
  /// second hosted validator fails rather than replacing the active graph or
  /// mixing thread-local contexts between independent matrices.
  func testSecondSimultaneousInstallationIsRefused() throws {
    let first = try XCTUnwrap(
      HostedLockOrderValidator(classCount: 16, contextCount: 2, depthLimit: 2))
    defer { first.close() }
    XCTAssertNil(HostedLockOrderValidator(classCount: 16, contextCount: 2, depthLimit: 2))

    // Destroying the refused installation must neither double-release its
    // storage nor uninstall the active validator that won the singleton edge.
    XCTAssertTrue(first.bindCurrentThread(83))
    let lock = KernelSpinLock(class: LockClass(9))
    lock.lock()
    first.withValidator { validator in
      XCTAssertEqual(validator.heldDepth(context: 0), 1)
    }
    lock.unlock()
    XCTAssertTrue(first.unbindCurrentThread())
    first.close()
    let replacement = HostedLockOrderValidator(classCount: 16, contextCount: 2, depthLimit: 2)
    XCTAssertNotNil(replacement)
    replacement?.close()
  }

  /// Binding ownership ends with the host thread even when the thread does
  /// not explicitly unbind. Without the pthread destructor a reused numeric
  /// host identifier could inherit the dead execution context's dense
  /// validator context and held stack.
  func testThreadExitReleasesUnunboundZeroDepthBinding() throws {
    let order = try XCTUnwrap(
      HostedLockOrderValidator(classCount: 16, contextCount: 2, depthLimit: 2))
    defer { order.close() }

    let bound = runHostedOrderThread { order.bindCurrentThread(91) }
    XCTAssertEqual(bound, true)

    var recycled = false
    for _ in 0..<500 {
      if order.context(forKernelThread: 91) == nil, order.boundContextCount == 0 {
        recycled = true
        break
      }
      Thread.sleep(forTimeInterval: 0.001)
    }
    XCTAssertTrue(recycled)

    XCTAssertTrue(order.bindCurrentThread(91))
    XCTAssertEqual(order.context(forKernelThread: 91), 0)
    XCTAssertTrue(order.unbindCurrentThread())
  }

  /// A live binding owns the validator as execution-context state. Dropping
  /// the creator's reference cannot leave a host-thread binding pointing at
  /// destroyed validator storage; explicit unbind is what ends that ownership
  /// on a long-lived thread.
  func testLiveBindingRetainsValidatorUntilUnbind() throws {
    var order: HostedLockOrderValidator? = try XCTUnwrap(
      HostedLockOrderValidator(classCount: 16, contextCount: 2, depthLimit: 2))
    weak var weakOrder = order
    XCTAssertTrue(order?.bindCurrentThread(94) ?? false)
    order = nil

    let retained = try XCTUnwrap(weakOrder)
    XCTAssertEqual(retained.currentBoundThread(), 94)
    XCTAssertEqual(retained.boundContextCount, 1)
    XCTAssertTrue(retained.unbindCurrentThread())
    retained.close()
  }

  /// Closing an installation invalidates future validation generation evidence
  /// but does not strand the execution-context binding itself: a thread that
  /// was bound before close still has its zero-depth binding retired by the
  /// thread-exit destructor, because identity reuse remains a hazard even
  /// though the installation is no longer active.
  func testThreadExitReleasesBindingMadeBeforeClose() throws {
    let order = try XCTUnwrap(
      HostedLockOrderValidator(classCount: 16, contextCount: 2, depthLimit: 2))

    let bound = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let finished = DispatchSemaphore(value: 0)
    let bindResult = HostedOrderResultBox<Bool>()
    let thread = Thread {
      bindResult.store(order.bindCurrentThread(93))
      bound.signal()
      _ = release.wait(timeout: .now() + 2)
      finished.signal()
    }
    thread.start()
    XCTAssertEqual(bound.wait(timeout: .now() + 2), .success)
    XCTAssertEqual(bindResult.load(), true)
    XCTAssertEqual(order.boundContextCount, 1)

    order.close()
    release.signal()
    XCTAssertEqual(finished.wait(timeout: .now() + 2), .success)

    var recycled = false
    for _ in 0..<500 {
      if order.context(forKernelThread: 93) == nil, order.boundContextCount == 0 {
        recycled = true
        break
      }
      Thread.sleep(forTimeInterval: 0.001)
    }
    XCTAssertTrue(recycled)
  }

  /// Thread exit cannot erase lock ownership. If the dying context still
  /// holds a class the destructor uses the ordinary unbind rule, refuses
  /// recycling and preserves the nonzero depth as fail-closed evidence rather
  /// than making the class appear released.
  func testThreadExitDoesNotRecycleContextWithHeldClass() throws {
    let order = try XCTUnwrap(
      HostedLockOrderValidator(classCount: 16, contextCount: 2, depthLimit: 2))
    defer { order.close() }

    struct ExitOutcome: Sendable {
      var bound: Bool
      var context: Int?
      var depth: Int?
    }
    let outcome = runHostedOrderThread { () -> ExitOutcome in
      guard order.bindCurrentThread(92) else {
        return ExitOutcome(bound: false, context: nil, depth: nil)
      }
      let context = order.currentContext()
      let depth = order.withValidator { validator -> Int? in
        guard let context else { return nil }
        guard validator.enter(context: context, class: 5) == .entered else { return nil }
        return validator.heldDepth(context: context)
      }
      return ExitOutcome(bound: true, context: context, depth: depth)
    }
    XCTAssertEqual(outcome?.bound, true)
    XCTAssertEqual(outcome?.depth, 1)

    // Give the pthread teardown edge ample opportunity to run. Regardless of
    // when it runs, the ordinary nonzero-depth refusal must preserve this
    // identity and context; recycling them would erase live lock ownership.
    Thread.sleep(forTimeInterval: 0.02)
    XCTAssertNotNil(order.context(forKernelThread: 92))
    XCTAssertEqual(order.boundContextCount, 1)
    if let context = outcome?.context {
      order.withValidator { validator in
        XCTAssertEqual(validator.heldDepth(context: context), 1)
      }
    }
  }
}
