// Removal and hot-unplug sequencing (DeviceKit.md section 8.7). Pure
// sequencing logic: the manager shell performs driver calls, kernel removal
// completion and registry mutation in the order this script prescribes.

/// One driver-lifecycle operation in provider-plane removal order.
public enum RemovalStep: Equatable, Sendable {
  /// Orderly removal only: ask the driver to quiesce and release its client
  /// sessions before the device disappears.
  case prepareForRemoval(node: UInt64)
  /// Stop the driver with `StopReason.removed`. Surprise removal reaches this
  /// step directly; orderly removal reaches it after every prepare phase.
  case stopRemoved(node: UInt64)

  /// The registry node whose exact driver binding receives this operation.
  public var node: UInt64 {
    switch self {
    case .prepareForRemoval(let node), .stopRemoved(let node): return node
    }
  }
}

extension DeviceKitRegistry {
  /// Section 8.7 removal order. The provider plane is always leaf-to-root.
  /// Orderly removal is two phases — every `prepareForRemoval` leaf-to-root,
  /// then every `stop(.Removed)` in the same order — so no provider is
  /// prepared while its children still depend on it, and no child is left
  /// running after its provider has stopped. Surprise removal skips
  /// `prepareForRemoval` entirely; the kernel independently completes
  /// outstanding requests with `DeviceRemoved` before the manager executes
  /// these stops (DV-020).
  public func removalScript(root: UInt64, ordering: RemovalOrdering) -> [RemovalStep] {
    let order = removalOrder(root: root)
    guard !order.isEmpty else { return [] }
    switch ordering {
    case .orderly:
      return order.map { .prepareForRemoval(node: $0) }
        + order.map { .stopRemoved(node: $0) }
    case .surprise:
      return order.map { .stopRemoved(node: $0) }
    }
  }
}


/// One exact asynchronous driver call issued by removal execution. The
/// generation distinguishes a retried transport attempt from every earlier
/// answer for the same step; it is never caller-chosen.
public struct RemovalDriverCall: Equatable, Sendable {
  public let generation: UInt64
  public let step: RemovalStep

  public init(generation: UInt64, step: RemovalStep) {
    self.generation = generation
    self.step = step
  }

  public var node: UInt64 { step.node }
}

/// A driver answer that did not complete its removal step. Removal has no
/// cancel or unprepare operation in section 8.7, so neither a preparation
/// failure nor a stop failure vetoes the hardware removal: the exact node,
/// operation and bounded error are recorded and the script proceeds rather
/// than leaving part of the provider plane quiesced or served forever. The
/// shell uses these records for diagnostics and its process-death policy.
public struct HardwareRemovalFailure: Equatable, Sendable {
  public let step: RemovalStep
  public let error: DriverError

  public init(step: RemovalStep, error: DriverError) {
    self.step = step
    self.error = error
  }
}

public enum RemovalCompletionRejection: Equatable, Sendable {
  /// An answer to an older transport attempt of the current step.
  case staleCall
  /// An answer for no outstanding call of this execution.
  case unknownCall
}

public enum RemovalAdvance: Equatable, Sendable {
  case rejected(RemovalCompletionRejection)
  case issued(RemovalDriverCall)
  case finished
}

/// Serialized execution of one `HardwareRemovalPlan`. The plan already has
/// section 8.7's two-phase leaf-to-root order; this value makes its
/// asynchronous ownership exact. At most one driver call is outstanding,
/// each transport retry receives a fresh generation, only the exact current
/// generation may complete a step, and an empty or completed script never
/// mints more work. Executions of independent subtrees may run concurrently;
/// nodes inside one subtree may not.
public struct HardwareRemovalExecution: Equatable, Sendable {
  public let root: UInt64
  public let ordering: RemovalOrdering
  private var steps: [RemovalStep]
  private var nextIndex = 0
  private var nextGeneration: UInt64 = 0
  public private(set) var current: RemovalDriverCall?
  public private(set) var completedCount = 0
  public private(set) var failures: [HardwareRemovalFailure] = []

  public init(plan: HardwareRemovalPlan) {
    root = plan.root
    ordering = plan.ordering
    steps = plan.script
  }

  public var finished: Bool {
    current == nil && nextIndex == steps.count
  }

  private static func bounded(_ text: String) -> String {
    text.count > 256 ? String(text.prefix(256)) : text
  }

  private static func bounded(_ error: DriverError) -> DriverError {
    switch error {
    case .deviceNotResponding, .deviceRemoved, .outOfMemory: return error
    case .firmwareMissing(let text): return .firmwareMissing(bounded(text))
    case .firmwareRejected(let text): return .firmwareRejected(bounded(text))
    case .unsupported(let text): return .unsupported(bounded(text))
    case .invalidRequest(let text): return .invalidRequest(bounded(text))
    case .hardware(let code, let text): return .hardware(code, bounded(text))
    }
  }

  private mutating func issue() -> RemovalDriverCall? {
    guard current == nil, nextIndex < steps.count else { return nil }
    nextGeneration &+= 1
    if nextGeneration == 0 { nextGeneration = 1 }
    let call = RemovalDriverCall(generation: nextGeneration, step: steps[nextIndex])
    nextIndex += 1
    current = call
    return call
  }

  /// Start the script, or answer the call already outstanding. Idempotent:
  /// the shell can call it after a crash of its own bookkeeping without
  /// issuing a second overlapping driver operation.
  public mutating func start() -> RemovalDriverCall? {
    current ?? issue()
  }

  /// Retry the current step after the transport lost the call before any
  /// answer could have been generated. The fresh generation makes a late
  /// answer to the lost attempt stale instead of ambiguous. A driver-visible
  /// `Result` is not a transport loss and is completed normally.
  public mutating func retryCurrent() -> RemovalDriverCall? {
    guard let outstanding = current else { return nil }
    nextGeneration &+= 1
    if nextGeneration == 0 { nextGeneration = 1 }
    let retry = RemovalDriverCall(generation: nextGeneration, step: outstanding.step)
    current = retry
    return retry
  }

  /// Complete the exact outstanding call. Successful and failed driver
  /// answers both end that step: failure is owned in `failures`, never
  /// silently retried as a different logical operation, and never blocks
  /// the mandatory removal order. A stale or foreign answer changes nothing.
  public mutating func complete(
    _ call: RemovalDriverCall, result: Result<Void, DriverError>
  ) -> RemovalAdvance {
    guard let outstanding = current else { return .rejected(.unknownCall) }
    guard call == outstanding else {
      if call.step == outstanding.step, call.generation < outstanding.generation {
        return .rejected(.staleCall)
      }
      return .rejected(.unknownCall)
    }
    if case .failure(let error) = result {
      failures.append(HardwareRemovalFailure(step: call.step, error: Self.bounded(error)))
    }
    completedCount += 1
    current = nil
    guard let next = issue() else { return .finished }
    return .issued(next)
  }
}

/// One exact asynchronous driver call issued by a removal batch. Unlike the
/// per-subtree token, its generation is unique across every independent
/// subtree in the batch, so the shell never has to namespace answers itself.
public struct HardwareRemovalBatchCall: Equatable, Sendable {
  public let generation: UInt64
  /// Highest provider-plane root of the independent subtree being removed.
  public let root: UInt64
  public let step: RemovalStep

  public init(generation: UInt64, root: UInt64, step: RemovalStep) {
    self.generation = generation
    self.root = root
    self.step = step
  }

  public var node: UInt64 { step.node }
}

/// A driver-visible removal failure attributed to its independent subtree.
/// Batch order is answer order: concurrent preparations and stops of
/// independent trees complete in the order their drivers answer, while order
/// inside each tree remains the section 8.7 script's.
public struct HardwareRemovalBatchFailure: Equatable, Sendable {
  public let root: UInt64
  public let step: RemovalStep
  public let error: DriverError

  public init(root: UInt64, step: RemovalStep, error: DriverError) {
    self.root = root
    self.step = step
    self.error = error
  }
}

public enum HardwareRemovalBatchAdvance: Equatable, Sendable {
  case rejected(RemovalCompletionRejection)
  /// The completed subtree had another serialized step to issue.
  case issued(HardwareRemovalBatchCall)
  /// One independent subtree finished while at least one other remains live.
  case subtreeFinished(root: UInt64)
  /// Every removal script in the batch finished. Only now may the shell apply
  /// the reconciliation plan's registry mutation and additions.
  case finished
}

/// Concurrent exact execution of the independent removals of one
/// reconciliation batch. Every subtree keeps `HardwareRemovalExecution`'s
/// one-call serialization, while different provider-plane trees proceed
/// together because no section 8.7 edge orders them. The batch mints one
/// nonzero generation space, routes completions through dictionaries rather
/// than rescanning the batch, and counts unfinished subtrees so completing
/// one does not inspect unrelated removal work.
public struct HardwareRemovalBatchExecution: Equatable, Sendable {
  public private(set) var executions: [HardwareRemovalExecution]
  private var started = false
  private var unfinishedCount: Int
  private var nextGeneration: UInt64 = 0
  private var indexOfGeneration: [UInt64: Int] = [:]
  private var outstandingByIndex: [Int: HardwareRemovalBatchCall] = [:]
  private var indexOfRoot: [UInt64: Int] = [:]
  public private(set) var completedCount = 0
  public private(set) var failures: [HardwareRemovalBatchFailure] = []

  /// Nil when the same root or node appears twice. Independent removals
  /// must be independent; accepting overlap could serialize the same driver
  /// call differently depending on answer order.
  public init?(removals: [HardwareRemovalPlan]) {
    var executions: [HardwareRemovalExecution] = []
    var roots: Set<UInt64> = []
    var nodes: Set<UInt64> = []
    for plan in removals {
      guard roots.insert(plan.root).inserted else { return nil }
      var localNodes: Set<UInt64> = []
      for step in plan.script { localNodes.insert(step.node) }
      guard nodes.isDisjoint(with: localNodes) else { return nil }
      nodes.formUnion(localNodes)
      executions.append(HardwareRemovalExecution(plan: plan))
    }
    self.executions = executions
    unfinishedCount = executions.reduce(0) { $0 + ($1.finished ? 0 : 1) }
  }

  /// All scripts have completed. The shell's barrier for registry mutation
  /// is exact even when a plan contains only empty scripts.
  public var finished: Bool { unfinishedCount == 0 }

  /// Live calls in the deterministic order their plans were supplied.
  public var outstandingCalls: [HardwareRemovalBatchCall] {
    executions.indices.compactMap { outstandingByIndex[$0] }
  }

  private mutating func mint(
    for index: Int, step: RemovalStep
  ) -> HardwareRemovalBatchCall {
    nextGeneration &+= 1
    if nextGeneration == 0 { nextGeneration = 1 }
    let call = HardwareRemovalBatchCall(
      generation: nextGeneration, root: executions[index].root, step: step)
    indexOfGeneration[nextGeneration] = index
    outstandingByIndex[index] = call
    indexOfRoot[call.root] = index
    return call
  }

  /// Start every independent subtree, or answer the calls already
  /// outstanding. The first call issues at most one driver operation per
  /// subtree in plan order; later calls are an inventory, never duplicated
  /// work. Empty scripts mint nothing and are already finished.
  @discardableResult
  public mutating func start() -> [HardwareRemovalBatchCall] {
    if !started {
      started = true
      for index in executions.indices where !executions[index].finished {
        if let inner = executions[index].start() {
          _ = mint(for: index, step: inner.step)
        }
      }
    }
    return outstandingCalls
  }

  /// Retry one exact outstanding call whose transport was lost before any
  /// answer could have been generated. The fresh batch generation makes the
  /// lost answer stale across the whole batch, not merely inside its subtree.
  public mutating func retry(_ call: HardwareRemovalBatchCall) -> HardwareRemovalBatchCall? {
    guard let index = indexOfGeneration[call.generation],
      outstandingByIndex[index] == call,
      executions[index].retryCurrent() != nil
    else { return nil }
    indexOfGeneration[call.generation] = nil
    return mint(for: index, step: call.step)
  }

  /// Complete the exact outstanding batch call. A driver-visible failure is
  /// recorded with its root and never vetoes the removal, exactly as in the
  /// per-subtree machine. A stale or foreign answer is inert. When one
  /// subtree finishes early its independent peers remain live; `.finished`
  /// is reserved for the batch-wide barrier after which the shell may mutate
  /// the registry and publish additions.
  public mutating func complete(
    _ call: HardwareRemovalBatchCall, result: Result<Void, DriverError>
  ) -> HardwareRemovalBatchAdvance {
    guard let index = indexOfGeneration[call.generation],
      let outstanding = outstandingByIndex[index], outstanding == call
    else {
      if let index = indexOfRoot[call.root], let live = outstandingByIndex[index],
        live.step == call.step, call.generation < live.generation
      {
        return .rejected(.staleCall)
      }
      return .rejected(.unknownCall)
    }
    guard let inner = executions[index].current else { return .rejected(.unknownCall) }
    let advance = executions[index].complete(inner, result: result)
    if case .rejected = advance { return .rejected(.unknownCall) }

    indexOfGeneration[call.generation] = nil
    outstandingByIndex[index] = nil
    completedCount += 1
    if case .failure = result, let failure = executions[index].failures.last {
      failures.append(
        HardwareRemovalBatchFailure(
          root: executions[index].root, step: failure.step, error: failure.error))
    }

    switch advance {
    case .issued(let next):
      return .issued(mint(for: index, step: next.step))
    case .finished:
      unfinishedCount -= 1
      if unfinishedCount == 0 { return .finished }
      return .subtreeFinished(root: executions[index].root)
    case .rejected:
      return .rejected(.unknownCall)
    }
  }
}

/// The result of completing one removal driver call through
/// `DeviceKitHardwareRemovalCoordinator`. `lifecycle` is empty until the
/// batch-wide barrier; at the barrier it is exactly the merged result of
/// retiring every removed node from manager supervision, in deterministic
/// leaf-to-root plan order.
public struct DeviceKitRemovalCompletion: Equatable, Sendable {
  public let batch: HardwareRemovalBatchAdvance
  public let lifecycle: ManagerDecision

  public init(batch: HardwareRemovalBatchAdvance, lifecycle: ManagerDecision) {
    self.batch = batch
    self.lifecycle = lifecycle
  }
}

/// Composition of one reconciliation plan's removal batch with the manager
/// lifecycle runtime (DV-165). The coordinator closes the asynchronous
/// hot-unplug race that neither piece can close alone: before the first
/// prepare or stop driver call is issued, every scripted node is committed
/// to removal in the runtime, so an in-flight probe/start/power answer, a
/// restart timer, a crash or a hang cannot bind or relaunch a driver for a
/// device that is leaving. Only after every independent subtree reaches the
/// batch barrier does the coordinator retire the nodes from supervision,
/// exactly once, in the same leaf-to-root order the plan scripted.
///
/// The shell still transports every `HardwareRemovalBatchCall`, executes the
/// returned supervisor actions, applies the reconciliation plan's registry
/// mutation and additions through `DeviceRootInventoryMirror.apply`, and
/// drains log records. A driver-visible prepare or stop failure does not
/// veto removal; `HardwareRemovalBatchExecution` owns that record.
public struct DeviceKitHardwareRemovalCoordinator: Equatable, Sendable {
  public private(set) var batch: HardwareRemovalBatchExecution
  /// Unique scripted nodes in first-use order. For an orderly script that is
  /// the prepare phase's leaf-to-root order; for surprise removal it is the
  /// stop order. Independent trees keep the plan's deterministic order.
  private let nodes: [UInt64]
  private var lifecycleFinished = false

  /// Nil when the plans overlap and therefore cannot be one exact concurrent
  /// batch. An empty removal set is representable and finishes immediately.
  public init?(plan: HardwareReconciliationPlan) {
    guard let batch = HardwareRemovalBatchExecution(removals: plan.removals) else { return nil }
    var seen: Set<UInt64> = []
    var nodes: [UInt64] = []
    for removal in plan.removals {
      for step in removal.script where seen.insert(step.node).inserted {
        nodes.append(step.node)
      }
    }
    self.batch = batch
    self.nodes = nodes
  }

  public var finished: Bool { batch.finished }
  public var outstandingCalls: [HardwareRemovalBatchCall] { batch.outstandingCalls }
  public var failures: [HardwareRemovalBatchFailure] { batch.failures }

  /// Commit every scripted node to removal, then issue the first serialized
  /// call of each independent subtree. Calling this again is an inventory of
  /// the same outstanding calls, never duplicated work; the runtime and
  /// driver-update commitments are idempotent as well. The update center is
  /// retired in the same serialized commitment so no idle timer or update
  /// replacement can outlive the first removal invocation.
  @discardableResult
  public mutating func start(
    runtime: inout DeviceKitManagerRuntime,
    updates: inout DeviceKitDriverUpdateCenter
  ) -> [HardwareRemovalBatchCall] {
    for node in nodes {
      runtime.nodeRemovalBegan(node)
      updates.nodeRemovalBegan(node)
    }
    return batch.start()
  }

  /// Retry one exact outstanding call whose transport was lost before any
  /// answer could have been generated.
  public mutating func retry(_ call: HardwareRemovalBatchCall) -> HardwareRemovalBatchCall? {
    batch.retry(call)
  }

  /// Complete one exact outstanding driver call. When this reaches the
  /// batch-wide barrier, the same serialized event also retires every removed
  /// node from the lifecycle runtime and returns the merged process-stop
  /// effects. A stale or foreign answer changes neither side.
  public mutating func complete(
    _ call: HardwareRemovalBatchCall, result: Result<Void, DriverError>,
    runtime: inout DeviceKitManagerRuntime,
    updates: inout DeviceKitDriverUpdateCenter, at now: UInt64
  ) -> DeviceKitRemovalCompletion {
    let advance = batch.complete(call, result: result)
    var lifecycle = ManagerDecision()
    if case .finished = advance {
      lifecycle = finishLifecycle(runtime: &runtime, updates: &updates, at: now)
    }
    return DeviceKitRemovalCompletion(batch: advance, lifecycle: lifecycle)
  }

  /// Retire the plan's nodes from supervision and terminal driver-update
  /// ownership after the batch barrier. This is idempotent and separate so an
  /// already-finished empty batch can be finalized through the same path;
  /// normal execution reaches it from `complete` exactly once.
  @discardableResult
  public mutating func finishLifecycle(
    runtime: inout DeviceKitManagerRuntime,
    updates: inout DeviceKitDriverUpdateCenter, at now: UInt64
  ) -> ManagerDecision {
    guard batch.finished, !lifecycleFinished else { return .empty }
    lifecycleFinished = true
    var merged = ManagerDecision()
    for node in nodes {
      let decision = runtime.nodeRemoved(node, at: now)
      updates.nodeRemoved(node)
      merged.nodeActions.append(contentsOf: decision.nodeActions)
      merged.pings.append(contentsOf: decision.pings)
      merged.restartTimers.append(contentsOf: decision.restartTimers)
    }
    return merged
  }
}
