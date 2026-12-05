import TarwinDevice
import TarwinDeviceKit

/// Exact identity of one restart-state zeroing attempt. The memory object is
/// not enough evidence on its own: an uncertain first attempt may complete
/// after a retry has been issued, and only the generation distinguishes the
/// answer that belongs to the current attempt.
public struct RestartZeroingToken: Equatable, Hashable, Sendable {
  public let node: UInt64
  public let memory: MemoryObjectHandle
  public let generation: UInt64

  public init(node: UInt64, memory: MemoryObjectHandle, generation: UInt64) {
    self.node = node
    self.memory = memory
    self.generation = generation
  }
}

/// Exact identity of one kernel-containment invocation. The kernel teardown
/// itself is idempotent at the lease epoch; the token is shell evidence that
/// distinguishes a current invocation answer from the late answer of an
/// invocation retired or retried earlier.
public struct RestartContainmentToken: Equatable, Hashable, Sendable {
  public let group: UInt64
  public let epoch: UInt64
  public let generation: UInt64

  public init(group: UInt64, epoch: UInt64, generation: UInt64) {
    self.group = group
    self.epoch = epoch
    self.generation = generation
  }
}

/// One step the manager shell executes, in array order. `immediate` effects
/// are the restart center's ordinary world effects. Zeroing and replacement
/// start are separated because zeroing is asynchronous in a real shell: the
/// start step is emitted only after the exact zeroing attempt is known to be
/// complete.
public enum RestartShellStep: Equatable {
  case immediate(DriverRestartEffect)
  /// Invoke the kernel's idempotent containment of this exact lease. The
  /// invocation is synchronous shell work; the device containment completion
  /// or failure still returns through `containmentFinished`/`containmentFailed`.
  case invokeContainment(
    token: RestartContainmentToken, lease: GroupLease, cause: DriverRestartTrigger)
  case zeroRestartState(token: RestartZeroingToken, memory: MemoryObjectHandle)
  case startReplacement(RestartReplacementRequest)
}

/// The orchestrator violated the handoff ordering contract. These are not
/// driver-visible failures and are never recovered by guessing: the affected
/// replacement is not started.
public enum RestartSequencerRejection: Equatable, Sendable {
  /// A second zeroing effect appeared before the replacement start that the
  /// first zeroing effect gates. The memory handle does not name its node, so
  /// accepting both could pair state erasure with the wrong replacement.
  case nestedZeroingEffect
  /// A start arrived while an earlier replacement for the same node was
  /// still waiting for zeroing. The restart machine is serialized, so this is
  /// impossible in a correct composition.
  case overlappingReplacement(node: UInt64)
  /// The batch ended with a zeroing effect and no following start. Since the
  /// effect does not carry a node, leaving it outstanding would make a later
  /// unrelated batch able to consume it.
  case zeroingWithoutReplacement
  /// A containment effect for a different lease of a group arrived while an
  /// earlier containment of that group was still owned by the shell. The
  /// restart machine is serialized per group, so accepting it could attribute
  /// the wrong epoch's completion.
  case overlappingContainment(group: UInt64)
}

public struct RestartSequencedBatch: Equatable {
  public var steps: [RestartShellStep] = []
  public var rejections: [RestartSequencerRejection] = []

  public init() {}

  public var isEmpty: Bool { steps.isEmpty && rejections.isEmpty }

  mutating func append(_ other: RestartSequencedBatch) {
    steps.append(contentsOf: other.steps)
    rejections.append(contentsOf: other.rejections)
  }
}

private struct PendingReplacementStart: Equatable {
  var request: RestartReplacementRequest
  var memory: MemoryObjectHandle
  var token: RestartZeroingToken
}

private struct PendingContainment: Equatable {
  var lease: GroupLease
  var cause: DriverRestartTrigger
  var token: RestartContainmentToken
}

/// Sequences the asynchronous part of restart effects without weakening the
/// center's causal order.
///
/// `DriverRestartOrchestrator` emits `.zeroRestartState` before the
/// `.startReplacement` effect it gates. A shell cannot execute both in one
/// synchronous batch when zeroing crosses a memory-management capability.
/// This machine therefore consumes effect batches, emits zeroing as an exact
/// tokened command, holds only its following replacement start, and releases
/// that start when the same token completes. Every other effect remains an
/// immediate ordered step.
///
/// A zeroing effect is associated with the first following start in the same
/// effect batch. That is the ordering contract already documented on
/// `DriverRestartEffect`; making it explicit here prevents two independent
/// replacements in a shared-process fan-out from pairing erasure with the
/// wrong node. A batch that breaks the contract is rejected fail-closed.
public struct RestartEffectSequencer: Equatable {
  private var pending: [UInt64: PendingReplacementStart] = [:]
  private var containments: [UInt64: PendingContainment] = [:]
  private var containmentNodeIndex: [UInt64: UInt64] = [:]
  private var nextGeneration: UInt64 = 0

  public init() {}

  public var pendingCount: Int { pending.count }
  public var containmentCount: Int { containments.count }

  public func isPending(node: UInt64) -> Bool { pending[node] != nil }

  public func token(for node: UInt64) -> RestartZeroingToken? {
    pending[node]?.token
  }

  public func containmentToken(for group: UInt64) -> RestartContainmentToken? {
    containments[group]?.token
  }

  private mutating func generation() -> UInt64 {
    nextGeneration &+= 1
    if nextGeneration == 0 { nextGeneration = 1 }
    return nextGeneration
  }

  /// Consume one ordered effect batch. Start requests without a preceding
  /// zeroing effect are already safe to emit. A start behind zeroing is held
  /// inside the sequencer and is not present in the returned steps.
  public mutating func sequence(_ effects: [DriverRestartEffect]) -> RestartSequencedBatch {
    var batch = RestartSequencedBatch()
    var pendingZero: MemoryObjectHandle?
    for effect in effects {
      switch effect {
      case .zeroRestartState(let memory):
        if pendingZero != nil {
          batch.rejections.append(.nestedZeroingEffect)
        } else {
          pendingZero = memory
        }
      case .containDevice(let lease, let cause):
        if let existing = containments[lease.group] {
          guard existing.lease == lease, existing.cause == cause else {
            batch.rejections.append(.overlappingContainment(group: lease.group))
            continue
          }
          // A repeated contain effect is evidence that the first invocation may
          // have been lost. Kernel containment is idempotent at this exact
          // epoch, so reissuing it under a fresh token is the safe recovery.
          let retry = RestartContainmentToken(
            group: lease.group, epoch: lease.epoch, generation: generation())
          containments[lease.group] = PendingContainment(
            lease: lease, cause: cause, token: retry)
          batch.steps.append(.invokeContainment(token: retry, lease: lease, cause: cause))
          continue
        }
        let token = RestartContainmentToken(
          group: lease.group, epoch: lease.epoch, generation: generation())
        containments[lease.group] = PendingContainment(
          lease: lease, cause: cause, token: token)
        containmentNodeIndex[lease.node] = lease.group
        batch.steps.append(.invokeContainment(token: token, lease: lease, cause: cause))
      case .startReplacement(let request):
        if pending[request.node] != nil {
          batch.rejections.append(.overlappingReplacement(node: request.node))
          pendingZero = nil
          continue
        }
        if let memory = pendingZero {
          pendingZero = nil
          let token = RestartZeroingToken(
            node: request.node, memory: memory, generation: generation())
          pending[request.node] = PendingReplacementStart(
            request: request, memory: memory, token: token)
          batch.steps.append(.zeroRestartState(token: token, memory: memory))
        } else {
          batch.steps.append(.startReplacement(request))
        }
      default:
        batch.steps.append(.immediate(effect))
      }
    }
    if pendingZero != nil {
      batch.rejections.append(.zeroingWithoutReplacement)
    }
    return batch
  }

  /// Consume whether one containment invocation was accepted by the kernel.
  /// Acceptance is not device completion: it only means the kernel owns the
  /// idempotent teardown and will report its exact group/epoch outcome. An
  /// uncertain invocation answer reissues the same teardown under a fresh
  /// token. A stale answer is inert and cannot cancel or complete the current
  /// attempt.
  public mutating func containmentInvocationFinished(
    _ token: RestartContainmentToken, accepted: Bool
  ) -> RestartSequencedBatch {
    var batch = RestartSequencedBatch()
    guard let outstanding = containments[token.group], outstanding.token == token else {
      return batch
    }
    guard !accepted else { return batch }
    let retry = RestartContainmentToken(
      group: token.group, epoch: token.epoch, generation: generation())
    containments[token.group] = PendingContainment(
      lease: outstanding.lease, cause: outstanding.cause, token: retry)
    batch.steps.append(
      .invokeContainment(
        token: retry, lease: outstanding.lease, cause: outstanding.cause))
    return batch
  }

  /// Retire shell ownership of containment for the exact epoch whose kernel
  /// outcome arrived. The orchestrator consumes the outcome independently;
  /// this only stops invocation retry state and stale-token memory.
  @discardableResult
  public mutating func retireContainment(
    group: UInt64, epoch: UInt64
  ) -> RestartContainmentToken? {
    guard let outstanding = containments[group], outstanding.token.epoch == epoch else {
      return nil
    }
    containments.removeValue(forKey: group)
    containmentNodeIndex.removeValue(forKey: outstanding.lease.node)
    return outstanding.token
  }

  /// Retire containment shell state by binding node without scanning active
  /// groups. Used for removal, where no replacement outcome may resurrect the
  /// binding.
  @discardableResult
  public mutating func retireContainment(node: UInt64) -> RestartContainmentToken? {
    guard let group = containmentNodeIndex.removeValue(forKey: node),
      let outstanding = containments.removeValue(forKey: group)
    else { return nil }
    return outstanding.token
  }

  /// Consume the exact answer of one zeroing attempt. A stale token is
  /// inert. An uncertain answer reissues the same idempotent erasure under a
  /// new token; it never releases the replacement early. The memory object is
  /// manager-owned and pinned for the binding, so this protocol deliberately
  /// has no definite driver-facing failure: inability to zero it is a shell
  /// invariant violation outside the driver restart policy.
  public mutating func zeroingFinished(
    _ token: RestartZeroingToken, zeroed: Bool
  ) -> RestartSequencedBatch {
    var batch = RestartSequencedBatch()
    guard let outstanding = pending[token.node], outstanding.token == token else {
      return batch
    }
    guard zeroed else {
      let retry = RestartZeroingToken(
        node: token.node, memory: token.memory, generation: generation())
      pending[token.node] = PendingReplacementStart(
        request: outstanding.request, memory: outstanding.memory, token: retry)
      batch.steps.append(.zeroRestartState(token: retry, memory: outstanding.memory))
      return batch
    }
    pending.removeValue(forKey: token.node)
    batch.steps.append(.startReplacement(outstanding.request))
    return batch
  }

  /// Forget a binding whose node was removed or whose failed candidate was
  /// retired. A completion for the returned token can still arrive at the
  /// shell; exact token comparison makes it inert. Removal must never release
  /// the held replacement, because the device it would have controlled is
  /// gone or the candidate is no longer live.
  @discardableResult
  public mutating func retire(node: UInt64) -> RestartZeroingToken? {
    pending.removeValue(forKey: node)?.token
  }
}

/// One serialized batch of the shell-facing restart runtime. Unlike the core
/// runtime batch, replacement starts and state zeroing appear only as
/// `steps`; the shell never has to reinterpret raw effect ordering or guess
/// whether a start is allowed yet.
public struct DriverRestartShellBatch: Equatable {
  public var steps: [RestartShellStep] = []
  public var timerUpdate = DriverRestartTimerUpdate()
  public var firedTimers: [DriverRestartTimer] = []
  public var rejections: [RestartSequencerRejection] = []

  public init() {}

  public var isEmpty: Bool {
    steps.isEmpty && timerUpdate.scheduled.isEmpty && timerUpdate.cancelledNodes.isEmpty
      && firedTimers.isEmpty && rejections.isEmpty
  }

  mutating func append(_ other: DriverRestartShellBatch) {
    steps.append(contentsOf: other.steps)
    timerUpdate.scheduled.append(contentsOf: other.timerUpdate.scheduled)
    for node in other.timerUpdate.cancelledNodes
    where !timerUpdate.cancelledNodes.contains(node) {
      timerUpdate.cancelledNodes.append(node)
    }
    firedTimers.append(contentsOf: other.firedTimers)
    rejections.append(contentsOf: other.rejections)
  }
}

/// The complete serialized restart decision core a DeviceKit manager shell
/// can sit behind one lock or actor. It composes the center, timer ownership
/// and asynchronous restart-state handoff gating.
///
/// The shell still owns the capabilities themselves. Its execution contract
/// is narrow and auditable: execute `steps` in order; when an
/// `.invokeContainment` kernel invocation returns, deliver its exact token to
/// `containmentInvocationFinished`; when a `.zeroRestartState` step's memory
/// operation finishes, deliver the exact token to `zeroingFinished`; arm and
/// disarm the timer source according to `timerUpdate`; feed process,
/// watchdog, IOMMU, containment, lease and driver-start outcomes back through
/// the matching methods.
public struct DriverRestartShellRuntime {
  public private(set) var core: DriverRestartRuntime
  public private(set) var sequencer: RestartEffectSequencer

  public init(
    core: DriverRestartRuntime = DriverRestartRuntime(),
    sequencer: RestartEffectSequencer = RestartEffectSequencer()
  ) {
    self.core = core
    self.sequencer = sequencer
  }

  private mutating func finish(_ coreBatch: DriverRestartRuntimeBatch) -> DriverRestartShellBatch {
    var batch = DriverRestartShellBatch()
    let sequenced = sequencer.sequence(coreBatch.effects)
    batch.steps = sequenced.steps
    batch.rejections = sequenced.rejections
    batch.timerUpdate = coreBatch.timerUpdate
    batch.firedTimers = coreBatch.firedTimers
    return batch
  }

  private mutating func finish(
    _ coreBatch: DriverRestartRuntimeBatch, retiringNodes nodes: [UInt64]
  ) -> DriverRestartShellBatch {
    let batch = finish(coreBatch)
    for node in nodes {
      _ = sequencer.retire(node: node)
      _ = sequencer.retireContainment(node: node)
    }
    return batch
  }

  public mutating func addDevice(
    node: UInt64, group: UInt64
  ) -> Result<IsolationAddition, IsolationLeaseRejection> {
    core.addDevice(node: node, group: group)
  }

  public mutating func bindDriver(
    node: UInt64, process: UInt64, epoch: UInt64,
    driverVersion: DriverVersionIdentity,
    restartState: RestartStateHandoffController,
    budgetKind: DeviceRestartBudget
  ) -> Result<GroupLease, DriverRestartCenterRejection> {
    core.bindDriver(
      node: node, process: process, epoch: epoch, driverVersion: driverVersion,
      restartState: restartState, budgetKind: budgetKind)
  }

  public mutating func processTerminated(
    process: UInt64, at now: UInt64
  ) -> DriverRestartShellBatch {
    finish(core.processTerminated(process: process, at: now))
  }

  public mutating func watchdogHung(
    process: UInt64, at now: UInt64
  ) -> DriverRestartShellBatch {
    finish(core.watchdogHung(process: process, at: now))
  }

  public mutating func processTerminationConfirmed(
    lease: GroupLease, at now: UInt64
  ) -> DriverRestartShellBatch {
    finish(core.processTerminationConfirmed(lease: lease, at: now))
  }

  public mutating func dmaFaultObserved(
    group: UInt64, at now: UInt64
  ) -> DriverRestartShellBatch {
    finish(core.dmaFaultObserved(group: group, at: now))
  }

  public mutating func containmentFinished(
    group: UInt64, epoch: UInt64, at now: UInt64
  ) -> DriverRestartShellBatch {
    _ = sequencer.retireContainment(group: group, epoch: epoch)
    return finish(core.containmentFinished(group: group, epoch: epoch, at: now))
  }

  public mutating func containmentFailed(
    group: UInt64, epoch: UInt64, at now: UInt64
  ) -> DriverRestartShellBatch {
    _ = sequencer.retireContainment(group: group, epoch: epoch)
    return finish(core.containmentFailed(group: group, epoch: epoch, at: now))
  }

  public mutating func timerDelivered(
    _ timer: DriverRestartTimer, at now: UInt64
  ) -> DriverRestartShellBatch {
    finish(core.timerDelivered(timer, at: now))
  }

  public mutating func tick(
    at now: UInt64, limit: Int = Int.max
  ) -> DriverRestartShellBatch {
    finish(core.tick(at: now, limit: limit))
  }

  /// Deliver whether the kernel accepted one exact containment invocation.
  /// `accepted == false` means the invocation answer was uncertain and causes
  /// one idempotent retry under a fresh token. Device completion still enters
  /// through `containmentFinished` or `containmentFailed`; this method only
  /// owns reliable invocation of the kernel operation.
  public mutating func containmentInvocationFinished(
    _ token: RestartContainmentToken, accepted: Bool
  ) -> DriverRestartShellBatch {
    var batch = DriverRestartShellBatch()
    let sequenced = sequencer.containmentInvocationFinished(token, accepted: accepted)
    batch.steps = sequenced.steps
    batch.rejections = sequenced.rejections
    return batch
  }

  /// Deliver the exact completion of a restart-state zeroing step. The
  /// boolean is whether the object is known zeroed. `false` is an uncertain
  /// attempt and causes one idempotent retry under a fresh token.
  public mutating func zeroingFinished(
    _ token: RestartZeroingToken, zeroed: Bool
  ) -> DriverRestartShellBatch {
    var batch = DriverRestartShellBatch()
    let sequenced = sequencer.zeroingFinished(token, zeroed: zeroed)
    batch.steps = sequenced.steps
    batch.rejections = sequenced.rejections
    return batch
  }

  public func replacementLeaseWouldBeAdmitted(
    node: UInt64, process: UInt64, epoch: UInt64
  ) -> Bool {
    core.replacementLeaseWouldBeAdmitted(node: node, process: process, epoch: epoch)
  }

  public mutating func replacementLeaseCreated(
    node: UInt64, process: UInt64, epoch: UInt64
  ) -> Result<GroupLease, DriverRestartCenterRejection> {
    core.replacementLeaseCreated(node: node, process: process, epoch: epoch)
  }

  public mutating func replacementStartSucceeded(
    lease: GroupLease, at now: UInt64
  ) -> DriverRestartShellBatch {
    finish(core.replacementStartSucceeded(lease: lease, at: now))
  }

  public mutating func replacementLaunchFailed(
    node: UInt64, at now: UInt64
  ) -> DriverRestartShellBatch {
    finish(core.replacementLaunchFailed(node: node, at: now))
  }

  public mutating func replacementStartFailed(
    lease: GroupLease, processTerminated: Bool, at now: UInt64
  ) -> DriverRestartShellBatch {
    finish(
      core.replacementStartFailed(
        lease: lease, processTerminated: processTerminated, at: now))
  }

  @discardableResult
  public mutating func retireFailedBinding(node: UInt64) -> Bool {
    _ = sequencer.retire(node: node)
    _ = sequencer.retireContainment(node: node)
    return core.retireFailedBinding(node: node)
  }

  public mutating func deviceRemoved(
    node: UInt64, at now: UInt64
  ) -> DriverRestartShellBatch {
    finish(core.deviceRemoved(node: node, at: now), retiringNodes: [node])
  }

  public mutating func deviceMemberRemoved(
    node: UInt64, at now: UInt64
  ) -> DriverRestartShellBatch {
    let group = core.center.group(of: node)
    let bound = group.flatMap { core.center.bindingNode(forGroup: $0) }
    return finish(
      core.deviceMemberRemoved(node: node, at: now),
      retiringNodes: bound.map { [$0] } ?? [])
  }
}
