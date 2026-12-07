import TarwinBlockWire
import TarwinIPC

/// The driver-side recovery owner of one synchronous multi-queue block
/// attachment.
///
/// A synchronous lane's media boundary finishes before the next request is
/// consumed, so it has no asynchronous hardware occupancy to wait for once
/// the device owner's serialization is honored. Recovery still has two real
/// ordering duties: admission must stop at a definite boundary, and retained
/// exactly-once completions must be retried while the old rings remain
/// attached. This value supplies those duties without letting media code
/// mutate live endpoint state.
///
/// While `serving`, bounded drains pass through to the fanout. After
/// `beginDrain`, the same entry point performs completion-only fanout drains
/// even if the caller still supplies request budgets. `drainRecovery` can
/// then reach `drained` immediately in occupancy terms: no token or media
/// operation remains outstanding outside the serialized service call.
/// Completion publication remains opportunistic rather than a replacement
/// blocker because epoch advancement makes an unpublished old-epoch record
/// stale and the kernel scheduler replays every operation it had not already
/// accepted as complete. Requests still sitting in the old rings are likewise
/// scheduler-owned issued work, never driver loss.
///
/// Replacement is admitted only after `drained`, only at the next epoch and
/// only with unchanged registered hardware-queue count and per-queue depth.
/// Removal is the other terminal end of the same drain: `finishRemoval`
/// makes the service permanently inert, so teardown cannot accidentally
/// revive a removed instance by installing a replacement or touching ring
/// memory whose ownership is being revoked.
/// The depth comparison is metadata rather than slot evidence for synchronous
/// lanes, but it is still control-plane geometry: a replacement cannot use a
/// synchronous media boundary to redefine how much admission the registered
/// device shape promised. Ring mappings, pair storage and media backend
/// ownership remain caller-pinned; reset and IOMMU revocation are the device
/// owner's adjacent machine proof, exactly as for asynchronous hardware.
@safe
public struct BlockDriverSyncService: ~Copyable {
  private var fanout: BlockDriverRingSet
  /// Latched endpoint-failure evidence for the current attachment. Every
  /// mutation of the private fanout passes through this service and endpoint
  /// faults are terminal, so exact evidence stays fixed-cost instead of
  /// scanning lane memory on every query or after teardown has begun.
  private var endpointFailure = false
  /// The lifecycle phase of the currently attached fanout.
  public private(set) var phase: BlockDriverServicePhase = .serving

  /// Start serving one fresh synchronous fanout. Construction of the fanout
  /// has already validated lane positions, one epoch and nonzero registered
  /// queue geometry.
  public init(fanout: consuming BlockDriverRingSet) {
    self.fanout = fanout
  }

  /// The hardware-queue count of the current attachment.
  public var queueCount: UInt32 { fanout.queueCount }
  /// The registered per-hardware-queue admission depth of the current
  /// attachment.
  public var queueDepth: UInt32 { fanout.queueDepth }
  /// The driver-instance epoch of the current attachment.
  public var epoch: UInt64 { fanout.epoch }
  /// Whether any lane retains completion evidence not yet on its wire.
  public var hasPendingCompletion: Bool { fanout.hasPendingCompletion }
  /// Whether either endpoint of any lane has latched terminal wire evidence.
  /// This is fixed service evidence rather than a scan of attached lanes, so
  /// it remains safe and constant-cost even after terminal removal.
  public var isFailed: Bool { endpointFailure }

  /// Noncommitting evidence that admission has stopped for device removal.
  /// A synchronous backend has no asynchronous occupancy once its serialized
  /// service call returns, so `draining` is already exact zero-occupancy
  /// evidence. The query touches no ring memory and does not alter the
  /// lifecycle: the device owner can pass it as the kernel scheduler's drain
  /// proof, keep the driver retryable if that scheduler transition refuses
  /// recovery, and call `finishRemoval` only after the kernel side has made
  /// the same removal terminal. Completion-ring corruption or retained
  /// completion evidence is irrelevant because the operations are being
  /// removed rather than replayed under a replacement epoch.
  public var isRemovalDrained: Bool { phase != .serving }

  /// Set polling mode on every attached lane. This boot or power-policy
  /// transition is proportional to hardware-queue count; record drains are
  /// not.
  public mutating func setBusy(_ value: Bool) {
    guard phase != .removed else { return }
    fanout.setBusy(value)
  }

  /// Perform one bounded service turn. In `serving` this is exactly the
  /// fanout's media-service drain. In `draining` and `drained` request
  /// budgets are ignored as admission evidence and no request ring is
  /// consumed; the turn becomes the fanout's bounded completion-only drain
  /// so recovery can still publish exactly-once replies while media admission
  /// is stopped.
  @discardableResult
  public mutating func drain(
    laneBudget: UInt32, perLaneBudget: UInt32, operationBudget: UInt32,
    serve: (borrowing BlockRequest) -> BlockStatus
  ) -> BlockDriverFanoutDrain {
    guard phase != .removed else {
      return BlockDriverFanoutDrain(stop: .removed)
    }
    let drain: BlockDriverFanoutDrain
    if phase == .serving {
      drain = fanout.drain(
        laneBudget: laneBudget, perLaneBudget: perLaneBudget,
        operationBudget: operationBudget, serve: serve)
    } else {
      drain = fanout.drainCompletions(laneBudget: laneBudget)
    }
    if case .endpointFault = drain.stop { endpointFailure = true }
    return drain
  }

  /// Publish retained exactly-once completions without consuming a request
  /// or starting media work. This is the completion-consumer wake path while
  /// the service is still serving: unlike the asynchronous fanout, a zero
  /// synchronous request budget is a hard boundary that visits no lane at
  /// all, so completion backpressure needs this explicit turn. The method is
  /// also safe after draining begins and deliberately does not change the
  /// lifecycle phase; `drainRecovery` remains the operation that reports the
  /// replacement boundary.
  @discardableResult
  public mutating func drainCompletions(laneBudget: UInt32) -> BlockDriverFanoutDrain {
    guard phase != .removed else {
      return BlockDriverFanoutDrain(stop: .removed)
    }
    let drain = fanout.drainCompletions(laneBudget: laneBudget)
    if case .endpointFault = drain.stop { endpointFailure = true }
    return drain
  }

  /// Stop admitting new media work. Calling this again while already draining
  /// is harmless; recovery is occupancy evidence, not a count of lifecycle
  /// calls.
  public mutating func beginDrain() {
    if phase == .serving { phase = .draining }
  }

  /// Publish retained completions without consuming requests and report the
  /// recovery boundary. A synchronous backend has no asynchronous occupancy
  /// once its serialized service call returns, so successful bounded completion
  /// publication immediately establishes `drained`. Full completion rings do
  /// not contradict that state: their retained records become stale at epoch
  /// exchange and never block scheduler replay.
  @discardableResult
  public mutating func drainRecovery(laneBudget: UInt32) -> BlockDriverRecoveryDrain {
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

    let drain = fanout.drainCompletions(laneBudget: laneBudget)
    if case .endpointFault(let lane, let half, let fault) = drain.stop {
      endpointFailure = true
      return .endpointFault(lane: lane, half: half, fault: fault)
    }
    phase = .drained
    return .drained
  }

  /// Terminally end this driver attachment for device removal. Admission
  /// must have stopped first, but a synchronous backend has no asynchronous
  /// token occupancy once its serialized service call returns. In `draining`
  /// zero backend occupancy is therefore already exact; removal must not be
  /// blocked by old-ring completion publication or endpoint corruption because
  /// the kernel is about to finish the epoch's operations as removed. Once
  /// removed the service is permanently inert: drains touch no ring memory,
  /// `finishRemoval` is an idempotent level-state retry and replacement is
  /// refused as `.removed`.
  @discardableResult
  public mutating func finishRemoval() -> Bool {
    switch phase {
    case .removed:
      return true
    case .drained, .draining:
      phase = .removed
      return true
    case .serving:
      return false
    }
  }

  /// Install the replacement attachment after the synchronous drain boundary.
  /// Old retained completions become dead stale evidence with the epoch
  /// exchange and are dropped with the old fanout rather than forcing the new
  /// driver to acknowledge old media. The replacement must advance the epoch
  /// by exactly one and preserve the registered queue count and depth. On
  /// success the service returns to `serving`; the caller keeps old ring and
  /// pair memory pinned until reset and revocation evidence says the old
  /// instance cannot touch it.
  @discardableResult
  public mutating func installReplacement(
    _ replacement: consuming BlockDriverRingSet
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
