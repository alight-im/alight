import TarwinDevice
import TarwinDeviceKit

/// The shell capabilities a DeviceKit manager uses to carry out restart
/// decisions. Methods are invocation boundaries, not completion evidence:
/// process termination, containment, memory zeroing and driver launch all
/// report their later outcomes back through `DriverRestartShellExecutor`.
/// Implementations are normally reference capabilities behind the manager's
/// serialization; they must not call the executor synchronously from inside
/// one of these methods.
public protocol RestartShellCapabilities: Sendable {
  /// Tell the kernel why the live lease is failing, so kernel containment
  /// uses the exact terminated/hung/DMA-fault cause.
  func declareKernelFailure(group: UInt64, lease: GroupLease, failure: DriverFailure)
  /// Order termination of the process that owns `lease`. Completion arrives
  /// as the ordinary process-end event, never as this method's return.
  func terminateProcess(_ lease: GroupLease)
  /// Withdraw the slot lease immediately after an isolation fault.
  func withdrawLease(_ lease: GroupLease)
  /// Invoke the kernel's idempotent containment of one exact lease epoch.
  /// Acceptance or uncertainty of the invocation is later delivered with the
  /// token; device completion is the separate group/epoch outcome.
  func invokeContainment(
    token: RestartContainmentToken, lease: GroupLease, cause: DriverRestartTrigger)
  /// Diagnostic hook for the center's replacement-backoff decision. The live
  /// timer itself is owned only by `armReplacementTimer` and
  /// `disarmReplacementTimer`; this hook must not arm another one.
  func replacementScheduled(node: UInt64, afterMilliseconds: UInt64)
  /// No replacement will come for `group`; complete kept kernel operations as
  /// unavailable.
  func abandonKernelRestart(group: UInt64)
  /// Persist the manager-visible failed state of one node and group.
  func markFailed(node: UInt64, group: UInt64)
  /// Complete the group's retained operations with `DeviceRemoved`.
  func completeOperationsDeviceRemoved(group: UInt64)
  /// Publish one successful service restoration and its budget evidence.
  func serviceRestored(_ completion: DriverRestartCompletion)
  /// Begin the exact idempotent restart-state erasure named by `token`.
  func zeroRestartState(token: RestartZeroingToken, memory: MemoryObjectHandle)
  /// Begin launching and starting one replacement driver. Lease creation,
  /// launch failure and start completion are separate later events.
  func startReplacement(_ request: RestartReplacementRequest)
  /// Arm the process/timer source for exactly this token. A newer timer for
  /// the same node retires every older token even if the old source cannot be
  /// cancelled synchronously.
  func armReplacementTimer(_ timer: DriverRestartTimer)
  /// Disarm the live replacement timer of `node` when one exists.
  func disarmReplacementTimer(node: UInt64)
}

/// Executes the serialized shell runtime against concrete manager
/// capabilities.
///
/// `DriverRestartShellRuntime` deliberately remains a pure decision machine:
/// it orders containment, zeroing, replacement starts, backoff timers and
/// terminal removal, but it does not know process control, launcher, memory
/// or kernel invocation transports. This executor is the missing invocation
/// half of the same boundary. Every input event first enters the runtime;
/// only the resulting batch is executed. Asynchronous answers re-enter the
/// runtime here, so a capability implementation never has to interpret raw
/// restart effects, pair zeroing with a replacement or decide which timer
/// token is live.
///
/// The executor itself is not thread-safe. Serialize it behind the manager's
/// restart actor or lock together with the capability implementations.
public struct DriverRestartShellExecutor<C: RestartShellCapabilities> {
  public private(set) var runtime: DriverRestartShellRuntime
  public let capabilities: C

  public init(
    runtime: DriverRestartShellRuntime = DriverRestartShellRuntime(),
    capabilities: C
  ) {
    self.runtime = runtime
    self.capabilities = capabilities
  }

  private func execute(_ effect: DriverRestartEffect) {
    switch effect {
    case .declareKernelFailure(let group, let lease, let failure):
      capabilities.declareKernelFailure(group: group, lease: lease, failure: failure)
    case .terminateProcess(let lease):
      capabilities.terminateProcess(lease)
    case .withdrawLease(let lease):
      capabilities.withdrawLease(lease)
    case .containDevice:
      // The sequencer turns this declarative effect into an exact tokened
      // `.invokeContainment` step. Seeing the raw effect here would mean the
      // batch was malformed; it is deliberately not a second invocation.
      break
    case .scheduleReplacement(let node, let afterMilliseconds):
      capabilities.replacementScheduled(node: node, afterMilliseconds: afterMilliseconds)
    case .zeroRestartState:
      // Raw zeroing is meaningless without the node binding the sequencer
      // adds to its tokened step, so only that step invokes the capability.
      break
    case .startReplacement(let request):
      capabilities.startReplacement(request)
    case .abandonKernelRestart(let group):
      capabilities.abandonKernelRestart(group: group)
    case .markFailed(let node, let group):
      capabilities.markFailed(node: node, group: group)
    case .completeOperationsDeviceRemoved(let group):
      capabilities.completeOperationsDeviceRemoved(group: group)
    case .serviceRestored(let completion):
      capabilities.serviceRestored(completion)
    }
  }

  /// Execute one shell batch. Timer cancellation is issued before any new
  /// arm for the same batch because timer replacement is generation-based:
  /// an older token must never remain live enough to be confused with the
  /// newer one. Step order is otherwise exactly the runtime's causal order.
  public func execute(_ batch: DriverRestartShellBatch) {
    for node in batch.timerUpdate.cancelledNodes {
      capabilities.disarmReplacementTimer(node: node)
    }

    // Indexing by node keeps batch execution linear even for the fan-out of
    // many nodes in one serialized manager event. The timer queue already
    // guarantees at most one live replacement timer per node.
    var unarmed: [UInt64: DriverRestartTimer] = [:]
    unarmed.reserveCapacity(batch.timerUpdate.scheduled.count)
    for timer in batch.timerUpdate.scheduled { unarmed[timer.node] = timer }

    for step in batch.steps {
      switch step {
      case .immediate(let effect):
        if case .scheduleReplacement(let node, _) = effect,
          let timer = unarmed.removeValue(forKey: node)
        { capabilities.armReplacementTimer(timer) }
        execute(effect)
      case .invokeContainment(let token, let lease, let cause):
        capabilities.invokeContainment(token: token, lease: lease, cause: cause)
      case .zeroRestartState(let token, let memory):
        capabilities.zeroRestartState(token: token, memory: memory)
      case .startReplacement(let request):
        capabilities.startReplacement(request)
      }
    }

    // A correct runtime names every scheduled timer in a schedule step. If a
    // malformed hand-constructed batch does not, still arm the exact token:
    // dropping it silently would lose a mandatory replacement while arming it
    // cannot create authority the runtime did not already mint.
    for timer in unarmed.values { capabilities.armReplacementTimer(timer) }
  }

  private mutating func perform(_ batch: DriverRestartShellBatch) {
    execute(batch)
  }

  public mutating func addDevice(
    node: UInt64, group: UInt64
  ) -> Result<IsolationAddition, IsolationLeaseRejection> {
    runtime.addDevice(node: node, group: group)
  }

  public mutating func bindDriver(
    node: UInt64, process: UInt64, epoch: UInt64,
    driverVersion: DriverVersionIdentity,
    restartState: RestartStateHandoffController,
    budgetKind: DeviceRestartBudget
  ) -> Result<GroupLease, DriverRestartCenterRejection> {
    runtime.bindDriver(
      node: node, process: process, epoch: epoch, driverVersion: driverVersion,
      restartState: restartState, budgetKind: budgetKind)
  }

  public mutating func processTerminated(process: UInt64, at now: UInt64) {
    perform(runtime.processTerminated(process: process, at: now))
  }

  public mutating func watchdogHung(process: UInt64, at now: UInt64) {
    perform(runtime.watchdogHung(process: process, at: now))
  }

  public mutating func processTerminationConfirmed(lease: GroupLease, at now: UInt64) {
    perform(runtime.processTerminationConfirmed(lease: lease, at: now))
  }

  public mutating func dmaFaultObserved(group: UInt64, at now: UInt64) {
    perform(runtime.dmaFaultObserved(group: group, at: now))
  }

  /// Deliver the kernel's exact containment outcome for one epoch.
  public mutating func containmentFinished(group: UInt64, epoch: UInt64, at now: UInt64) {
    perform(runtime.containmentFinished(group: group, epoch: epoch, at: now))
  }

  public mutating func containmentFailed(group: UInt64, epoch: UInt64, at now: UInt64) {
    perform(runtime.containmentFailed(group: group, epoch: epoch, at: now))
  }

  /// Deliver whether one exact containment invocation was accepted by the
  /// kernel. Rejection means only uncertain invocation transport, never
  /// device completion.
  public mutating func containmentInvocationFinished(
    _ token: RestartContainmentToken, accepted: Bool
  ) {
    perform(runtime.containmentInvocationFinished(token, accepted: accepted))
  }

  /// Deliver the exact restart-state zeroing completion. `false` is an
  /// uncertain idempotent attempt and produces one retokened retry.
  public mutating func zeroingFinished(_ token: RestartZeroingToken, zeroed: Bool) {
    perform(runtime.zeroingFinished(token, zeroed: zeroed))
  }

  public mutating func timerDelivered(_ timer: DriverRestartTimer, at now: UInt64) {
    perform(runtime.timerDelivered(timer, at: now))
  }

  public mutating func tick(at now: UInt64, limit: Int = Int.max) {
    perform(runtime.tick(at: now, limit: limit))
  }

  public func replacementLeaseWouldBeAdmitted(
    node: UInt64, process: UInt64, epoch: UInt64
  ) -> Bool {
    runtime.replacementLeaseWouldBeAdmitted(node: node, process: process, epoch: epoch)
  }

  public mutating func replacementLeaseCreated(
    node: UInt64, process: UInt64, epoch: UInt64
  ) -> Result<GroupLease, DriverRestartCenterRejection> {
    runtime.replacementLeaseCreated(node: node, process: process, epoch: epoch)
  }

  public mutating func replacementStartSucceeded(lease: GroupLease, at now: UInt64) {
    perform(runtime.replacementStartSucceeded(lease: lease, at: now))
  }

  public mutating func replacementLaunchFailed(node: UInt64, at now: UInt64) {
    perform(runtime.replacementLaunchFailed(node: node, at: now))
  }

  public mutating func replacementStartFailed(
    lease: GroupLease, processTerminated: Bool, at now: UInt64
  ) {
    perform(
      runtime.replacementStartFailed(
        lease: lease, processTerminated: processTerminated, at: now))
  }

  @discardableResult
  public mutating func retireFailedBinding(node: UInt64) -> Bool {
    runtime.retireFailedBinding(node: node)
  }

  public mutating func deviceRemoved(node: UInt64, at now: UInt64) {
    perform(runtime.deviceRemoved(node: node, at: now))
  }

  public mutating func deviceMemberRemoved(node: UInt64, at now: UInt64) {
    perform(runtime.deviceMemberRemoved(node: node, at: now))
  }
}
