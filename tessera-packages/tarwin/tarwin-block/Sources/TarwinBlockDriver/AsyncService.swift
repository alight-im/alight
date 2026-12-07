import TarwinBlockWire
import TarwinIPC

/// The lifecycle phase of one asynchronous driver data-plane attachment.
///
/// `serving` admits new work from the currently attached rings. `draining`
/// admits no new media work while hardware finishes operations already
/// accepted and their exact completions reach the old kernel rings.
/// `drained` is the only state in which a replacement attachment may be
/// installed; it is terminal for the old attachment rather than a second
/// serving state.
public enum BlockDriverServicePhase: Equatable {
  case serving
  case draining
  case drained
}

/// The result of one bounded recovery drain.
///
/// `draining` carries exact occupancy evidence: operations hardware has not
/// finished plus media completions still retained because the old completion
/// rings lacked capacity. Only the in-flight count gates drain completion.
/// Retained completions are opportunistically published while the old epoch
/// remains attached, but they do not have to reach the wire before restart:
/// once the kernel advances the epoch their records are stale and the
/// scheduler replays any operation they had not already completed.
/// `endpointFault` means the old shared-memory endpoint contract is corrupt.
public enum BlockDriverRecoveryDrain: Equatable {
  case serving
  case draining(inFlight: UInt32, retainedCompletions: UInt32)
  case drained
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
/// consumed stay in
/// the old request rings and are not media loss: the kernel scheduler still
/// owns them as issued operations and replays them into the replacement
/// epoch. Only after `drained` may `installReplacement` exchange the fanout.
/// The replacement must serve the next epoch and the same hardware-queue
/// count, the data-plane reflection of the control plane's unchanged-shape
/// rule.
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
  public var isFailed: Bool { fanout.isFailed }

  /// Set polling mode on every attached lane. This is the fanout's boot or
  /// power-policy transition, proportional to hardware-queue count.
  public mutating func setBusy(_ value: Bool) {
    fanout.setBusy(value)
  }

  /// Report a hardware completion on the current attachment. Recovery never
  /// invalidates tokens already accepted by the backend, so completion reports
  /// remain exact in every phase. False is the pair's unknown, duplicate or
  /// wrong-lane backend-confusion evidence.
  @discardableResult
  public mutating func finish(lane: UInt32, token: UInt32, status: BlockStatus) -> Bool {
    fanout.finish(lane: lane, token: token, status: status)
  }

  /// Perform one bounded service turn. In `serving` this is exactly the
  /// fanout's asynchronous service drain. In `draining` and `drained` the
  /// request budget is forced to zero before the fanout is entered, so a
  /// caller cannot accidentally admit new media work behind the recovery
  /// boundary; retained completions are still retried.
  @discardableResult
  public mutating func drain(
    laneBudget: UInt32, perLaneRequestBudget: UInt32, perLaneCompletionBudget: UInt32,
    operationBudget: UInt32,
    start: (borrowing BlockRequest, UInt32) -> BlockDriverAsyncStart
  ) -> BlockDriverFanoutDrain {
    let admitting = phase == .serving
    return fanout.drain(
      laneBudget: laneBudget,
      perLaneRequestBudget: admitting ? perLaneRequestBudget : 0,
      perLaneCompletionBudget: perLaneCompletionBudget,
      operationBudget: admitting ? operationBudget : 0,
      start: start)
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
    case .draining:
      break
    }

    let drain = fanout.drain(
      laneBudget: laneBudget,
      perLaneRequestBudget: 0,
      perLaneCompletionBudget: perLaneCompletionBudget,
      operationBudget: 0
    ) { _, _ in
      // Request admission is zero in recovery, so this boundary is
      // unreachable. A definitive terminal answer is still the only honest
      // value a mistaken future call could produce.
      .completed(.media)
    }
    if case .endpointFault(let lane, let half, let fault) = drain.stop {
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
    guard phase == .drained else { return .notDrained }
    guard fanout.epoch != UInt64.max, replacement.epoch == fanout.epoch + 1 else {
      return .invalidEpoch
    }
    guard replacement.queueCount == fanout.queueCount,
      replacement.queueDepth == fanout.queueDepth
    else { return .registrationChanged }
    fanout = consume replacement
    phase = .serving
    return nil
  }
}
