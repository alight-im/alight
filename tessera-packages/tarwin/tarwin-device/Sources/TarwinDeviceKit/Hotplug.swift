// Whole-batch hot-plug reconciliation composition (DeviceKit.md section 8.7).
// The removal driver-call barrier, registry mutation, device-policy
// reinstallation and addition discovery are one serialized decision machine so
// the manager shell cannot publish replacement hardware before the removal
// script's batch-wide barrier.

import TarwinDevice

/// The policy/catalog input used when a hot-plug batch publishes its
/// additions. `policies` is the external device-policy store's current complete
/// override policy for an addition's stable identity. It is intentionally keyed
/// by stable identity rather than boot-local node identifier: a replacement at
/// the same physical device receives a fresh node but must receive the same
/// certified or developer policy before its first match.
public struct DeviceKitHotplugDiscoveryInput: Equatable, Sendable {
  public var policies: [StableNodeID: MatchOverridePolicy] = [:]
  public var installedCandidates: [MatchCandidate] = []
  public let driverAPIWindowEnd: DriverAPIVersion

  public init(
    policies: [StableNodeID: MatchOverridePolicy] = [:],
    installedCandidates: [MatchCandidate] = [],
    driverAPIWindowEnd: DriverAPIVersion
  ) {
    self.policies = policies
    self.installedCandidates = installedCandidates
    self.driverAPIWindowEnd = driverAPIWindowEnd
  }
}

public enum DeviceKitHotplugPolicyFailurePhase: Equatable, Sendable {
  /// The policy snapshot was malformed before any addition mutation in its
  /// publication attempt. This is external-store corruption: addition
  /// publication is fail-closed and retryable after
  /// the store supplies a valid complete replacement.
  case validation
  /// Registry mutation already committed the node, but installing its active
  /// policy was rejected. Under the manager's serialization this cannot be a
  /// shape failure (validation happens first); it is exact evidence that the
  /// node lifecycle and registry state diverged outside this machine.
  case installation
}

public struct DeviceKitHotplugPolicyFailure: Equatable, Sendable {
  public let node: UInt64
  public let stableID: StableNodeID
  public let phase: DeviceKitHotplugPolicyFailurePhase
  public let rejection: MatchOverrideRejection

  public init(
    node: UInt64, stableID: StableNodeID,
    phase: DeviceKitHotplugPolicyFailurePhase, rejection: MatchOverrideRejection
  ) {
    self.node = node
    self.stableID = stableID
    self.phase = phase
    self.rejection = rejection
  }
}

/// The outcome of attempting to publish a reconciled hot-plug batch.
///
/// `lifecycle` contains the effects this publication attempt itself produced:
/// removal retirement when this call is the one that performs it, followed by
/// the probe actions of committed additions. `DeviceKitHotplugCompletion`
/// merges those with the removal barrier's own effects in causal order. A
/// registry rejection can be partial: `mirror` and the
/// registry keep the committed prefix, `rows` names every planned addition's
/// exact disposition, and the transaction remains retryable rather than being
/// treated as either fully published or lost.
public struct DeviceKitHotplugPublication: Equatable, Sendable {
  public let removalComplete: Bool
  public let policyFailure: DeviceKitHotplugPolicyFailure?
  public let registryRejection: RegistryRejection?
  public let rows: [DeviceKitHardwareAdditionRow]
  public let lifecycle: ManagerDecision

  public init(
    removalComplete: Bool,
    policyFailure: DeviceKitHotplugPolicyFailure? = nil,
    registryRejection: RegistryRejection? = nil,
    rows: [DeviceKitHardwareAdditionRow] = [],
    lifecycle: ManagerDecision = ManagerDecision()
  ) {
    self.removalComplete = removalComplete
    self.policyFailure = policyFailure
    self.registryRejection = registryRejection
    self.rows = rows
    self.lifecycle = lifecycle
  }

  /// Every registry and lifecycle effect of the plan committed or was already
  /// consumed exactly once. A partial application is not finished even though
  /// its committed prefix may already have entered matching; the same
  /// transaction can be retried for the remaining suffix. Registry/lifecycle
  /// mismatches are not completion either: they are exact shell bookkeeping
  /// corruption and remain visible in `rows` rather than being relabelled as
  /// published hardware.
  public var committed: Bool {
    guard removalComplete, policyFailure == nil, registryRejection == nil else { return false }
    for row in rows {
      switch row.disposition {
      case .probeStarted, .unmatched, .alreadySupervised: continue
      case .notCommitted, .registryStateMismatch, .registryTransitionRejected: return false
      }
    }
    return true
  }
}

public struct DeviceKitHotplugStart: Equatable, Sendable {
  public let calls: [HardwareRemovalBatchCall]
  public let publication: DeviceKitHotplugPublication?
  public let lifecycle: ManagerDecision

  public init(
    calls: [HardwareRemovalBatchCall],
    publication: DeviceKitHotplugPublication? = nil,
    lifecycle: ManagerDecision = ManagerDecision()
  ) {
    self.calls = calls
    self.publication = publication
    self.lifecycle = lifecycle
  }
}

public struct DeviceKitHotplugCompletion: Equatable, Sendable {
  public let batch: HardwareRemovalBatchAdvance
  public let publication: DeviceKitHotplugPublication?
  /// Removal retirement effects followed by addition lifecycle actions. This
  /// merged ordering is the order in which the shell executes the batch.
  public let lifecycle: ManagerDecision

  public init(
    batch: HardwareRemovalBatchAdvance,
    publication: DeviceKitHotplugPublication? = nil,
    lifecycle: ManagerDecision = ManagerDecision()
  ) {
    self.batch = batch
    self.publication = publication
    self.lifecycle = lifecycle
  }
}

/// One serialized hot-plug reconciliation transaction.
///
/// The transaction owns the exact ordering that the independent pieces cannot
/// express by themselves:
///
/// 1. every scripted node is committed to removal in manager supervision and
///    the driver-update center before driver calls;
/// 2. independent subtree scripts run concurrently but each subtree serially;
/// 3. only the batch-wide barrier retires manager supervision and terminal
///    update ownership;
/// 4. only then does the DeviceRoot mirror mutate the registry;
/// 5. committed additions receive their stable-identity policy before their
///    first match; and
/// 6. addition discovery emits one parent-first lifecycle batch after the
///    same serialized publication admits each live addition to update
///    ownership.
///
/// The shell still owns transport, process execution, DeviceRoot record I/O
/// and the registry serialization around each call. `runtime` and `updates`
/// are deliberately separate in the signatures because both are shell-owned
/// state; passing them through one boundary keeps their causal serialization
/// visible instead of hiding update ownership behind the lifecycle runtime.
/// It must supply the current driver catalog and policy snapshot whenever a
/// barrier or an immediate empty removal batch is published. A partial
/// registry commit remains explicitly retryable through `publish`; completed
/// transactions are terminal and repeat publication is inert.
public struct DeviceKitHotplugReconciliation: Equatable {
  public let plan: HardwareReconciliationPlan
  public private(set) var removal: DeviceKitHardwareRemovalCoordinator
  private var publicationCommitted = false

  /// Nil when the removal plans overlap and therefore are not independent
  /// concurrent subtrees. An empty plan is representable and publishes at
  /// `start` because its barrier is already satisfied.
  public init?(plan: HardwareReconciliationPlan) {
    guard let removal = DeviceKitHardwareRemovalCoordinator(plan: plan) else { return nil }
    self.plan = plan
    self.removal = removal
  }

  /// The whole transaction is finished only when the removal barrier and the
  /// complete registry publication have both committed. Partial addition
  /// insertion is visible and retryable, never silently treated as complete.
  public var finished: Bool { removal.finished && publicationCommitted }
  public var outstandingCalls: [HardwareRemovalBatchCall] { removal.outstandingCalls }
  public var failures: [HardwareRemovalBatchFailure] { removal.failures }

  private static func merge(_ decision: ManagerDecision, into batch: inout ManagerDecision) {
    batch.nodeActions.append(contentsOf: decision.nodeActions)
    batch.pings.append(contentsOf: decision.pings)
    batch.restartTimers.append(contentsOf: decision.restartTimers)
  }

  private static func stableID(of addition: RegistryNode) -> StableNodeID {
    StableNodeID(high: addition.device.stable.high, low: addition.device.stable.low)
  }

  /// Start removal commitment and driver-call issuance. When the removal set
  /// is empty (or every script is empty), the barrier already exists and the
  /// same serialized call publishes the additions immediately. Otherwise
  /// publication remains impossible until the final driver answer.
  @discardableResult
  public mutating func start(
    runtime: inout DeviceKitManagerRuntime,
    updates: inout DeviceKitDriverUpdateCenter,
    mirror: inout DeviceRootInventoryMirror,
    registry: inout DeviceKitRegistry,
    discovery input: DeviceKitHotplugDiscoveryInput,
    at now: UInt64
  ) -> DeviceKitHotplugStart {
    let calls = removal.start(runtime: &runtime, updates: &updates)
    guard removal.finished else { return DeviceKitHotplugStart(calls: calls) }
    let publication = publish(
      mirror: &mirror, registry: &registry, runtime: &runtime, updates: &updates,
      discovery: input, at: now)
    return DeviceKitHotplugStart(
      calls: calls, publication: publication, lifecycle: publication.lifecycle)
  }

  /// Retry one exact outstanding removal call whose transport was lost before
  /// any answer could have been generated.
  public mutating func retry(_ call: HardwareRemovalBatchCall) -> HardwareRemovalBatchCall? {
    removal.retry(call)
  }

  /// Complete one exact outstanding removal driver call. When this answer is
  /// the batch-wide barrier, the same serialized event retires supervision,
  /// applies the registry plan, reinstalls stable-identity policy and starts
  /// addition discovery. A stale or foreign answer changes none of those
  /// owners.
  public mutating func complete(
    _ call: HardwareRemovalBatchCall, result: Result<Void, DriverError>,
    runtime: inout DeviceKitManagerRuntime,
    updates: inout DeviceKitDriverUpdateCenter,
    mirror: inout DeviceRootInventoryMirror,
    registry: inout DeviceKitRegistry,
    discovery input: DeviceKitHotplugDiscoveryInput,
    at now: UInt64
  ) -> DeviceKitHotplugCompletion {
    let removalCompletion = removal.complete(
      call, result: result, runtime: &runtime, updates: &updates, at: now)
    var lifecycle = removalCompletion.lifecycle
    var publication: DeviceKitHotplugPublication?
    if case .finished = removalCompletion.batch {
      let published = publish(
        mirror: &mirror, registry: &registry, runtime: &runtime, updates: &updates,
        discovery: input, at: now)
      Self.merge(published.lifecycle, into: &lifecycle)
      publication = published
    }
    return DeviceKitHotplugCompletion(
      batch: removalCompletion.batch, publication: publication, lifecycle: lifecycle)
  }

  /// Publish after the removal barrier. This is called by `start` for an
  /// already-empty removal batch and by `complete` at the final driver answer;
  /// it is public because a partial registry application must be retryable
  /// after the shell repairs the capacity or inventory condition that caused
  /// it. Calling it before the barrier is inert and mutates nothing.
  @discardableResult
  public mutating func publish(
    mirror: inout DeviceRootInventoryMirror,
    registry: inout DeviceKitRegistry,
    runtime: inout DeviceKitManagerRuntime,
    updates: inout DeviceKitDriverUpdateCenter,
    discovery input: DeviceKitHotplugDiscoveryInput,
    at now: UInt64
  ) -> DeviceKitHotplugPublication {
    guard removal.finished else {
      return DeviceKitHotplugPublication(removalComplete: false)
    }
    guard !publicationCommitted else {
      return DeviceKitHotplugPublication(removalComplete: true)
    }

    // The driver script has finished even when addition publication below
    // fails closed. Retire lifecycle supervision now; returning those effects
    // in every rejection path prevents a policy or registry failure from
    // losing mandatory process-stop actions.
    var lifecycle = removal.finishLifecycle(runtime: &runtime, updates: &updates, at: now)

    // Physical removal is not addition policy: once the removal barrier has
    // completed, the gone hardware must leave the registry even when the
    // addition-side policy snapshot is corrupt. Commit that half first. The
    // additions themselves still wait for validated policy below.
    mirror.applyRemovals(plan, to: &registry)

    // Validate every policy that belongs to this plan before any addition
    // mutation in this attempt. Device policy is part of matching authority,
    // so a malformed snapshot is exact external-store corruption and cannot
    // be skipped only for the device it names.
    for addition in plan.additions {
      let stableID = Self.stableID(of: addition)
      guard let policy = input.policies[stableID],
        let rejection = validateMatchOverrides(policy.overrides)
      else { continue }
      return DeviceKitHotplugPublication(
        removalComplete: true,
        policyFailure: DeviceKitHotplugPolicyFailure(
          node: addition.id, stableID: stableID, phase: .validation,
          rejection: rejection),
        lifecycle: lifecycle)
    }

    let registryRejection = mirror.applyAdditions(plan, to: &registry)

    // Install active policy only for additions this application actually
    // committed. Both insertion order and discovery order remain the plan's
    // parent-first order even when a registry rejection leaves an uncommitted
    // suffix for a later retry.
    for addition in plan.additions {
      let stableID = Self.stableID(of: addition)
      guard mirror.nodes.contains(addition.id), registry.node(addition.id) != nil,
        let policy = input.policies[stableID]
      else { continue }
      if let rejection = registry.setMatchOverrides(
        node: addition.id, origin: policy.origin, overrides: policy.overrides)
      {
        return DeviceKitHotplugPublication(
          removalComplete: true,
          policyFailure: DeviceKitHotplugPolicyFailure(
            node: addition.id, stableID: stableID, phase: .installation,
            rejection: rejection),
          registryRejection: registryRejection,
          lifecycle: lifecycle)
      }
    }

    let additions = DeviceKitHardwareAdditionDiscovery.discover(
      plan: plan, mirror: mirror, registry: &registry, runtime: &runtime,
      updates: &updates, installedCandidates: input.installedCandidates,
      driverAPIWindowEnd: input.driverAPIWindowEnd, at: now)
    Self.merge(additions.lifecycle, into: &lifecycle)

    let publication = DeviceKitHotplugPublication(
      removalComplete: true,
      registryRejection: registryRejection,
      rows: additions.rows,
      lifecycle: lifecycle)
    if publication.committed { publicationCommitted = true }
    return publication
  }
}
