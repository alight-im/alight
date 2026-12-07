import TarwinBlockWire
import TarwinDevice
import TarwinIPC

/// Why a bounded multi-queue driver service turn stopped. `turnComplete`
/// means the caller's lane bound allowed every hardware queue to be visited
/// once in this round-robin pass; it does not mean every lane was idle.
/// `laneBudget` means more queues remain unvisited and the next call resumes
/// at the next lane. `operationBudget` means the caller's total newly
/// consumed request-record budget was spent. `endpointFault` carries exact
/// lane, ring-half and endpoint evidence whose shared-memory cursors can no
/// longer be interpreted. `removed` is never produced by the fanout itself:
/// a lifecycle service uses it to report that terminal device removal made
/// the turn inert before any endpoint memory was touched, distinguishing that
/// exact state from a successful round-robin visit.
public enum BlockDriverFanoutStop: Equatable {
  case turnComplete, laneBudget, operationBudget, removed
  case endpointFault(lane: UInt32, half: BlockDriverRingHalf, fault: BlockDriverRingFault)
}

/// The exact accounting of one bounded multi-queue driver service turn.
/// Counts aggregate the canonical per-lane `BlockDriverRingDrain` evidence:
/// `requests` is every consumed request record including malformed ones,
/// `served` is valid requests whose media closure ran exactly once,
/// `malformed` is consumed records without trusted identity, and
/// `completions` is completion records transferred to kernel rings.
/// `lanesVisited` is the fanout cost independent of media bytes.
/// `completionCapacityLanes` counts lanes that retained exactly one terminal
/// completion because their completion consumer was full; those lanes do not
/// prevent other lanes from being served in the same turn.
/// `pendingCompletionLanes` is the number of lanes still holding retained
/// completion evidence when the turn ended.
public struct BlockDriverFanoutDrain: Equatable {
  public let requests: UInt32
  public let served: UInt32
  public let malformed: UInt32
  public let completions: UInt32
  public let lanesVisited: UInt32
  public let completionCapacityLanes: UInt32
  /// Lanes whose fixed operation storage was full when the turn reached them.
  /// Slot pressure is ordinary lane-local admission backpressure: valid work
  /// is not started on media without a hardware submission resource. An
  /// asynchronous lane may hold exactly one consumed ring-head copy in fixed
  /// handoff state; synchronous lanes never report this evidence.
  public let slotCapacityLanes: UInt32
  public let pendingCompletionLanes: UInt32
  public let notifyRequestPeer: Bool
  public let notifyCompletionPeer: Bool
  public let stop: BlockDriverFanoutStop

  public init(
    requests: UInt32 = 0, served: UInt32 = 0, malformed: UInt32 = 0,
    completions: UInt32 = 0, lanesVisited: UInt32 = 0,
    completionCapacityLanes: UInt32 = 0, slotCapacityLanes: UInt32 = 0,
    pendingCompletionLanes: UInt32 = 0,
    notifyRequestPeer: Bool = false, notifyCompletionPeer: Bool = false,
    stop: BlockDriverFanoutStop
  ) {
    self.requests = requests
    self.served = served
    self.malformed = malformed
    self.completions = completions
    self.lanesVisited = lanesVisited
    self.completionCapacityLanes = completionCapacityLanes
    self.slotCapacityLanes = slotCapacityLanes
    self.pendingCompletionLanes = pendingCompletionLanes
    self.notifyRequestPeer = notifyRequestPeer
    self.notifyCompletionPeer = notifyCompletionPeer
    self.stop = stop
  }
}

/// The fixed multi-queue driver attachment of one block device epoch.
///
/// Section 20.1 gives a device one A.4 request/completion ring pair for each
/// hardware queue. `BlockDriverRingPair` owns exactly-once media/completion
/// evidence on one lane; this value makes the set one driver attachment rather
/// than a bag of independently serviced endpoints. It stores no ring bytes and
/// no operation history: the caller keeps every pair in pinned storage for the
/// driver-instance lifetime, in hardware-queue order. Its only fanout state is
/// the persistent round-robin lane cursor.
///
/// Service is bounded in three dimensions. At most `laneBudget` lanes are
/// visited, at most `perLaneBudget` new request records are consumed on one
/// lane, and at most `operationBudget` new request records are consumed in
/// total. Each lane may additionally retry its one already terminal retained
/// completion before admitting new media work; that is fixed per visited lane
/// and does not consume the new-request budget. Completion backpressure or an
/// idle lane never starves the others. Endpoint corruption stops the turn with
/// exact evidence because other bytes in that driver instance's shared memory
/// can no longer be interpreted confidently.
///
/// The media closure is the same backend boundary as the single-lane pair: it
/// receives a private validated request and returns only status. Completion
/// identity remains constructed by the lane owner from the request, so media
/// code cannot acknowledge the wrong queue, epoch or scheduler operation.
/// Serialize concurrent use outside this type, as with the endpoints it owns.
@safe
public struct BlockDriverRingSet: ~Copyable {
  /// Number of hardware queues, equal to the number of pinned lane pairs.
  public let queueCount: UInt32
  /// The one driver-instance epoch served by every lane. Replacement uses a
  /// fresh epoch and fresh pinned pairs rather than mutating this attachment.
  public let epoch: UInt64
  /// The registered per-hardware-queue admission depth this driver instance
  /// declared. Synchronous lanes do not use it as slot storage — their media
  /// boundary completes before the next request is consumed — but it remains
  /// immutable registered geometry so replacement cannot silently narrow or
  /// widen the control-plane shape beneath the scheduler.
  public let queueDepth: UInt32
  private let pairs: UnsafeMutableBufferPointer<BlockDriverRingPair>
  private var nextLane: UInt32 = 0
  /// Exact number of lanes retaining terminal completion evidence. The count
  /// is established once while the fanout is constructed and then maintained
  /// from the before/after state of each visited lane. Keeping it incremental
  /// is what lets a bounded service turn cost the lanes it visits rather than
  /// every hardware queue attached to the device.
  private var retainedCompletionCount: UInt32 = 0

  /// Initialize one lane in fresh uninitialized pinned pair storage. The
  /// storage must not already contain a live pair at `index`; initialization
  /// is a driver-composition placement operation, never a reset of live
  /// endpoint state. False means the index, queue position, epoch or ring
  /// mapping was invalid and nothing was initialized.
  @discardableResult
  public static func initializePair(
    at index: Int, into pairs: UnsafeMutableBufferPointer<BlockDriverRingPair>,
    queue: UInt32, epoch: UInt64, mapping: borrowing IoRingMapping
  ) -> Bool {
    guard index >= 0, index < pairs.count,
      UInt32(index) == queue,
      let pair = BlockDriverRingPair(queue: queue, epoch: epoch, mapping: mapping)
    else { return false }
    unsafe pairs.initializeElement(at: index, to: pair)
    return true
  }

  /// Construct the fanout owner over pinned, initialized pairs in exact
  /// hardware-queue order. Nil when the shape is empty, the epoch or declared
  /// per-queue depth is zero, the pair count does not equal `queueCount`, a
  /// pair's queue is not its position, or lanes disagree about the driver
  /// epoch. The pairs remain owned by the caller; this value is their
  /// serialized fanout cursor owner, not a second owner of ring memory.
  public init?(
    queueCount: UInt32, queueDepth: UInt32, epoch: UInt64,
    pairs: UnsafeMutableBufferPointer<BlockDriverRingPair>
  ) {
    guard queueCount != 0, queueDepth != 0, epoch != 0,
      UInt64(queueCount) == UInt64(pairs.count)
    else { return nil }
    var retained: UInt32 = 0
    for index in pairs.indices {
      guard unsafe pairs[index].queue == UInt32(index), unsafe pairs[index].epoch == epoch
      else { return nil }
      if unsafe pairs[index].hasPendingCompletion { retained += 1 }
    }
    self.queueCount = queueCount
    self.epoch = epoch
    self.queueDepth = queueDepth
    unsafe self.pairs = pairs
    retainedCompletionCount = retained
  }

  /// Construct the fanout owner directly from the registered control-plane
  /// queue shape. This is the production spelling: the driver does not
  /// transcribe `queueCount` into a second value that can disagree with the
  /// registration it published. Pair position and epoch validation remain the
  /// same as `init(queueCount:queueDepth:epoch:pairs:)`.
  public init?(
    registration: BlockDeviceRegistration, epoch: UInt64,
    pairs: UnsafeMutableBufferPointer<BlockDriverRingPair>
  ) {
    self.init(
      queueCount: registration.queueCount, queueDepth: registration.queueDepth,
      epoch: epoch, pairs: pairs)
  }

  /// Whether any lane retains terminal completion evidence not yet on its
  /// wire. The count is maintained incrementally, so this wake/composition
  /// query costs one comparison rather than a scan of the attached queues.
  public var hasPendingCompletion: Bool { retainedCompletionCount != 0 }

  /// Whether any lane has latched terminal endpoint evidence. The driver
  /// owner normally treats the whole instance as failed at that point even
  /// though unaffected lane endpoints remain mechanically readable.
  public var isFailed: Bool {
    for index in pairs.indices where unsafe pairs[index].isFailed { return true }
    return false
  }

  /// Set polling mode on every lane. This boot or power-policy transition is
  /// deliberately proportional to the hardware-queue count; per-record drains
  /// are not.
  public mutating func setBusy(_ value: Bool) {
    for index in pairs.indices { unsafe pairs[index].setBusy(value) }
  }

  private mutating func drainLane(
    _ lane: UInt32, budget: UInt32, serve: (borrowing BlockRequest) -> BlockStatus
  ) -> BlockDriverRingDrain {
    unsafe pairs[Int(lane)].drain(budget: budget, serve: serve)
  }

  /// Perform one bounded round-robin completion-only turn. This is the
  /// recovery and backpressure counterpart of `drain`: no request ring is
  /// consumed and no media work starts, but every visited lane retries the
  /// one terminal completion it may be retaining behind kernel completion
  /// capacity. The same persistent lane cursor is used, so completion-only
  /// recovery cannot make one full lane the permanent head of the fanout and
  /// the next media-service turn resumes where this turn stopped.
  ///
  /// At most `laneBudget` lanes are visited. The result preserves exact wire
  /// and endpoint evidence in the canonical fanout accounting: transferred
  /// completion records, lanes still full, peer-notification obligation and
  /// the first lane whose completion endpoint is terminally corrupt.
  @discardableResult
  public mutating func drainCompletions(laneBudget: UInt32) -> BlockDriverFanoutDrain {
    var completions: UInt32 = 0
    var lanesVisited: UInt32 = 0
    var completionCapacityLanes: UInt32 = 0
    var notifyCompletionPeer = false
    var lane = nextLane

    while lanesVisited < laneBudget, lanesVisited < queueCount {
      let hadPendingCompletion = unsafe pairs[Int(lane)].hasPendingCompletion
      let laneDrain = unsafe pairs[Int(lane)].publishPendingCompletion()
      if hadPendingCompletion != laneDrain.hasPendingCompletion {
        if laneDrain.hasPendingCompletion {
          retainedCompletionCount += 1
        } else {
          retainedCompletionCount -= 1
        }
      }
      lanesVisited += 1
      completions += laneDrain.completions
      notifyCompletionPeer = notifyCompletionPeer || laneDrain.notifyCompletionPeer
      if laneDrain.stop == .completionCapacity { completionCapacityLanes += 1 }
      if case .endpointFault(let half, let fault) = laneDrain.stop {
        nextLane = lane + 1 == queueCount ? 0 : lane + 1
        return BlockDriverFanoutDrain(
          completions: completions, lanesVisited: lanesVisited,
          completionCapacityLanes: completionCapacityLanes,
          pendingCompletionLanes: retainedCompletionCount,
          notifyCompletionPeer: notifyCompletionPeer,
          stop: .endpointFault(lane: lane, half: half, fault: fault))
      }
      lane = lane + 1 == queueCount ? 0 : lane + 1
    }
    nextLane = lane

    let stop: BlockDriverFanoutStop =
      lanesVisited >= laneBudget && laneBudget < queueCount ? .laneBudget : .turnComplete
    return BlockDriverFanoutDrain(
      completions: completions, lanesVisited: lanesVisited,
      completionCapacityLanes: completionCapacityLanes,
      pendingCompletionLanes: retainedCompletionCount,
      notifyCompletionPeer: notifyCompletionPeer,
      stop: stop)
  }

  /// Perform one bounded round-robin media service turn. The next call resumes
  /// after the last visited lane, so a continually busy lane cannot become the
  /// permanent head of the fanout. New-request budgets count consumed request
  /// records, including malformed records that are consumed without media
  /// service. Completion retry for a previously served operation is fixed
  /// exactly-once evidence and is always attempted before new media work on
  /// its lane when that lane's new-request budget is nonzero. When recovery
  /// must make completion progress without admitting any media work, use
  /// `drainCompletions` rather than a zero operation budget here: zero is a
  /// hard admission boundary and consumes no ring state at all.
  @discardableResult
  public mutating func drain(
    laneBudget: UInt32, perLaneBudget: UInt32, operationBudget: UInt32,
    serve: (borrowing BlockRequest) -> BlockStatus
  ) -> BlockDriverFanoutDrain {
    var requests: UInt32 = 0
    var served: UInt32 = 0
    var malformed: UInt32 = 0
    var completions: UInt32 = 0
    var lanesVisited: UInt32 = 0
    var completionCapacityLanes: UInt32 = 0
    var notifyRequestPeer = false
    var notifyCompletionPeer = false
    var lane = nextLane

    while lanesVisited < laneBudget, lanesVisited < queueCount, requests < operationBudget {
      let remaining = operationBudget - requests
      let hadPendingCompletion = unsafe pairs[Int(lane)].hasPendingCompletion
      let laneDrain = drainLane(lane, budget: min(perLaneBudget, remaining), serve: serve)
      if hadPendingCompletion != laneDrain.hasPendingCompletion {
        if laneDrain.hasPendingCompletion {
          retainedCompletionCount += 1
        } else {
          retainedCompletionCount -= 1
        }
      }
      lanesVisited += 1
      requests += laneDrain.requests
      served += laneDrain.served
      malformed += laneDrain.malformed
      completions += laneDrain.completions
      notifyRequestPeer = notifyRequestPeer || laneDrain.notifyRequestPeer
      notifyCompletionPeer = notifyCompletionPeer || laneDrain.notifyCompletionPeer
      if laneDrain.stop == .completionCapacity { completionCapacityLanes += 1 }
      if case .endpointFault(let half, let fault) = laneDrain.stop {
        nextLane = lane + 1 == queueCount ? 0 : lane + 1
        return BlockDriverFanoutDrain(
          requests: requests, served: served, malformed: malformed,
          completions: completions, lanesVisited: lanesVisited,
          completionCapacityLanes: completionCapacityLanes,
          pendingCompletionLanes: pendingCompletionCount(),
          notifyRequestPeer: notifyRequestPeer,
          notifyCompletionPeer: notifyCompletionPeer,
          stop: .endpointFault(lane: lane, half: half, fault: fault))
      }
      lane = lane + 1 == queueCount ? 0 : lane + 1
    }
    nextLane = lane

    let stop: BlockDriverFanoutStop
    if requests >= operationBudget {
      stop = .operationBudget
    } else if lanesVisited >= laneBudget && laneBudget < queueCount {
      stop = .laneBudget
    } else {
      stop = .turnComplete
    }
    return BlockDriverFanoutDrain(
      requests: requests, served: served, malformed: malformed,
      completions: completions, lanesVisited: lanesVisited,
      completionCapacityLanes: completionCapacityLanes,
      pendingCompletionLanes: pendingCompletionCount(),
      notifyRequestPeer: notifyRequestPeer,
      notifyCompletionPeer: notifyCompletionPeer,
      stop: stop)
  }

  private func pendingCompletionCount() -> UInt32 { retainedCompletionCount }
}
