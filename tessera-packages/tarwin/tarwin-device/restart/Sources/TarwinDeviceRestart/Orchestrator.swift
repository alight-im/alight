import TarwinDevice
import TarwinDeviceKit

/// Why the driver instance is being replaced. `dmaFault` is an isolation
/// failure observed by the IOMMU; it is stronger evidence than a later crash
/// or hang report and is never downgraded.
public enum DriverRestartTrigger: Equatable, Sendable {
  case terminated
  case hung
  case dmaFault
  /// The replacement was launched for the restart path but failed before the
  /// node reached Running. This consumes the same restart budget (DV-061).
  case startFailure

  public var kernelFailure: DriverFailure? {
    switch self {
    case .terminated: return .terminated
    case .hung: return .hung
    case .dmaFault: return .dmaFault
    case .startFailure: return nil
    }
  }

  /// Machine-stable text for `RestartInfo.lastFailure`. The Driver API leaves
  /// the string's content to the manager; these values are diagnostic evidence,
  /// not localized user copy.
  public var restartInfoText: String {
    switch self {
    case .terminated: return "process-terminated"
    case .hung: return "watchdog-hung"
    case .dmaFault: return "iommu-dma-fault"
    case .startFailure: return "replacement-start-failed"
    }
  }
}

public struct RestartReplacementRequest: Equatable, Sendable {
  public let node: UInt64
  public let group: UInt64
  /// The replacement lease must be for this node/group with an epoch greater
  /// than this floor. The manager shell obtains the actual epoch from the
  /// kernel lease mint and reports it through `replacementLeaseCreated`.
  public let epochFloor: UInt64
  public let restart: RestartInfo

  public init(node: UInt64, group: UInt64, epochFloor: UInt64, restart: RestartInfo) {
    self.node = node
    self.group = group
    self.epochFloor = epochFloor
    self.restart = restart
  }
}

public struct DriverRestartCompletion: Equatable, Sendable {
  public let node: UInt64
  public let group: UInt64
  public let cause: DriverRestartTrigger
  public let outageMilliseconds: UInt64
  public let restartOrdinal: UInt32
  public let missedBudget: Bool

  public init(
    node: UInt64, group: UInt64, cause: DriverRestartTrigger,
    outageMilliseconds: UInt64, restartOrdinal: UInt32, missedBudget: Bool
  ) {
    self.node = node
    self.group = group
    self.cause = cause
    self.outageMilliseconds = outageMilliseconds
    self.restartOrdinal = restartOrdinal
    self.missedBudget = missedBudget
  }
}

/// Ordered effects for the DeviceKit manager shell. Effects in one returned
/// array are executed in order; in particular `.zeroRestartState` must finish
/// before the following `.startReplacement` is executed. The kernel-facing
/// containment effect is intentionally one capability boundary: the kernel
/// sequencer owns the actual preserve/interrupt/MMIO/DMA/reset order.
public enum DriverRestartEffect: Equatable {
  case declareKernelFailure(group: UInt64, lease: GroupLease, failure: DriverFailure)
  case terminateProcess(GroupLease)
  /// Immediate lease withdrawal required by an IOMMU fault, before process
  /// termination can be observed.
  case withdrawLease(GroupLease)
  /// Begin kernel containment of the exact lease: preserve kernel data-path
  /// requests, revoke MMIO/DMA, quiesce interrupts and reset the device.
  case containDevice(GroupLease, cause: DriverRestartTrigger)
  case scheduleReplacement(node: UInt64, afterMilliseconds: UInt64)
  case zeroRestartState(MemoryObjectHandle)
  case startReplacement(RestartReplacementRequest)
  /// No replacement will come for this driver candidate. The kernel completes
  /// the kept operations as unavailable and the manager tries the next driver.
  case abandonKernelRestart(group: UInt64)
  case markFailed(node: UInt64, group: UInt64)
  case completeOperationsDeviceRemoved(group: UInt64)
  case serviceRestored(DriverRestartCompletion)
}

public enum DriverRestartOrchestratorState: Equatable, Sendable {
  case running
  case containing
  case waitingForBackoff
  case starting
  case failed
  case removed
}

private struct RestartContainmentContext: Equatable, Sendable {
  var lease: GroupLease
  var cause: DriverRestartTrigger
  var failedAt: UInt64
  var verdict: RestartVerdict
  var processEnded: Bool
  var containmentBegan: Bool
  var containmentEnded: Bool
}

private enum RestartOrchestratorPhase: Equatable, Sendable {
  case running(GroupLease)
  case containing(RestartContainmentContext)
  case waiting(previous: GroupLease, cause: DriverRestartTrigger, deadline: UInt64)
  case starting(previous: GroupLease, replacement: GroupLease?, cause: DriverRestartTrigger)
  case failed(GroupLease)
  case removed(GroupLease)
}

/// Serialized restart orchestration for one node/driver binding. This machine
/// is the gate between process/watchdog/IOMMU events and the kernel restart
/// machinery: no replacement is started until the exact old lease has both
/// ended in the process model and finished kernel containment, and no stale
/// lease or epoch can advance the machine.
///
/// Backoff follows DeviceKit §8.5.4 through `RestartBudget`. The outage clock
/// starts at the first crash/hang/fault and is not restarted when replacement
/// instances themselves fail; only the backoff observation uses the later
/// failure time.
public struct DriverRestartOrchestrator: Equatable {
  public let node: UInt64
  public let group: UInt64
  public let driverVersion: DriverVersionIdentity
  public let restartBudgetKind: DeviceRestartBudget
  private var stateController: RestartStateHandoffController
  private var phase: RestartOrchestratorPhase
  private var budget = RestartBudget()
  public private(set) var restartOrdinal: UInt32 = 0
  private var outageStartedAt: UInt64?
  private var originalCause: DriverRestartTrigger?

  public init?(
    node: UInt64, initialLease: GroupLease, driverVersion: DriverVersionIdentity,
    restartState: RestartStateHandoffController, budgetKind: DeviceRestartBudget
  ) {
    guard node != 0, node == initialLease.node, initialLease.group != 0,
      initialLease.process != 0, initialLease.epoch != 0
    else { return nil }
    self.node = node
    self.group = initialLease.group
    self.driverVersion = driverVersion
    self.restartBudgetKind = budgetKind
    self.stateController = restartState
    self.stateController.initialStartSucceeded(version: driverVersion)
    self.phase = .running(initialLease)
  }

  public var state: DriverRestartOrchestratorState {
    switch phase {
    case .running: return .running
    case .containing: return .containing
    case .waiting: return .waitingForBackoff
    case .starting: return .starting
    case .failed: return .failed
    case .removed: return .removed
    }
  }

  /// The lease whose process is currently expected to be alive or starting.
  /// During containment this can still be the old lease until its process-end
  /// event arrives; once a replacement is created it is the replacement.
  public var activeLease: GroupLease? {
    switch phase {
    case .running(let lease): return lease
    case .containing(let context): return context.processEnded ? nil : context.lease
    case .waiting: return nil
    case .starting(_, let replacement, _): return replacement
    case .failed, .removed: return nil
    }
  }

  private func saturatingDeadline(_ start: UInt64, _ delay: UInt64) -> UInt64 {
    let result = start.addingReportingOverflow(delay)
    return result.overflow ? UInt64.max : result.partialValue
  }

  private mutating func beginFailure(
    lease: GroupLease, cause: DriverRestartTrigger, processEnded: Bool,
    withdrawLease: Bool, at now: UInt64
  ) -> [DriverRestartEffect] {
    if outageStartedAt == nil {
      outageStartedAt = now
      originalCause = cause
    }
    let verdict = budget.recordFailure(at: now)
    if case .restart = verdict { restartOrdinal &+= 1 }
    var effects: [DriverRestartEffect] = []
    if let kernelFailure = cause.kernelFailure {
      effects.append(
        .declareKernelFailure(group: lease.group, lease: lease, failure: kernelFailure))
    }
    if withdrawLease { effects.append(.withdrawLease(lease)) }
    if !processEnded { effects.append(.terminateProcess(lease)) }
    // Tarwin §19.6 puts no process-exit precondition on fencing the device:
    // termination and containment are both consequences of the same failure.
    // Starting containment immediately is what closes the window in which a
    // hung or half-failed instance can still program the device while its
    // process death is being delivered. The replacement gate below still
    // requires both the process end and kernel containment completion.
    effects.append(.containDevice(lease, cause: cause))
    phase = .containing(
      RestartContainmentContext(
        lease: lease, cause: cause, failedAt: now, verdict: verdict,
        processEnded: processEnded, containmentBegan: true,
        containmentEnded: false))
    return effects
  }

  /// Unexpected process termination (a crash, or a process exit the manager
  /// did not request) of the exact running or starting lease.
  public mutating func driverTerminated(
    lease: GroupLease, at now: UInt64
  ) -> [DriverRestartEffect] {
    switch phase {
    case .running(let current) where current == lease:
      return beginFailure(
        lease: lease, cause: .terminated, processEnded: true, withdrawLease: false, at: now)
    case .starting(_, let replacement?, _) where replacement == lease:
      return beginFailure(
        lease: lease, cause: .startFailure, processEnded: true, withdrawLease: false, at: now)
    case .containing(let context) where context.lease == lease && !context.processEnded:
      // A process model need not distinguish an unsolicited exit notification
      // from the confirmation of a manager-requested kill. The exact lease
      // identity makes accepting it here no broader than the confirmation
      // entry point below.
      return processTerminationConfirmed(lease: lease, at: now)
    default:
      return []
    }
  }

  /// DeviceKit's watchdog declared the exact running or starting instance
  /// hung. A replacement can hang inside Driver.start after receiving device
  /// access; treating that window as outside failure containment would leave
  /// it able to program the group indefinitely. Termination and containment
  /// are ordered together, while the replacement gate still waits for both.
  public mutating func watchdogHung(
    lease: GroupLease, at now: UInt64
  ) -> [DriverRestartEffect] {
    switch phase {
    case .running(let current) where current == lease:
      return beginFailure(
        lease: lease, cause: .hung, processEnded: false, withdrawLease: false, at: now)
    case .starting(_, let replacement?, _) where replacement == lease:
      return beginFailure(
        lease: lease, cause: .hung, processEnded: false, withdrawLease: false, at: now)
    default:
      return []
    }
  }

  /// The IOMMU reported DMA outside the group's domain. The lease is withdrawn
  /// before process termination so no further device access can be attributed
  /// to the untrusted instance.
  public mutating func dmaFaultObserved(
    group: UInt64, at now: UInt64
  ) -> [DriverRestartEffect] {
    switch phase {
    case .running(let current) where current.group == group:
      return beginFailure(
        lease: current, cause: .dmaFault, processEnded: false, withdrawLease: true, at: now)
    case .starting(_, let replacement?, _) where replacement.group == group:
      // DMA becomes possible as soon as the replacement lease is granted,
      // before Driver.start has answered. The lease is already exact evidence
      // of the process that could have caused the fault.
      return beginFailure(
        lease: replacement, cause: .dmaFault, processEnded: false,
        withdrawLease: true, at: now)
    default:
      return []
    }
  }

  /// The process model confirmed termination of the exact lease. Stale
  /// confirmations are ignored by identity, including epoch.
  public mutating func processTerminationConfirmed(
    lease: GroupLease, at now: UInt64
  ) -> [DriverRestartEffect] {
    guard case .containing(var context) = phase, context.lease == lease,
      !context.processEnded
    else { return [] }
    context.processEnded = true
    var effects: [DriverRestartEffect] = []
    if !context.containmentBegan {
      context.containmentBegan = true
      effects.append(.containDevice(lease, cause: context.cause))
    }
    phase = .containing(context)
    effects.append(contentsOf: finishContainmentIfReady(context, at: now))
    return effects
  }

  /// Kernel containment of the exact lease epoch finished: data-path requests
  /// are preserved, mappings are revoked, interrupts are quiesced and reset is
  /// complete. Only now may a replacement be scheduled or started.
  public mutating func containmentFinished(
    group: UInt64, epoch: UInt64, at now: UInt64
  ) -> [DriverRestartEffect] {
    guard case .containing(var context) = phase, context.lease.group == group,
      context.lease.epoch == epoch, context.containmentBegan, !context.containmentEnded
    else { return [] }
    context.containmentEnded = true
    phase = .containing(context)
    return finishContainmentIfReady(context, at: now)
  }

  /// Kernel containment of the exact lease failed definitively, for example
  /// because no reset mechanism exists or every mechanism reported a definite
  /// failure. This is not a restart-budget failure and must never leave the
  /// kernel's preserved requests queued for a replacement that can never be
  /// safe: the binding fails closed and the kernel abandons the restart path.
  public mutating func containmentFailed(
    group: UInt64, epoch: UInt64
  ) -> [DriverRestartEffect] {
    guard case .containing(let context) = phase, context.lease.group == group,
      context.lease.epoch == epoch, context.containmentBegan, !context.containmentEnded
    else { return [] }
    phase = .failed(context.lease)
    return [
      .abandonKernelRestart(group: group),
      .markFailed(node: node, group: group),
    ]
  }

  private mutating func finishContainmentIfReady(
    _ context: RestartContainmentContext, at now: UInt64
  ) -> [DriverRestartEffect] {
    guard context.processEnded, context.containmentEnded else { return [] }
    switch context.verdict {
    case .exhausted:
      phase = .failed(context.lease)
      return [
        .abandonKernelRestart(group: context.lease.group),
        .markFailed(node: node, group: context.lease.group),
      ]
    case .restart(let delay):
      let deadline = saturatingDeadline(context.failedAt, delay)
      if now >= deadline {
        return startReplacement(previous: context.lease, cause: context.cause)
      }
      phase = .waiting(previous: context.lease, cause: context.cause, deadline: deadline)
      return [
        .scheduleReplacement(node: node, afterMilliseconds: deadline - now)
      ]
    }
  }

  /// The replacement backoff timer fired. Early or stale timers do nothing.
  public mutating func restartTimerFired(at now: UInt64) -> [DriverRestartEffect] {
    guard case .waiting(let previous, let cause, let deadline) = phase, now >= deadline
    else { return [] }
    return startReplacement(previous: previous, cause: cause)
  }

  private mutating func startReplacement(
    previous: GroupLease, cause: DriverRestartTrigger
  ) -> [DriverRestartEffect] {
    let preparation = stateController.prepareReplacement(version: driverVersion)
    var effects: [DriverRestartEffect] = []
    if preparation.zeroRequired { effects.append(.zeroRestartState(preparation.memory)) }
    let inheritedState = preparation.preserved ? preparation.memory : nil
    let info = RestartInfo(
      count: restartOrdinal, lastFailure: cause.restartInfoText, state: inheritedState)
    let request = RestartReplacementRequest(
      node: node, group: group, epochFloor: previous.epoch, restart: info)
    phase = .starting(previous: previous, replacement: nil, cause: cause)
    effects.append(.startReplacement(request))
    return effects
  }

  /// The epoch a lease must exceed while the machine is waiting for its
  /// replacement grant. Exposing the floor lets the containing manager prove
  /// isolation inventory before it mints or records the grant; it is not itself
  /// permission to start the replacement.
  public var replacementEpochFloor: UInt64? {
    guard case .starting(let previous, _, _) = phase else { return nil }
    return previous.epoch
  }

  /// Nonmutating admission check for the lease the shell is about to mint.
  /// The check is exact: right node and group, no replacement already recorded,
  /// nonzero process and a strictly newer epoch.
  public func admitsReplacementLease(_ lease: GroupLease) -> Bool {
    guard case .starting(let previous, let replacement, _) = phase,
      replacement == nil, lease.node == node, lease.group == group,
      lease.process != 0, lease.epoch > previous.epoch
    else { return false }
    return true
  }

  /// The shell obtained the lease it will grant to the replacement. It must be
  /// exact inventory and strictly newer than the lease that failed. A false
  /// answer means the shell must not start that instance.
  @discardableResult
  public mutating func replacementLeaseCreated(_ lease: GroupLease) -> Bool {
    guard admitsReplacementLease(lease),
      case .starting(let previous, _, let cause) = phase
    else { return false }
    phase = .starting(previous: previous, replacement: lease, cause: cause)
    return true
  }

  /// The replacement's Driver.start succeeded and the node reached Running.
  public mutating func replacementStartSucceeded(
    lease: GroupLease, at now: UInt64
  ) -> [DriverRestartEffect] {
    guard case .starting(_, let replacement?, _) = phase, replacement == lease else { return [] }
    stateController.replacementStartSucceeded(version: driverVersion)
    phase = .running(lease)
    let began = outageStartedAt ?? now
    let elapsed = now >= began ? now - began : UInt64.max
    let completion = DriverRestartCompletion(
      node: node, group: group, cause: originalCause ?? .terminated,
      outageMilliseconds: elapsed, restartOrdinal: restartOrdinal,
      missedBudget: elapsed > restartBudgetKind.milliseconds)
    outageStartedAt = nil
    originalCause = nil
    return [.serviceRestored(completion)]
  }

  /// The replacement process could not even be launched and never received a
  /// lease. The device is already contained, so this consumes budget and goes
  /// directly to the next backoff decision.
  public mutating func replacementLaunchFailed(at now: UInt64) -> [DriverRestartEffect] {
    guard case .starting(let previous, nil, _) = phase else { return [] }
    return retryAfterFailedAttempt(previous: previous, at: now)
  }

  /// Driver.start of the exact replacement lease failed. The instance may have
  /// touched the device, so it is stopped and contained before another attempt.
  public mutating func replacementStartFailed(
    lease: GroupLease, processTerminated: Bool, at now: UInt64
  ) -> [DriverRestartEffect] {
    guard case .starting(_, let replacement?, _) = phase, replacement == lease else { return [] }
    return beginFailure(
      lease: lease, cause: .startFailure, processEnded: processTerminated,
      withdrawLease: false, at: now)
  }

  private mutating func retryAfterFailedAttempt(
    previous: GroupLease, at now: UInt64
  ) -> [DriverRestartEffect] {
    let verdict = budget.recordFailure(at: now)
    switch verdict {
    case .exhausted:
      phase = .failed(previous)
      return [
        .abandonKernelRestart(group: group), .markFailed(node: node, group: group)
      ]
    case .restart(let delay):
      restartOrdinal &+= 1
      let deadline = saturatingDeadline(now, delay)
      if delay == 0 {
        return startReplacement(previous: previous, cause: .startFailure)
      }
      phase = .waiting(previous: previous, cause: .startFailure, deadline: deadline)
      return [.scheduleReplacement(node: node, afterMilliseconds: deadline - now)]
    }
  }

  /// The device left the machine in any phase. Removal is terminal: pending
  /// operations complete with `DeviceRemoved`, no replacement is started, and
  /// restart state is not handed across a topology that no longer exists.
  public mutating func deviceRemoved(at now: UInt64) -> [DriverRestartEffect] {
    _ = now
    var effects: [DriverRestartEffect] = []
    switch phase {
    case .running(let lease):
      effects.append(.terminateProcess(lease))
      phase = .removed(lease)
    case .containing(let context):
      if !context.processEnded { effects.append(.terminateProcess(context.lease)) }
      phase = .removed(context.lease)
    case .waiting(let previous, _, _):
      phase = .removed(previous)
    case .starting(_, let replacement?, _):
      effects.append(.terminateProcess(replacement))
      phase = .removed(replacement)
    case .starting(let previous, nil, _):
      phase = .removed(previous)
    case .failed(let lease):
      phase = .removed(lease)
    case .removed:
      return []
    }
    effects.append(.completeOperationsDeviceRemoved(group: group))
    stateController.invalidate()
    return effects
  }
}
