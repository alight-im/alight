// Shell execution boundary for whole-batch hot-plug reconciliation
// (DeviceKit.md section 8.7). The decision machine remains pure; this adapter
// is the exact point at which its calls and lifecycle effects reach shell
// capabilities.

import TarwinDevice

/// The shell capabilities used by one hot-plug reconciliation. Every method
/// is an invocation boundary, never completion evidence: a driver answers a
/// prepare or stop asynchronously with the exact `HardwareRemovalBatchCall`
/// it was given, while probe/start/power/process effects complete through
/// the manager runtime's ordinary events. Implementations are serialized
/// with the executor and must not call back into it synchronously.
public protocol DeviceKitHotplugShellCapabilities: Sendable {
  /// Invoke `prepareForRemoval` on the exact driver binding named by the
  /// call. Transport loss may be retried only through the executor, which
  /// mints a fresh generation.
  func invokePrepareForRemoval(_ call: HardwareRemovalBatchCall)
  /// Invoke `stop(.removed)` on the exact driver binding named by the call.
  func invokeStopRemoved(_ call: HardwareRemovalBatchCall)

  /// Launch the candidate and ask it to probe the node.
  func probe(node: UInt64, package: String, driver: String)
  /// Grant the slot and start the probed driver.
  func start(node: UInt64, restartOrdinal: UInt32)
  /// Ask the running driver to suspend toward `target`.
  func suspendDriver(node: UInt64, target: NodePowerState)
  /// Ask the suspended driver to resume.
  func resumeDriver(node: UInt64)
  /// Stop the driver's process orderly.
  func stopDriver(node: UInt64)
  /// Kill the exact failed driver process instance.
  func killDriver(node: UInt64)
  /// Diagnostic hook for the supervisor's backoff decision. The executable
  /// timer is only `armRestartTimer`; this hook must not arm another one.
  func restartScheduled(node: UInt64, afterMilliseconds: UInt64)
  /// Report family endpoints unavailable for the node.
  func markUnavailable(node: UInt64)
  /// Emit the mandatory unmatched-driver report for the node.
  func reportUnmatched(node: UInt64)

  /// Send one exact bootstrap-channel health ping.
  func sendPing(process: DriverProcessKey, generation: UInt64)
  /// Arm the shell's timer source for this exact replacement generation.
  func armRestartTimer(_ timer: ManagerRestartTimer)
}

/// Executes one serialized hot-plug transaction against shell capabilities.
///
/// `DeviceKitHotplugReconciliation` proves the ordering — removal commitment
/// before driver calls, the batch-wide removal barrier before registry
/// mutation, and policy installation before addition matching — but it does
/// not invoke a driver, process, channel or timer. This adapter supplies that
/// invocation half without making the decision machine transport-aware. The
/// returned `DeviceKitHotplugStart`, `DeviceKitHotplugCompletion` and
/// publication values are evidence for bookkeeping and diagnostics only:
/// their calls and lifecycle effects have already been executed and must not
/// be executed a second time by the caller.
///
/// The executor is not thread-safe. Serialize it with the manager runtime,
/// driver-update center, registry, mirror and capability implementations.
public struct DeviceKitHotplugShellExecutor<C: DeviceKitHotplugShellCapabilities> {
  public private(set) var transaction: DeviceKitHotplugReconciliation
  public let capabilities: C

  /// Nil exactly when the reconciliation itself rejects overlapping removal
  /// plans. No capability is invoked in that case.
  public init?(plan: HardwareReconciliationPlan, capabilities: C) {
    guard let transaction = DeviceKitHotplugReconciliation(plan: plan) else { return nil }
    self.transaction = transaction
    self.capabilities = capabilities
  }

  public var finished: Bool { transaction.finished }
  public var outstandingCalls: [HardwareRemovalBatchCall] { transaction.outstandingCalls }
  public var failures: [HardwareRemovalBatchFailure] { transaction.failures }

  private func invoke(_ call: HardwareRemovalBatchCall) {
    switch call.step {
    case .prepareForRemoval:
      capabilities.invokePrepareForRemoval(call)
    case .stopRemoved:
      capabilities.invokeStopRemoved(call)
    }
  }

  private func execute(_ action: SupervisorAction, node: UInt64) {
    switch action {
    case .probe(let package, let driver):
      capabilities.probe(node: node, package: package, driver: driver)
    case .start(let restartOrdinal):
      capabilities.start(node: node, restartOrdinal: restartOrdinal)
    case .suspendDriver(let target):
      capabilities.suspendDriver(node: node, target: target)
    case .resumeDriver:
      capabilities.resumeDriver(node: node)
    case .stopDriver:
      capabilities.stopDriver(node: node)
    case .killDriver:
      capabilities.killDriver(node: node)
    case .scheduleRestart(let afterMilliseconds):
      capabilities.restartScheduled(node: node, afterMilliseconds: afterMilliseconds)
    case .markUnavailable:
      capabilities.markUnavailable(node: node)
    case .reportUnmatched:
      capabilities.reportUnmatched(node: node)
    }
  }

  /// Execute the lifecycle half of one manager decision. `ManagerDecision`
  /// stores node actions, pings and restart timers in separate arrays, so no
  /// ordering is invented between kinds; each kind is executed in its exact
  /// array order. Restart backoff actions remain diagnostic hooks while the
  /// exact generationed timer rows are the timer source's authority.
  public func execute(_ decision: ManagerDecision) {
    for action in decision.nodeActions { execute(action.action, node: action.node) }
    for ping in decision.pings {
      capabilities.sendPing(process: ping.process, generation: ping.generation)
    }
    for timer in decision.restartTimers { capabilities.armRestartTimer(timer) }
  }

  /// Start the transaction and invoke every initial independent removal
  /// call. If the removal barrier is already empty, the immediate
  /// publication's lifecycle effects are executed in the same serialized
  /// call after those invocations.
  @discardableResult
  public mutating func start(
    runtime: inout DeviceKitManagerRuntime,
    updates: inout DeviceKitDriverUpdateCenter,
    mirror: inout DeviceRootInventoryMirror,
    registry: inout DeviceKitRegistry,
    discovery input: DeviceKitHotplugDiscoveryInput,
    at now: UInt64
  ) -> DeviceKitHotplugStart {
    let outcome = transaction.start(
      runtime: &runtime, updates: &updates, mirror: &mirror, registry: &registry,
      discovery: input, at: now)
    for call in outcome.calls { invoke(call) }
    execute(outcome.lifecycle)
    return outcome
  }

  /// Retry one exact outstanding call whose transport was lost before any
  /// answer could have been generated. The fresh generation is invoked here;
  /// the answer evidence is returned for shell bookkeeping. Nil means the
  /// call was stale, unknown or already answered and nothing was invoked.
  @discardableResult
  public mutating func retry(_ call: HardwareRemovalBatchCall) -> HardwareRemovalBatchCall? {
    guard let retry = transaction.retry(call) else { return nil }
    invoke(retry)
    return retry
  }

  /// Feed one exact asynchronous driver answer back into the transaction.
  /// When the answer issues the next serialized call of its subtree, that
  /// call is invoked before this method returns. When it is the batch-wide
  /// barrier, removal retirement and addition lifecycle effects are executed
  /// in the reconciliation's merged causal order.
  @discardableResult
  public mutating func complete(
    _ call: HardwareRemovalBatchCall, result: Result<Void, DriverError>,
    runtime: inout DeviceKitManagerRuntime,
    updates: inout DeviceKitDriverUpdateCenter,
    mirror: inout DeviceRootInventoryMirror,
    registry: inout DeviceKitRegistry,
    discovery input: DeviceKitHotplugDiscoveryInput,
    at now: UInt64
  ) -> DeviceKitHotplugCompletion {
    let outcome = transaction.complete(
      call, result: result, runtime: &runtime, updates: &updates, mirror: &mirror,
      registry: &registry, discovery: input, at: now)
    if case .issued(let next) = outcome.batch { invoke(next) }
    execute(outcome.lifecycle)
    return outcome
  }

  /// Retry publication after the shell repaired the external condition that
  /// made an earlier attempt partial. Calling before the removal barrier is
  /// inert in the transaction and therefore invokes nothing here either.
  @discardableResult
  public mutating func publish(
    mirror: inout DeviceRootInventoryMirror,
    registry: inout DeviceKitRegistry,
    runtime: inout DeviceKitManagerRuntime,
    updates: inout DeviceKitDriverUpdateCenter,
    discovery input: DeviceKitHotplugDiscoveryInput,
    at now: UInt64
  ) -> DeviceKitHotplugPublication {
    let publication = transaction.publish(
      mirror: &mirror, registry: &registry, runtime: &runtime, updates: &updates,
      discovery: input, at: now)
    execute(publication.lifecycle)
    return publication
  }
}
