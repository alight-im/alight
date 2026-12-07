import TarwinBlockWire
import TarwinIPC

/// The lifecycle phase of one asynchronous driver data-plane attachment.
///
/// `serving` admits new work from the currently attached rings. `draining`
/// admits no new media work while hardware finishes operations already
/// accepted and their exact completions reach the old kernel rings.
/// `drained` is the only state in which a replacement attachment may be
/// installed; it is terminal for the old attachment rather than a second
/// serving state. `removed` is the terminal no-replacement end of the same
/// drain: the driver instance is over, so later service calls touch neither
/// request nor completion ring memory and no replacement can be installed.
public enum BlockDriverServicePhase: Equatable {
  case serving
  case draining
  case drained
  case removed
}

/// The result of one bounded recovery drain.
///
/// `draining` carries exact occupancy evidence: operations hardware has not
/// finished plus media completions still retained because the old completion
/// rings lacked capacity. Only the in-flight count gates drain completion.
/// Retained completions are opportunistically published while the old epoch
/// remains attached, but they do not have to reach the wire before restart:
/// once the kernel advances the epoch their records are stale and the
/// scheduler replays any operation it had not already accepted. Publication
/// to the old completion ring is not itself kernel acceptance; the restart
/// composition must drain that ring before epoch exchange for every operation
/// whose media effect it does not intend to replay conservatively.
/// `endpointFault` means the old shared-memory endpoint contract is corrupt.
public enum BlockDriverRecoveryDrain: Equatable {
  case serving
  case draining(inFlight: UInt32, retainedCompletions: UInt32)
  case drained
  /// The drained attachment was terminally removed rather than preserved for
  /// a replacement. This is exact lifecycle evidence, not a successful
  /// recovery boundary: recovery is meaningless after removal because no new
  /// epoch may be installed.
  case removed
  case endpointFault(lane: UInt32, half: BlockDriverRingHalf, fault: BlockDriverRingFault)
}

/// Why a replacement asynchronous ring attachment was refused.
/// `notDrained` leaves the old attachment stopped for further recovery.
/// `invalidEpoch` and `registrationChanged` are composition evidence: the
/// kernel restarts one device by advancing exactly one epoch under unchanged
/// registered hardware-queue geometry.
public enum BlockDriverReplacementRejection: Equatable {
  case notDrained
  case invalidEpoch
  case registrationChanged
  /// The old attachment was terminally removed. Removal and replacement are
  /// mutually exclusive endings of the same drain; a removed service must be
  /// dropped with its driver instance rather than revived under a new epoch.
  case removed
}

/// The driver-side recovery owner of one asynchronous multi-queue block
/// attachment.
///
/// `BlockDriverAsyncRingSet` is one epoch's fanout. This value is the narrow
/// lifecycle boundary that prevents a driver service from treating that
/// fanout as mutable ring state during restart. While serving, bounded drains
/// pass through with their caller's request budgets. Once `beginDrain` runs,
/// the same service entry point consumes no new request records even if its
/// caller still supplies a request budget; hardware completions already
/// accepted remain admissible through `finish` and recovery drains publish
/// their exactly-once completion records.
///
/// Drain completion is exact backend occupancy evidence, not a timeout and
/// not a scan of operation history: every in-flight token accepted by the
/// backend must have finished. Completion publication is retried while the
/// old rings are attached, but an unpublished retained completion is not a
/// replacement blocker because epoch advancement makes it stale and leaves
/// the scheduler free to replay the operation. Requests the old driver never
/// consumed — or consumed only into the one fixed ring-head hold and never
/// started on media — are not media loss: the kernel scheduler still owns
/// them as issued operations and replays them into the replacement epoch.
/// Only after `drained` may `installReplacement` exchange the fanout or
/// `finishRemoval` end the instance without replacement. The replacement
/// must serve the next epoch and the same hardware-queue count, the
/// data-plane reflection of the control plane's unchanged-shape rule.
/// Removal instead makes the drained lifecycle terminal: the service cannot
/// be revived and its later entry points touch no ring memory.
///
/// The value does not own ring memory, pair storage, slots or the media
/// backend. Those remain caller-pinned for the whole driver-instance epoch.
/// It also does not prove hardware reset or IOMMU revocation: the device
/// owner must compose those machine facts before installing replacement
/// rings, exactly as the kernel requires before replay. Serialize use with
/// the same device-owner serialization as the fanout and backend.
@safe
public struct BlockDriverAsyncService: ~Copyable {
  private var fanout: BlockDriverAsyncRingSet
  /// Latched endpoint-failure evidence for the current attachment. Every
  /// mutation of the private fanout passes through this service, and endpoint
  /// faults are terminal once latched, so the service can preserve exact
  /// evidence in fixed state instead of scanning lane memory on every query
  /// or after ring ownership has begun teardown.
  private var endpointFailure = false
  /// The lifecycle phase of the currently attached fanout.
  public private(set) var phase: BlockDriverServicePhase = .serving

  /// Start serving one fresh asynchronous fanout. Construction of the fanout
  /// has already validated lane positions, one epoch and caller-pinned slot
  /// geometry.
  public init(fanout: consuming BlockDriverAsyncRingSet) {
    self.fanout = fanout
  }

  /// The hardware-queue count of the current attachment.
  public var queueCount: UInt32 { fanout.queueCount }
  /// The uniform submission-slot depth of every hardware lane.
  public var queueDepth: UInt32 { fanout.queueDepth }
  /// The driver-instance epoch of the current attachment.
  public var epoch: UInt64 { fanout.epoch }
  /// Exact operations accepted by hardware but not yet finished.
  public var inFlightTotal: UInt32 { fanout.inFlightTotal }
  /// Exact completions retained behind old-ring capacity.
  public var retainedCompletionTotal: UInt32 { fanout.retainedCompletionTotal }
  /// Exact valid ring-head requests consumed behind full slots but never
  /// admitted to media. They are scheduler-owned rather than backend
  /// occupancy and therefore do not gate replacement: an epoch exchange
  /// drops them with the old fanout and the kernel replays the operations.
  public var unadmittedRequestTotal: UInt32 { fanout.unadmittedRequestTotal }
  /// Whether either endpoint of any lane has latched terminal wire evidence.
  /// This is fixed service evidence rather than a scan of the attached lanes,
  /// so it remains safe and constant-cost even after terminal removal.
  public var isFailed: Bool { endpointFailure }

  /// Noncommitting evidence that admission has stopped and backend occupancy
  /// is zero for device removal. This query deliberately touches no ring or
  /// slot memory and does not alter the lifecycle: the device owner can pass
  /// it as the kernel scheduler's drain proof, keep the driver retryable if
  /// that scheduler transition refuses recovery, and call `finishRemoval`
  /// only after the kernel side has made the same removal terminal. Unlike
  /// replacement recovery, completion-ring corruption or retained completion
  /// evidence is irrelevant here because the operations are being removed,
  /// not replayed under a replacement epoch. The property remains exact after
  /// removal because terminal removal implies the drain was already proved.
  public var isRemovalDrained: Bool {
    switch phase {
    case .serving:
      return false
    case .draining:
      return fanout.inFlightTotal == 0
    case .drained, .removed:
      return true
    }
  }

  /// Set polling mode on every attached lane. This is the fanout's boot or
  /// power-policy transition, proportional to hardware-queue count. After
  /// terminal removal it deliberately touches no endpoint memory: the device
  /// owner may be in the teardown window in which ring ownership is being
  /// revoked before this service value is dropped.
  public mutating func setBusy(_ value: Bool) {
    guard phase != .removed else { return }
    fanout.setBusy(value)
  }

  /// Report a hardware completion on the current attachment. Recovery never
  /// invalidates tokens already accepted by the backend, so completion reports
  /// remain exact while the instance is serving, draining or drained. After
  /// terminal removal no backend completion is meaningful evidence: false is
  /// returned without touching endpoint or slot memory. False is otherwise
  /// the pair's unknown, duplicate or wrong-lane backend-confusion evidence.
  @discardableResult
  public mutating func finish(lane: UInt32, token: UInt32, status: BlockStatus) -> Bool {
    guard phase != .removed else { return false }
    return fanout.finish(lane: lane, token: token, status: status)
  }

  /// Perform one bounded service turn. In `serving` this is exactly the
  /// fanout's asynchronous service drain. In `draining` and `drained` the
  /// fanout is entered through its completion-only boundary instead: no
  /// request budget is merely zeroed and the media-start closure is not
  /// carried underneath recovery at all, while retained completions are still
  /// retried. In `removed` the turn
  /// is inert and the fanout is not entered at all, because ring ownership may
  /// already be in the device owner's teardown path.
  @discardableResult
  public mutating func drain(
    laneBudget: UInt32, perLaneRequestBudget: UInt32, perLaneCompletionBudget: UInt32,
    operationBudget: UInt32,
    start: (borrowing BlockRequest, UInt32) -> BlockDriverAsyncStart
  ) -> BlockDriverFanoutDrain {
    guard phase != .removed else {
      return BlockDriverFanoutDrain(stop: .removed)
    }
    let drain: BlockDriverFanoutDrain
    if phase == .serving {
      drain = fanout.drain(
        laneBudget: laneBudget,
        perLaneRequestBudget: perLaneRequestBudget,
        perLaneCompletionBudget: perLaneCompletionBudget,
        operationBudget: operationBudget,
        start: start)
    } else {
      // Recovery service is not merely the ordinary boundary with zeroed
      // budgets: once admission has stopped, the media-start closure is not
      // carried into the fanout at all.
      drain = fanout.drainCompletions(
        laneBudget: laneBudget, perLaneCompletionBudget: perLaneCompletionBudget)
    }
    if case .endpointFault = drain.stop { endpointFailure = true }
    return drain
  }

  /// Publish retained exactly-once completions without consuming a request
  /// or starting media work. This is the completion-consumer wake path while
  /// the service is serving: the fanout is entered with request admission
  /// structurally absent rather than merely given a zero budget beside a live
  /// media-start closure. The method does not change lifecycle state; after
  /// `beginDrain`, ordinary service and `drainRecovery` remain the operations
  /// that establish replacement or removal evidence. After terminal removal it
  /// touches no endpoint memory and reports `.removed`.
  @discardableResult
  public mutating func drainCompletions(
    laneBudget: UInt32, perLaneCompletionBudget: UInt32
  ) -> BlockDriverFanoutDrain {
    guard phase != .removed else {
      return BlockDriverFanoutDrain(stop: .removed)
    }
    let drain = fanout.drainCompletions(
      laneBudget: laneBudget, perLaneCompletionBudget: perLaneCompletionBudget)
    if case .endpointFault = drain.stop { endpointFailure = true }
    return drain
  }

  /// Stop admitting new media work and begin the exact drain required before
  /// driver replacement or removal. Calling this again while already draining
  /// is harmless; recovery remains bounded by occupancy evidence rather than
  /// counting lifecycle calls.
  public mutating func beginDrain() {
    if phase == .serving { phase = .draining }
  }

  /// Publish retained completions without consuming new requests and report
  /// exact recovery occupancy. A drained attachment is idempotently reported
  /// drained. Every lane is eligible for completion publication subject to the
  /// caller's lane and per-lane budgets because recovery may have evidence
  /// anywhere in the fanout; ordinary per-record serving remains bounded by
  /// the round-robin fanout drain above.
  @discardableResult
  public mutating func drainRecovery(
    laneBudget: UInt32, perLaneCompletionBudget: UInt32
  ) -> BlockDriverRecoveryDrain {
    switch phase {
    case .serving:
      return .serving
    case .drained:
      return .drained
    case .removed:
      return .removed
    case .draining:
      break
    }

    let drain = fanout.drainCompletions(
      laneBudget: laneBudget, perLaneCompletionBudget: perLaneCompletionBudget)
    if case .endpointFault(let lane, let half, let fault) = drain.stop {
      endpointFailure = true
      return .endpointFault(lane: lane, half: half, fault: fault)
    }
    if fanout.inFlightTotal == 0 {
      phase = .drained
      return .drained
    }
    return .draining(
      inFlight: fanout.inFlightTotal,
      retainedCompletions: fanout.retainedCompletionTotal)
  }

  /// Terminally end this driver attachment for device removal. Removal must
  /// prove the same backend occupancy drain as replacement — every token
  /// hardware accepted has finished — but it must not be blocked by old-ring
  /// completion publication or terminal endpoint corruption. Those records
  /// belong to an epoch whose operations the kernel is about to finish as
  /// removed. This operation therefore uses the fixed in-flight occupancy
  /// witness directly: in `draining`, zero in-flight work is itself exact
  /// drain evidence and enters `removed`; nonzero occupancy is false retryable
  /// evidence. `serving` is always false because admission has not stopped.
  /// Once removed the service cannot be revived: later service turns touch no
  /// ring memory, hardware completions are refused as backend confusion and
  /// `installReplacement` reports `.removed`. Calling this again after removal
  /// is a harmless level-state retry.
  @discardableResult
  public mutating func finishRemoval() -> Bool {
    switch phase {
    case .removed:
      return true
    case .drained:
      phase = .removed
      return true
    case .draining:
      guard fanout.inFlightTotal == 0 else { return false }
      phase = .removed
      return true
    case .serving:
      return false
    }
  }

  /// Install the replacement attachment after exact backend-drain evidence.
  /// Completion records retained by the old fanout become dead stale evidence
  /// with the epoch exchange and are dropped with that fanout rather than
  /// forcing the new driver to acknowledge old media. The
  /// replacement must advance the epoch by one and preserve the registered
  /// hardware-queue count. On success the service returns to `serving` with
  /// the replacement fanout; the consumed old fanout no longer accepts media,
  /// and the caller keeps its ring and slot memory pinned until the device
  /// owner's reset/revocation proof says the old instance cannot touch it.
  @discardableResult
  public mutating func installReplacement(
    _ replacement: consuming BlockDriverAsyncRingSet
  ) -> BlockDriverReplacementRejection? {
    guard phase != .removed else { return .removed }
    guard phase == .drained else { return .notDrained }
    guard fanout.epoch != UInt64.max, replacement.epoch == fanout.epoch + 1 else {
      return .invalidEpoch
    }
    guard replacement.queueCount == fanout.queueCount,
      replacement.queueDepth == fanout.queueDepth
    else { return .registrationChanged }
    fanout = consume replacement
    endpointFailure = false
    phase = .serving
    return nil
  }
}
