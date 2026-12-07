import TarwinBlock
import TarwinBlockWire
import TarwinDevice
import TarwinIPC

/// Endpoint evidence that stops a multi-queue fanout turn. Ring-record
/// mistakes made by the driver are consumed and rejected inside the lane;
/// these two cases are different because they mean the shared endpoint
/// itself can no longer be interpreted safely.
public enum BlockKernelFanoutEndpointFault: Equatable {
  case invalidPeer, wrongSide
}

/// Why a bounded multi-queue fanout turn stopped. `turnComplete` means the
/// caller's lane bound allowed every hardware queue to be visited once in
/// this round-robin pass; it does not mean every lane was idle. `laneBudget`
/// means more queues remain unvisited and the next call resumes at the next
/// lane. `operationBudget` means the caller's total record budget was spent.
/// `endpointFault` carries the lane whose endpoint evidence is terminal.
public enum BlockKernelFanoutStop: Equatable {
  case turnComplete, laneBudget, operationBudget
  case endpointFault(lane: UInt32, fault: BlockKernelFanoutEndpointFault)
}

/// The tally of one bounded request-publication fanout turn. `count` is the
/// number of operations published across all visited lanes; `lanesVisited`
/// is the exact bounded fanout cost. `payloadRefusals` counts lanes whose
/// first ready operation could not resolve its current DMA shape; those
/// operations remain pending and other lanes are still served. When the
/// device owner drains cancellation ingress as part of the same bounded turn,
/// `cancellations` is the count consumed before publication and
/// `cancellationMatches` the subset whose whole token still named live work;
/// cancellation and publication together never exceed the caller's total
/// operation budget.
public struct BlockKernelFanoutPublishDrain: Equatable {
  public let count: UInt32
  public let lanesVisited: UInt32
  public let payloadRefusals: UInt32
  public let notifyPeer: Bool
  public let stop: BlockKernelFanoutStop
  public let cancellations: UInt32
  public let cancellationMatches: UInt32

  public init(
    count: UInt32, lanesVisited: UInt32, payloadRefusals: UInt32,
    notifyPeer: Bool, stop: BlockKernelFanoutStop, cancellations: UInt32 = 0,
    cancellationMatches: UInt32 = 0
  ) {
    self.count = count
    self.lanesVisited = lanesVisited
    self.payloadRefusals = payloadRefusals
    self.notifyPeer = notifyPeer
    self.stop = stop
    self.cancellations = cancellations
    self.cancellationMatches = cancellationMatches
  }
}

/// The tally of one bounded completion-consumption fanout turn. `count` is
/// every completion record consumed across visited lanes, `accepted` the
/// subset that retired currently issued operations and `rejected` the
/// malformed, stale, forged or duplicate subset consumed without changing
/// scheduler truth. `lanesVisited` is the exact bounded fanout cost.
public struct BlockKernelFanoutCompletionDrain: Equatable {
  public let count: UInt32
  public let accepted: UInt32
  public let rejected: UInt32
  public let lanesVisited: UInt32
  public let notifyPeer: Bool
  public let stop: BlockKernelFanoutStop

  public init(
    count: UInt32, accepted: UInt32, rejected: UInt32, lanesVisited: UInt32,
    notifyPeer: Bool, stop: BlockKernelFanoutStop
  ) {
    self.count = count
    self.accepted = accepted
    self.rejected = rejected
    self.lanesVisited = lanesVisited
    self.notifyPeer = notifyPeer
    self.stop = stop
  }
}

/// The fixed multi-queue attachment of one block device.
///
/// Section 20.1 gives a device one A.4 request/completion ring pair for each
/// hardware queue. `BlockKernelRingPair` binds one lane; this value is the
/// fanout owner that makes the set one device attachment rather than a bag
/// of independently serviced endpoints. It stores no ring bytes and no
/// operation history: the caller keeps every pair in pinned storage for the
/// device lifetime, in hardware-queue order. Publication and completion
/// consumption are persistent round-robin passes with explicit lane and
/// record budgets. A lane with a full ring, no work or an unresolved payload
/// does not starve the other lanes, while cursor corruption or a wrong-side
/// endpoint stops the pass with exact lane evidence because the driver
/// instance's shared memory is no longer interpretable.
///
/// The round-robin cursors are the only fanout state. They exist for lane
/// fairness, not ordering: media ordering remains the scheduler's operation
/// machine, and each lane's ring order remains its own A.4 endpoint state.
/// One pass never scans completion history or pending-operation storage; its
/// cost is the caller-visible number of lanes visited plus the records its
/// lane drains transfer.
@safe
public struct BlockKernelRingSet: ~Copyable {
  /// Number of hardware queues, equal to the number of pinned pairs.
  public let queueCount: UInt32
  private let pairs: UnsafeMutableBufferPointer<BlockKernelRingPair>
  private var nextRequestLane: UInt32 = 0
  private var nextCompletionLane: UInt32 = 0

  /// Initialize one lane in fresh uninitialized pinned pair storage. The
  /// storage must not already contain a live pair at `index`; initialization
  /// is a boot-time placement operation, never a reset of a live endpoint.
  /// False means the index or ring mapping was invalid and nothing was
  /// initialized.
  @discardableResult
  public static func initializePair(
    at index: Int, into pairs: UnsafeMutableBufferPointer<BlockKernelRingPair>,
    queue: UInt32, mapping: borrowing IoRingMapping
  ) -> Bool {
    guard index >= 0, index < pairs.count,
      UInt32(index) == queue,
      let pair = BlockKernelRingPair(queue: queue, mapping: mapping)
    else { return false }
    unsafe pairs.initializeElement(at: index, to: pair)
    return true
  }

  /// Construct the fanout owner over pinned, initialized pairs in exact
  /// hardware-queue order. Nil when the shape is empty, the pair count does
  /// not equal `queueCount`, or a pair's bound queue is not its position.
  /// The pairs remain owned by the caller; this value is their serialized
  /// fanout cursor owner, not a second owner of the ring memory.
  public init?(
    queueCount: UInt32, pairs: UnsafeMutableBufferPointer<BlockKernelRingPair>
  ) {
    guard queueCount != 0, UInt64(queueCount) == UInt64(pairs.count)
    else { return nil }
    for index in pairs.indices where unsafe pairs[index].queue != UInt32(index) {
      return nil
    }
    self.queueCount = queueCount
    unsafe self.pairs = pairs
  }

  /// Set polling mode on every lane. This boot or power-policy transition is
  /// deliberately proportional to the hardware-queue count; per-record
  /// drains are not.
  public mutating func setBusy(_ value: Bool) {
    let pairs = unsafe self.pairs
    for index in pairs.indices { unsafe pairs[index].setBusy(value) }
  }

  private mutating func publicationLane(
    _ position: UInt32, scheduler: inout BlockQueue, operationBudget: UInt32,
    payload: (UInt64, UInt64) -> BlockPayload?, events: (BlockEvent) -> Void
  ) -> BlockKernelPublishDrain {
    unsafe pairs[Int(position)].drainRequests(
      from: &scheduler, budget: operationBudget, payload: payload, events: events)
  }

  private mutating func publicationLane(
    _ position: UInt32, scheduler: inout PortBlockQueue, operationBudget: UInt32,
    payload: (UInt64, UInt64) -> BlockPayload?, events: (BlockEvent) -> Void
  ) -> BlockKernelPublishDrain {
    unsafe pairs[Int(position)].drainRequests(
      from: &scheduler, budget: operationBudget, payload: payload, events: events)
  }

  /// Publish ready operations in persistent lane round-robin order. At most
  /// `laneBudget` distinct lanes are visited, at most `perLaneBudget`
  /// operations are published from one lane on this turn, and at most
  /// `operationBudget` operations are published in total. The next call
  /// resumes after the last visited lane, so a continually busy lane cannot
  /// become the permanent head of the fanout.
  @discardableResult
  public mutating func drainRequests(
    from scheduler: inout BlockQueue, laneBudget: UInt32, perLaneBudget: UInt32,
    operationBudget: UInt32, payload: (UInt64, UInt64) -> BlockPayload?,
    events: (BlockEvent) -> Void = { _ in }
  ) -> BlockKernelFanoutPublishDrain {
    var count: UInt32 = 0
    var lanesVisited: UInt32 = 0
    var payloadRefusals: UInt32 = 0
    var notifyPeer = false
    var lane = nextRequestLane
    while lanesVisited < laneBudget, lanesVisited < queueCount, count < operationBudget {
      let remaining = operationBudget - count
      let laneDrain = publicationLane(
        lane, scheduler: &scheduler, operationBudget: min(perLaneBudget, remaining),
        payload: payload, events: events)
      lanesVisited += 1
      count += laneDrain.count
      notifyPeer = notifyPeer || laneDrain.notifyPeer
      if laneDrain.stop == .invalidPayload { payloadRefusals += 1 }
      if laneDrain.stop == .invalidPeer || laneDrain.stop == .wrongSide {
        nextRequestLane = lane + 1 == queueCount ? 0 : lane + 1
        return BlockKernelFanoutPublishDrain(
          count: count, lanesVisited: lanesVisited, payloadRefusals: payloadRefusals,
          notifyPeer: notifyPeer,
          stop: .endpointFault(
            lane: lane,
            fault: laneDrain.stop == .invalidPeer ? .invalidPeer : .wrongSide))
      }
      lane = lane + 1 == queueCount ? 0 : lane + 1
    }
    nextRequestLane = lane
    let stop: BlockKernelFanoutStop
    if count >= operationBudget {
      stop = .operationBudget
    } else if lanesVisited >= laneBudget && laneBudget < queueCount {
      stop = .laneBudget
    } else {
      stop = .turnComplete
    }
    return BlockKernelFanoutPublishDrain(
      count: count, lanesVisited: lanesVisited, payloadRefusals: payloadRefusals,
      notifyPeer: notifyPeer, stop: stop)
  }

  /// The port-backed form of `drainRequests(from:laneBudget:perLaneBudget:operationBudget:payload:events:)`.
  /// Completion reservations remain the scheduler operation's own lifecycle;
  /// the fanout adds only lane order and bounded endpoint access.
  @discardableResult
  public mutating func drainRequests(
    from scheduler: inout PortBlockQueue, laneBudget: UInt32, perLaneBudget: UInt32,
    operationBudget: UInt32, payload: (UInt64, UInt64) -> BlockPayload?,
    events: (BlockEvent) -> Void = { _ in }
  ) -> BlockKernelFanoutPublishDrain {
    var count: UInt32 = 0
    var lanesVisited: UInt32 = 0
    var payloadRefusals: UInt32 = 0
    var notifyPeer = false
    var lane = nextRequestLane
    while lanesVisited < laneBudget, lanesVisited < queueCount, count < operationBudget {
      let remaining = operationBudget - count
      let laneDrain = publicationLane(
        lane, scheduler: &scheduler, operationBudget: min(perLaneBudget, remaining),
        payload: payload, events: events)
      lanesVisited += 1
      count += laneDrain.count
      notifyPeer = notifyPeer || laneDrain.notifyPeer
      if laneDrain.stop == .invalidPayload { payloadRefusals += 1 }
      if laneDrain.stop == .invalidPeer || laneDrain.stop == .wrongSide {
        nextRequestLane = lane + 1 == queueCount ? 0 : lane + 1
        return BlockKernelFanoutPublishDrain(
          count: count, lanesVisited: lanesVisited, payloadRefusals: payloadRefusals,
          notifyPeer: notifyPeer,
          stop: .endpointFault(
            lane: lane,
            fault: laneDrain.stop == .invalidPeer ? .invalidPeer : .wrongSide))
      }
      lane = lane + 1 == queueCount ? 0 : lane + 1
    }
    nextRequestLane = lane
    let stop: BlockKernelFanoutStop
    if count >= operationBudget {
      stop = .operationBudget
    } else if lanesVisited >= laneBudget && laneBudget < queueCount {
      stop = .laneBudget
    } else {
      stop = .turnComplete
    }
    return BlockKernelFanoutPublishDrain(
      count: count, lanesVisited: lanesVisited, payloadRefusals: payloadRefusals,
      notifyPeer: notifyPeer, stop: stop)
  }

  private mutating func completionLane(
    _ position: UInt32, scheduler: inout BlockQueue, operationBudget: UInt32,
    events: (BlockEvent) -> Void, reply: (UInt64, BlockStatus) -> Void
  ) -> BlockKernelCompletionDrain {
    unsafe pairs[Int(position)].drainCompletions(
      into: &scheduler, budget: operationBudget, events: events, reply: reply)
  }

  private mutating func completionLane(
    _ position: UInt32, scheduler: inout PortBlockQueue, operationBudget: UInt32,
    events: (BlockEvent) -> Void
  ) -> BlockKernelCompletionDrain {
    unsafe pairs[Int(position)].drainCompletions(
      into: &scheduler, budget: operationBudget, events: events)
  }

  /// Consume completions in persistent lane round-robin order under the same
  /// explicit lane, per-lane and total record budgets as publication.
  /// Hostile records rejected inside one lane count toward that lane's
  /// record budget but do not stop other lanes from making progress.
  @discardableResult
  public mutating func drainCompletions(
    into scheduler: inout BlockQueue, laneBudget: UInt32, perLaneBudget: UInt32,
    operationBudget: UInt32, events: (BlockEvent) -> Void = { _ in },
    reply: (UInt64, BlockStatus) -> Void
  ) -> BlockKernelFanoutCompletionDrain {
    var count: UInt32 = 0
    var accepted: UInt32 = 0
    var lanesVisited: UInt32 = 0
    var notifyPeer = false
    var lane = nextCompletionLane
    while lanesVisited < laneBudget, lanesVisited < queueCount, count < operationBudget {
      let remaining = operationBudget - count
      let laneDrain = completionLane(
        lane, scheduler: &scheduler, operationBudget: min(perLaneBudget, remaining),
        events: events, reply: reply)
      lanesVisited += 1
      count += laneDrain.count
      accepted += laneDrain.accepted
      notifyPeer = notifyPeer || laneDrain.notifyPeer
      if laneDrain.stop == .invalidPeer || laneDrain.stop == .wrongSide {
        nextCompletionLane = lane + 1 == queueCount ? 0 : lane + 1
        return BlockKernelFanoutCompletionDrain(
          count: count, accepted: accepted, rejected: count - accepted,
          lanesVisited: lanesVisited, notifyPeer: notifyPeer,
          stop: .endpointFault(
            lane: lane,
            fault: laneDrain.stop == .invalidPeer ? .invalidPeer : .wrongSide))
      }
      lane = lane + 1 == queueCount ? 0 : lane + 1
    }
    nextCompletionLane = lane
    let stop: BlockKernelFanoutStop
    if count >= operationBudget {
      stop = .operationBudget
    } else if lanesVisited >= laneBudget && laneBudget < queueCount {
      stop = .laneBudget
    } else {
      stop = .turnComplete
    }
    return BlockKernelFanoutCompletionDrain(
      count: count, accepted: accepted, rejected: count - accepted,
      lanesVisited: lanesVisited, notifyPeer: notifyPeer, stop: stop)
  }

  /// The port-backed form of completion fanout. Accepted records end device
  /// occupancy immediately; buffer retirement and port-credit release remain
  /// the separate terminal-release drain of `PortBlockQueue`.
  @discardableResult
  public mutating func drainCompletions(
    into scheduler: inout PortBlockQueue, laneBudget: UInt32, perLaneBudget: UInt32,
    operationBudget: UInt32, events: (BlockEvent) -> Void = { _ in }
  ) -> BlockKernelFanoutCompletionDrain {
    var count: UInt32 = 0
    var accepted: UInt32 = 0
    var lanesVisited: UInt32 = 0
    var notifyPeer = false
    var lane = nextCompletionLane
    while lanesVisited < laneBudget, lanesVisited < queueCount, count < operationBudget {
      let remaining = operationBudget - count
      let laneDrain = completionLane(
        lane, scheduler: &scheduler, operationBudget: min(perLaneBudget, remaining),
        events: events)
      lanesVisited += 1
      count += laneDrain.count
      accepted += laneDrain.accepted
      notifyPeer = notifyPeer || laneDrain.notifyPeer
      if laneDrain.stop == .invalidPeer || laneDrain.stop == .wrongSide {
        nextCompletionLane = lane + 1 == queueCount ? 0 : lane + 1
        return BlockKernelFanoutCompletionDrain(
          count: count, accepted: accepted, rejected: count - accepted,
          lanesVisited: lanesVisited, notifyPeer: notifyPeer,
          stop: .endpointFault(
            lane: lane,
            fault: laneDrain.stop == .invalidPeer ? .invalidPeer : .wrongSide))
      }
      lane = lane + 1 == queueCount ? 0 : lane + 1
    }
    nextCompletionLane = lane
    let stop: BlockKernelFanoutStop
    if count >= operationBudget {
      stop = .operationBudget
    } else if lanesVisited >= laneBudget && laneBudget < queueCount {
      stop = .laneBudget
    } else {
      stop = .turnComplete
    }
    return BlockKernelFanoutCompletionDrain(
      count: count, accepted: accepted, rejected: count - accepted,
      lanesVisited: lanesVisited, notifyPeer: notifyPeer, stop: stop)
  }
}
