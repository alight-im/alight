import TarwinBlockWire
import TarwinDevice
import TarwinIPC

/// The fixed multi-queue driver attachment of one asynchronous block device
/// epoch.
///
/// `BlockDriverAsyncRingPair` owns slot admission, token uniqueness and
/// exactly-once completion evidence on one hardware queue. This value makes
/// the set of lanes one driver attachment rather than a bag of independently
/// serviced endpoints, the asynchronous counterpart of `BlockDriverRingSet`.
/// It stores no ring bytes and no operation history: the caller keeps every
/// pair and every slot slab in pinned storage for the driver-instance
/// lifetime, in hardware-queue order. Its only fanout state is the persistent
/// round-robin lane cursor and the incremental count of retained completion
/// evidence, so a bounded service turn costs the lanes it visits rather than
/// every hardware queue attached to the device.
///
/// Service is bounded in four dimensions. At most `laneBudget` lanes are
/// visited, at most `perLaneRequestBudget` new request records are consumed
/// on one lane, at most `perLaneCompletionBudget` completion records are
/// published on one lane, and at most `operationBudget` new request records
/// are consumed in total. A zero operation budget is therefore a valid
/// completion-only service turn: it admits no further request records but
/// still visits the bounded lanes for exactly-once completion publication.
/// Slot pressure, completion backpressure and idle lanes are lane-local
/// evidence: none of them starves the other lanes.
/// Endpoint corruption stops the turn with exact lane, ring-half and endpoint
/// evidence because other bytes in that driver instance's shared memory can
/// no longer be interpreted confidently.
///
/// Hardware completion reports arrive through `finish(lane:token:status:)`,
/// which forwards the token to exactly the lane the device owner binds the
/// hardware queue to. A completion interrupt carries no request identity the
/// driver could confuse across lanes; the lane pair validates the token
/// against its own slots. Serialize concurrent use outside this type, as with
/// the pairs it owns.
@safe
public struct BlockDriverAsyncRingSet: ~Copyable {
  /// Number of hardware queues, equal to the number of pinned lane pairs.
  public let queueCount: UInt32
  /// The one driver-instance epoch served by every lane. Replacement uses a
  /// fresh epoch and fresh pinned pairs rather than mutating this attachment.
  public let epoch: UInt64
  /// The uniform caller-pinned submission-slot depth of every hardware lane.
  /// Registration describes one per-queue depth, so a fanout with unequal
  /// lane depths cannot faithfully represent a block device's registered
  /// shape.
  public let queueDepth: UInt32
  private let pairs: UnsafeMutableBufferPointer<BlockDriverAsyncRingPair>
  private var nextLane: UInt32 = 0
  /// Exact total of completion evidence retained across every lane, maintained
  /// incrementally from the before/after counts of each visited lane and each
  /// accepted hardware finish. Keeping it incremental is what lets the
  /// wake/composition query and the drain accounting avoid scanning lanes the
  /// turn never visited.
  public private(set) var retainedCompletionTotal: UInt32 = 0
  /// Exact total of operations hardware has accepted but not yet finished.
  /// Recovery uses this together with retained completion evidence as the
  /// backend-drain witness; maintaining it incrementally keeps bounded service
  /// independent of the attached hardware-queue count.
  public private(set) var inFlightTotal: UInt32 = 0
  /// Exact number of lanes with retained completion evidence. This is the
  /// accounting behind `pendingCompletionLanes` and is never recomputed by
  /// scanning queues during a record drain.
  private var retainedCompletionLaneTotal: UInt32 = 0
  /// Exact total of valid ring-head requests consumed behind full lane slots
  /// but not yet admitted to media. These are not backend occupancy and do
  /// not gate recovery; the count exists so bounded service evidence remains
  /// exact without scanning attached lanes.
  public private(set) var unadmittedRequestTotal: UInt32 = 0

  /// Initialize one lane in fresh uninitialized pinned pair storage. The
  /// storage must not already contain a live pair at `index`; initialization
  /// is a driver-composition placement operation, never a reset of live
  /// endpoint state. `slots` is the lane's caller-pinned operation storage,
  /// normally sized to the registered hardware queue depth. False means the
  /// index, queue position, epoch, ring mapping or slot shape was invalid and
  /// nothing was initialized.
  @discardableResult
  public static func initializePair(
    at index: Int, into pairs: UnsafeMutableBufferPointer<BlockDriverAsyncRingPair>,
    queue: UInt32, epoch: UInt64, mapping: borrowing IoRingMapping,
    slots: UnsafeMutableBufferPointer<BlockDriverAsyncSlot>
  ) -> Bool {
    guard index >= 0, index < pairs.count,
      UInt32(index) == queue,
      let pair = BlockDriverAsyncRingPair(queue: queue, epoch: epoch, mapping: mapping, slots: slots)
    else { return false }
    unsafe pairs.initializeElement(at: index, to: pair)
    return true
  }

  /// Construct the fanout owner over pinned, initialized pairs in exact
  /// hardware-queue order. Nil when the shape is empty, the epoch is zero,
  /// the pair count does not equal `queueCount`, a pair's queue is not its
  /// position, lane depths differ, or lanes disagree about the driver epoch.
  /// The pairs remain
  /// owned by the caller; this value is their serialized fanout cursor owner,
  /// not a second owner of ring memory or slot storage.
  public init?(
    queueCount: UInt32, epoch: UInt64,
    pairs: UnsafeMutableBufferPointer<BlockDriverAsyncRingPair>
  ) {
    guard queueCount != 0, epoch != 0, UInt64(queueCount) == UInt64(pairs.count)
    else { return nil }
    var retained: UInt32 = 0
    var retainedLanes: UInt32 = 0
    var inFlight: UInt32 = 0
    var unadmitted: UInt32 = 0
    let depth = unsafe pairs[0].depth
    for index in pairs.indices {
      guard unsafe pairs[index].queue == UInt32(index), unsafe pairs[index].epoch == epoch,
        unsafe pairs[index].depth == depth
      else { return nil }
      retained += unsafe pairs[index].retainedCompletionCount
      if unsafe pairs[index].hasPendingCompletion { retainedLanes += 1 }
      if unsafe pairs[index].hasUnadmittedRequest { unadmitted += 1 }
      inFlight += unsafe pairs[index].inFlightCount
    }
    self.queueCount = queueCount
    self.epoch = epoch
    queueDepth = depth
    unsafe self.pairs = pairs
    retainedCompletionTotal = retained
    retainedCompletionLaneTotal = retainedLanes
    inFlightTotal = inFlight
    unadmittedRequestTotal = unadmitted
  }

  /// Construct the fanout owner directly from the registered control-plane
  /// queue shape. This is the production spelling: the driver does not
  /// transcribe `queueCount` into a second value that can disagree with the
  /// registration it published. Pair position and epoch validation remain the
  /// same as `init(queueCount:epoch:pairs:)`.
  public init?(
    registration: BlockDeviceRegistration, epoch: UInt64,
    pairs: UnsafeMutableBufferPointer<BlockDriverAsyncRingPair>
  ) {
    guard let fanout = BlockDriverAsyncRingSet(
      queueCount: registration.queueCount, epoch: epoch, pairs: pairs),
      fanout.queueDepth == registration.queueDepth
    else { return nil }
    self = fanout
  }

  /// Whether any lane retains completion evidence not yet on its wire. The
  /// count is maintained incrementally, so this wake/composition query costs
  /// one comparison rather than a scan of the attached hardware queues.
  public var hasPendingCompletion: Bool { retainedCompletionTotal != 0 }

  /// Whether any lane has latched terminal endpoint evidence. The driver
  /// owner normally treats the whole instance as failed at that point even
  /// though unaffected lane endpoints remain mechanically readable. This boot
  /// or teardown query is deliberately proportional to the hardware-queue
  /// count; per-record drains are not.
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

  /// Report the hardware completion of one previously accepted token on one
  /// lane. False is exact evidence that the lane or the backend is confused:
  /// the lane is outside the fanout, or the pair refused the token as unknown,
  /// never accepted or already completed. The retained-completion total is
  /// maintained here so completion interrupts do not have to be followed by a
  /// fanout drain before the wake query becomes true.
  @discardableResult
  public mutating func finish(lane: UInt32, token: UInt32, status: BlockStatus) -> Bool {
    guard lane < queueCount else { return false }
    let beforeRetained = unsafe pairs[Int(lane)].retainedCompletionCount
    let beforeInFlight = unsafe pairs[Int(lane)].inFlightCount
    guard unsafe pairs[Int(lane)].finish(token: token, status: status) else { return false }
    let afterRetained = unsafe pairs[Int(lane)].retainedCompletionCount
    let afterInFlight = unsafe pairs[Int(lane)].inFlightCount
    if afterRetained >= beforeRetained {
      retainedCompletionTotal += afterRetained - beforeRetained
    } else {
      retainedCompletionTotal -= beforeRetained - afterRetained
    }
    if beforeRetained == 0, afterRetained != 0 { retainedCompletionLaneTotal += 1 }
    if beforeInFlight >= afterInFlight {
      inFlightTotal -= beforeInFlight - afterInFlight
    } else {
      inFlightTotal += afterInFlight - beforeInFlight
    }
    return true
  }

  /// Publish retained completions without consuming a request record or
  /// starting media work. This is the explicit completion-consumer wake path:
  /// the media-start boundary is not even presented to the fanout, so a
  /// completion drain cannot accidentally become admission merely because a
  /// caller reused its ordinary service budgets. Lane order, lane count and
  /// per-lane completion bounds are exactly those of a zero-request service
  /// turn.
  @discardableResult
  public mutating func drainCompletions(
    laneBudget: UInt32, perLaneCompletionBudget: UInt32
  ) -> BlockDriverFanoutDrain {
    drain(
      laneBudget: laneBudget,
      perLaneRequestBudget: 0,
      perLaneCompletionBudget: perLaneCompletionBudget,
      operationBudget: 0
    ) { _, _ in
      // Request admission is zero in this turn, so this boundary is
      // unreachable. A definitive terminal answer is still the only honest
      // value a mistaken future call could produce.
      .completed(.media)
    }
  }

  /// Perform one bounded round-robin asynchronous service turn. The next call
  /// resumes after the last visited lane, so a continually busy lane cannot
  /// become the permanent head of the fanout. New-request budgets count
  /// consumed request records, including malformed records that are consumed
  /// without media service. Completion publication is attempted before new
  /// request consumption on every visited lane, preserving exactly-once
  /// ordering independently of the caller's budget split.
  ///
  /// `start` is the media backend boundary of the lane being visited. It
  /// receives a private validated request copy and the unique token of its
  /// slot, exactly as in the single-lane pair. The closure must not reenter
  /// this fanout or any of its pairs.
  @discardableResult
  public mutating func drain(
    laneBudget: UInt32, perLaneRequestBudget: UInt32, perLaneCompletionBudget: UInt32,
    operationBudget: UInt32,
    start: (borrowing BlockRequest, UInt32) -> BlockDriverAsyncStart
  ) -> BlockDriverFanoutDrain {
    var requests: UInt32 = 0
    var served: UInt32 = 0
    var malformed: UInt32 = 0
    var completions: UInt32 = 0
    var lanesVisited: UInt32 = 0
    var completionCapacityLanes: UInt32 = 0
    var slotCapacityLanes: UInt32 = 0
    var notifyRequestPeer = false
    var notifyCompletionPeer = false
    var lane = nextLane

    while lanesVisited < laneBudget, lanesVisited < queueCount,
      operationBudget == 0 || requests < operationBudget
    {
      let remaining = operationBudget > requests ? operationBudget - requests : 0
      let before = unsafe pairs[Int(lane)].retainedCompletionCount
      let beforeInFlight = unsafe pairs[Int(lane)].inFlightCount
      let beforeUnadmitted = unsafe pairs[Int(lane)].hasUnadmittedRequest
      let laneDrain = unsafe pairs[Int(lane)].drain(
        requestBudget: min(perLaneRequestBudget, remaining),
        completionBudget: perLaneCompletionBudget, start: start)
      let after = unsafe pairs[Int(lane)].retainedCompletionCount
      let afterInFlight = unsafe pairs[Int(lane)].inFlightCount
      let afterUnadmitted = unsafe pairs[Int(lane)].hasUnadmittedRequest
      if after >= before {
        retainedCompletionTotal += after - before
      } else {
        retainedCompletionTotal -= before - after
      }
      if before == 0, after != 0 {
        retainedCompletionLaneTotal += 1
      } else if before != 0, after == 0 {
        retainedCompletionLaneTotal -= 1
      }
      if afterInFlight >= beforeInFlight {
        inFlightTotal += afterInFlight - beforeInFlight
      } else {
        inFlightTotal -= beforeInFlight - afterInFlight
      }
      if beforeUnadmitted != afterUnadmitted {
        if afterUnadmitted {
          unadmittedRequestTotal += 1
        } else {
          unadmittedRequestTotal -= 1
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
      if laneDrain.stop == .slotCapacity { slotCapacityLanes += 1 }
      if case .endpointFault(let half, let fault) = laneDrain.stop {
        nextLane = lane + 1 == queueCount ? 0 : lane + 1
        return BlockDriverFanoutDrain(
          requests: requests, served: served, malformed: malformed,
          completions: completions, lanesVisited: lanesVisited,
          completionCapacityLanes: completionCapacityLanes,
          slotCapacityLanes: slotCapacityLanes,
          pendingCompletionLanes: retainedCompletionLaneTotal,
          notifyRequestPeer: notifyRequestPeer,
          notifyCompletionPeer: notifyCompletionPeer,
          stop: .endpointFault(lane: lane, half: half, fault: fault))
      }
      lane = lane + 1 == queueCount ? 0 : lane + 1
    }
    nextLane = lane

    let stop: BlockDriverFanoutStop
    if operationBudget != 0, requests >= operationBudget {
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
      slotCapacityLanes: slotCapacityLanes,
      pendingCompletionLanes: retainedCompletionLaneTotal,
      notifyRequestPeer: notifyRequestPeer,
      notifyCompletionPeer: notifyCompletionPeer,
      stop: stop)
  }

}
