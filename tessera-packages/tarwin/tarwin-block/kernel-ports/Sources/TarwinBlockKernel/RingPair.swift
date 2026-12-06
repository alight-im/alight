import TarwinBlock
import TarwinBlockWire
import TarwinDevice
import TarwinIPC

/// Why a bounded request-publication pass stopped. `idle` means the
/// scheduler had no operation ready for this hardware queue, `capacity`
/// means the driver request ring was full and the ready operation remains
/// pending, `invalidPayload` means the composition's payload resolver could
/// not produce the operation's current DMA shape, and `invalidPeer` or
/// `wrongSide` is endpoint evidence. `budget` means more work may be ready
/// and the caller must schedule another bounded turn.
public enum BlockKernelPublishStop: Equatable {
  case idle, capacity, budget, invalidPayload, invalidPeer, wrongSide
}

/// The tally of one bounded request-publication pass. `count` is the number
/// of operations whose records reached the driver ring; `notifyPeer` is the
/// OR of their producer-notification obligations. The ring endpoint already
/// validates cursor order, so a malformed peer stops the whole pass rather
/// than letting later records be interpreted as if the ring were intact.
public struct BlockKernelPublishDrain: Equatable {
  public let count: UInt32
  public let notifyPeer: Bool
  public let stop: BlockKernelPublishStop

  public init(count: UInt32, notifyPeer: Bool, stop: BlockKernelPublishStop) {
    self.count = count
    self.notifyPeer = notifyPeer
    self.stop = stop
  }
}

/// Why a bounded completion-consumption pass stopped. `idle` means the
/// driver had published no further completion; `budget` means the caller's
/// turn ended and the ring must be revisited. `invalidPeer` and `wrongSide`
/// are the endpoint's exact A.4 evidence.
public enum BlockKernelCompletionStop: Equatable {
  case idle, budget, invalidPeer, wrongSide
}

/// The tally of one bounded completion-consumption pass. `count` is every
/// record consumed from the driver completion ring; `accepted` is the subset
/// that completed a currently issued operation of this queue and epoch. A
/// malformed, stale, forged or duplicate record is consumed once and counted
/// in `rejected`: consuming it is what prevents a hostile driver from using
/// one bad record as permanent backpressure, while accepting nothing from it
/// preserves scheduler truth.
public struct BlockKernelCompletionDrain: Equatable {
  public let count: UInt32
  public let accepted: UInt32
  public let rejected: UInt32
  public let notifyPeer: Bool
  public let stop: BlockKernelCompletionStop

  public init(
    count: UInt32, accepted: UInt32, rejected: UInt32, notifyPeer: Bool,
    stop: BlockKernelCompletionStop
  ) {
    self.count = count
    self.accepted = accepted
    self.rejected = rejected
    self.notifyPeer = notifyPeer
    self.stop = stop
  }
}

/// The kernel side of one hardware queue's A.4 block ring pair.
///
/// Section 20.1's unit of driver attachment is a pair: one request ring and
/// one completion ring belonging to the same hardware queue. Constructing
/// both endpoints from one `IoRingMapping` is therefore part of the storage
/// contract, not caller convention. The request endpoint is the kernel's
/// producer and the completion endpoint its consumer; both therefore share
/// one validated geometry before this value exists. Once constructed, the
/// pair carries its queue number with every scheduler operation, so a
/// composition cannot accidentally publish queue-zero work through queue
/// one's endpoint or retire queue-one completions against queue zero merely
/// by passing the wrong endpoint at one call site.
///
/// The pair is deliberately noncopyable because endpoint cursors are
/// ownership state. It allocates nothing and stores no request history: the
/// ring and scheduler remain the only operation records. Its bounded drains
/// cost the records they consume or publish, never the number of hardware
/// queues, earlier operations or terminal completion history.
public struct BlockKernelRingPair: ~Copyable {
  /// The hardware queue this pair serves. The same value is supplied to the
  /// scheduler on every publication and completion interpretation.
  public let queue: UInt32
  private var requests: RingEndpoint
  private var completions: RingEndpoint

  /// Construct the kernel endpoints of one fresh device-ring mapping.
  /// `mapping` must be the shared A.4 mapping for exactly this hardware
  /// queue. Nil means its recorded geometry was not a valid quiescent A.4
  /// ring. The mapping remains the composition's pinned ring owner until
  /// the driver and kernel sides are both detached.
  public init?(queue: UInt32, mapping: borrowing IoRingMapping) {
    guard let requests = mapping.endpoint(completion: false, producer: true),
      let completions = mapping.endpoint(completion: true, producer: false)
    else { return nil }
    self.queue = queue
    self.requests = requests
    self.completions = completions
  }

  /// Whether this kernel side polls instead of waiting for peer
  /// notifications. The two endpoints are kept in the same mode so a polled
  /// hardware queue neither waits for a completion doorbell nor asks the
  /// driver to wait for a request doorbell.
  public var isBusy: Bool { requests.isBusy }

  /// Enter or leave polling mode on both halves of the pair. The caller
  /// remains responsible for revisiting the ring while it is busy, exactly
  /// as with a bare `RingEndpoint`.
  public mutating func setBusy(_ value: Bool) {
    requests.setBusy(value)
    completions.setBusy(value)
  }

  /// Publish at most `budget` ready operations of this hardware queue from
  /// the unbound block scheduler. Payload resolution and the event hook are
  /// the scheduler's existing per-operation boundary: the pair adds only the
  /// queue-correct endpoint and bounded ring-turn accounting.
  @discardableResult
  public mutating func drainRequests(
    from scheduler: inout BlockQueue, budget: UInt32,
    payload: (UInt64, UInt64) -> BlockPayload?,
    events: (BlockEvent) -> Void = { _ in }
  ) -> BlockKernelPublishDrain {
    var count: UInt32 = 0
    var notifyPeer = false
    while count < budget {
      switch scheduler.publish(queue: queue, payload: payload, ring: &requests, events: events) {
      case .idle:
        return BlockKernelPublishDrain(count: count, notifyPeer: notifyPeer, stop: .idle)
      case .invalid:
        return BlockKernelPublishDrain(count: count, notifyPeer: notifyPeer, stop: .invalidPayload)
      case .ring(.transferred(let notify)):
        count += 1
        notifyPeer = notifyPeer || notify
      case .ring(.wait):
        return BlockKernelPublishDrain(count: count, notifyPeer: notifyPeer, stop: .capacity)
      case .ring(.invalidPeer), .ring(.exhausted):
        return BlockKernelPublishDrain(count: count, notifyPeer: notifyPeer, stop: .invalidPeer)
      case .ring(.wrongSide):
        return BlockKernelPublishDrain(count: count, notifyPeer: notifyPeer, stop: .wrongSide)
      }
    }
    return BlockKernelPublishDrain(count: count, notifyPeer: notifyPeer, stop: .budget)
  }

  /// The same bounded publication pass for the port-backed scheduler. The
  /// operation whose payload and port reservation were accepted is exactly
  /// the operation published; the pair adds no second operation identity.
  @discardableResult
  public mutating func drainRequests(
    from scheduler: inout PortBlockQueue, budget: UInt32,
    payload: (UInt64, UInt64) -> BlockPayload?,
    events: (BlockEvent) -> Void = { _ in }
  ) -> BlockKernelPublishDrain {
    var count: UInt32 = 0
    var notifyPeer = false
    while count < budget {
      switch scheduler.publish(queue: queue, payload: payload, ring: &requests, events: events) {
      case .idle:
        return BlockKernelPublishDrain(count: count, notifyPeer: notifyPeer, stop: .idle)
      case .invalid:
        return BlockKernelPublishDrain(count: count, notifyPeer: notifyPeer, stop: .invalidPayload)
      case .ring(.transferred(let notify)):
        count += 1
        notifyPeer = notifyPeer || notify
      case .ring(.wait):
        return BlockKernelPublishDrain(count: count, notifyPeer: notifyPeer, stop: .capacity)
      case .ring(.invalidPeer), .ring(.exhausted):
        return BlockKernelPublishDrain(count: count, notifyPeer: notifyPeer, stop: .invalidPeer)
      case .ring(.wrongSide):
        return BlockKernelPublishDrain(count: count, notifyPeer: notifyPeer, stop: .wrongSide)
      }
    }
    return BlockKernelPublishDrain(count: count, notifyPeer: notifyPeer, stop: .budget)
  }

  /// Consume at most `budget` completion records for the unbound scheduler.
  /// Every private copy is interpreted exactly once, in ring order. A
  /// rejected record does not mutate the scheduler and cannot block later
  /// valid completions, while an accepted record runs the scheduler's normal
  /// completion validation and reply callback.
  @discardableResult
  public mutating func drainCompletions(
    into scheduler: inout BlockQueue, budget: UInt32,
    events: (BlockEvent) -> Void = { _ in },
    reply: (UInt64, BlockStatus) -> Void
  ) -> BlockKernelCompletionDrain {
    var count: UInt32 = 0
    var accepted: UInt32 = 0
    var notifyPeer = false
    while count < budget {
      var record = RingRecord()
      switch completions.pop(into: &record) {
      case .transferred(let notify):
        count += 1
        notifyPeer = notifyPeer || notify
        if scheduler.finish(queue: queue, record: record, events: events, reply: reply) {
          accepted += 1
        }
      case .wait:
        return BlockKernelCompletionDrain(
          count: count, accepted: accepted, rejected: count - accepted,
          notifyPeer: notifyPeer, stop: .idle)
      case .invalidPeer, .exhausted:
        return BlockKernelCompletionDrain(
          count: count, accepted: accepted, rejected: count - accepted,
          notifyPeer: notifyPeer, stop: .invalidPeer)
      case .wrongSide:
        return BlockKernelCompletionDrain(
          count: count, accepted: accepted, rejected: count - accepted,
          notifyPeer: notifyPeer, stop: .wrongSide)
      }
    }
    return BlockKernelCompletionDrain(
      count: count, accepted: accepted, rejected: count - accepted,
      notifyPeer: notifyPeer, stop: .budget)
  }

  /// Consume at most `budget` completion records for the port-backed
  /// scheduler. Accepted records end hardware occupancy immediately under
  /// `PortBlockQueue`'s normal rule; buffer retirement and port-credit
  /// release remain the separate terminal-release operation.
  @discardableResult
  public mutating func drainCompletions(
    into scheduler: inout PortBlockQueue, budget: UInt32,
    events: (BlockEvent) -> Void = { _ in }
  ) -> BlockKernelCompletionDrain {
    var count: UInt32 = 0
    var accepted: UInt32 = 0
    var notifyPeer = false
    while count < budget {
      var record = RingRecord()
      switch completions.pop(into: &record) {
      case .transferred(let notify):
        count += 1
        notifyPeer = notifyPeer || notify
        if scheduler.receive(queue: queue, record: record, events: events) != nil {
          accepted += 1
        }
      case .wait:
        return BlockKernelCompletionDrain(
          count: count, accepted: accepted, rejected: count - accepted,
          notifyPeer: notifyPeer, stop: .idle)
      case .invalidPeer, .exhausted:
        return BlockKernelCompletionDrain(
          count: count, accepted: accepted, rejected: count - accepted,
          notifyPeer: notifyPeer, stop: .invalidPeer)
      case .wrongSide:
        return BlockKernelCompletionDrain(
          count: count, accepted: accepted, rejected: count - accepted,
          notifyPeer: notifyPeer, stop: .wrongSide)
      }
    }
    return BlockKernelCompletionDrain(
      count: count, accepted: accepted, rejected: count - accepted,
      notifyPeer: notifyPeer, stop: .budget)
  }
}
