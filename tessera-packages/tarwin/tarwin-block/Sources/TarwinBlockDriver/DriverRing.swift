import TarwinBlockWire
import TarwinDevice
import TarwinIPC

/// Which half of a block data-ring pair reported terminal endpoint evidence.
/// The pair is one bidirectional channel, but preserving the half matters to
/// the driver owner: request corruption means the kernel producer cursor is
/// no longer interpretable, while completion corruption means the kernel
/// consumer cursor is no longer interpretable.
public enum BlockDriverRingHalf: Equatable {
  case request
  case completion
}

/// Terminal endpoint evidence observed by a driver data-ring pair. Ordinary
/// empty rings and completion backpressure are not faults; these cases mean
/// that the shared cursor evidence can never again be interpreted under the
/// A.4 wire contract. The pair latches the fault and performs no further
/// media or ring work.
public enum BlockDriverRingFault: Equatable {
  case invalidPeer
  case wrongSide
}

/// Why a bounded driver service turn stopped. `completionCapacity` means a
/// media operation has completed exactly once but its completion record is
/// still privately retained because the kernel completion consumer is full.
/// `budget` means the caller's explicit request-record budget was spent; it
/// is scheduling evidence, not an error. `idle` means no retained completion
/// and no published request remained.
public enum BlockDriverRingStop: Equatable {
  case idle
  case budget
  case completionCapacity
  /// Fixed lane operation storage is full. Valid work remains unpublished
  /// to media behind this backpressure rather than being dropped or
  /// acknowledged without a hardware submission resource or exact
  /// completion-evidence slot. In the asynchronous pair at most one valid
  /// ring-head record may already have been consumed into fixed private
  /// handoff state so malformed traffic cannot use full slots as permanent
  /// ring backpressure.
  case slotCapacity
  case endpointFault(BlockDriverRingHalf, BlockDriverRingFault)
}

/// The exact accounting of one bounded driver service turn. Counts are wire
/// records, not media bytes: `requests` counts every consumed request record
/// including malformed ones, `served` counts valid requests whose media
/// closure ran exactly once, `malformed` counts consumed request records for
/// which no trusted identity exists, and `completions` counts completion
/// records transferred to the kernel ring. A retained completion therefore
/// makes `served` greater than `completions` until a later turn publishes it.
public struct BlockDriverRingDrain: Equatable {
  public let requests: UInt32
  public let served: UInt32
  public let malformed: UInt32
  public let completions: UInt32
  public let notifyRequestPeer: Bool
  public let notifyCompletionPeer: Bool
  public let hasPendingCompletion: Bool
  public let stop: BlockDriverRingStop

  public init(
    requests: UInt32 = 0, served: UInt32 = 0, malformed: UInt32 = 0,
    completions: UInt32 = 0, notifyRequestPeer: Bool = false,
    notifyCompletionPeer: Bool = false, hasPendingCompletion: Bool = false,
    stop: BlockDriverRingStop
  ) {
    self.requests = requests
    self.served = served
    self.malformed = malformed
    self.completions = completions
    self.notifyRequestPeer = notifyRequestPeer
    self.notifyCompletionPeer = notifyCompletionPeer
    self.hasPendingCompletion = hasPendingCompletion
    self.stop = stop
  }
}

/// The driver-owned half of one hardware-queue data-ring pair.
///
/// This type is the reusable counterpart of the kernel's scheduler ring
/// fanout. It attaches to exactly one epoch and queue, consumes the request
/// ring as its consumer endpoint, produces completions on the completion
/// ring, and constructs completion identity itself from the decoded request.
/// A media backend therefore returns only `BlockStatus`; it cannot invent or
/// mutate the request id, epoch or queue that bind the completion to kernel
/// scheduler state.
///
/// Exactly-once media/completion ordering is explicit. Once `serve` is
/// invoked for a valid request, the media operation has completed exactly
/// once. If the completion ring has no capacity, the exact completion is
/// retained in this fixed-size object and is retried before any new request
/// is consumed. A retained completion is never coalesced, rewritten or
/// dropped for the life of this epoch instance. Driver replacement uses a
/// fresh ring pair and fresh epoch after the kernel has drained the old
/// backend; it does not mutate this instance.
///
/// Malformed, stale or wrong-queue request records are consumed and counted
/// but are not completed. Their identity is not trusted evidence, so fabricating
/// a completion could acknowledge the wrong scheduler slot. Consuming them is
/// still required so one hostile or corrupt record cannot create permanent
/// backpressure behind it.
///
/// Every public operation is bounded. `drain` retries at most one retained
/// completion, consumes at most `budget` request records, runs `serve` at
/// most once per valid record, and pushes at most one completion for each.
/// It allocates nothing and keeps no operation history beyond the single
/// pending completion required by the exactly-once rule. Serialize concurrent
/// use outside this type, just as for the underlying ring endpoints.
public struct BlockDriverRingPair: ~Copyable {
  /// Queue number and epoch that this instance will acknowledge. Both are
  /// immutable because accepting either from a later record would make the
  /// ring evidence ambiguous across driver replacement.
  public let queue: UInt32
  public let epoch: UInt64

  private var requests: RingEndpoint
  private var completions: RingEndpoint
  /// The exact completion retained after media completion but before wire
  /// publication. This is evidence, not a new operation: callers may inspect
  /// it for observability or wakeup composition, but only this pair may retry
  /// or clear it. Exposing a copy cannot create a duplicate completion.
  public private(set) var pendingCompletion: BlockCompletion?
  private var terminalFault: (BlockDriverRingHalf, BlockDriverRingFault)?

  /// Attach both driver endpoints to one fresh pinned A.4 mapping. `epoch`
  /// must be nonzero, matching the wire record invariant. The initializer
  /// rejects a mapping whose endpoints cannot attach while quiescent; it does
  /// not repair, reinterpret or reset peer state.
  public init?(queue: UInt32, epoch: UInt64, mapping: borrowing IoRingMapping) {
    guard epoch != 0,
      let requestConsumer = mapping.endpoint(completion: false, producer: false),
      let completionProducer = mapping.endpoint(completion: true, producer: true)
    else { return nil }
    self.queue = queue
    self.epoch = epoch
    requests = requestConsumer
    completions = completionProducer
  }

  /// Whether media completion work is retained but not yet present on the
  /// completion ring. Callers may use this to choose a completion-consumer
  /// wakeup source rather than polling the request ring.
  public var hasPendingCompletion: Bool { pendingCompletion != nil }

  /// Whether one endpoint has latched terminal wire-contract evidence. After
  /// this is true the instance is dead: teardown or replacement is a driver
  /// lifecycle decision, but no further media operation may be started here.
  public var isFailed: Bool { terminalFault != nil }

  /// Mark both endpoints as polling or interrupt-driven. Polling is a local
  /// scheduling property only; it never changes record ordering or retry
  /// ownership.
  public mutating func setBusy(_ value: Bool) {
    requests.setBusy(value)
    completions.setBusy(value)
  }

  /// Retry only the retained completion, if one exists. This is useful when
  /// the kernel completion consumer has made progress but no request work is
  /// being admitted. The result is exactly the same bounded state transition
  /// performed first by `drain`.
  @discardableResult
  public mutating func publishPendingCompletion() -> BlockDriverRingDrain {
    if let fault = terminalFault {
      return BlockDriverRingDrain(
        hasPendingCompletion: pendingCompletion != nil,
        stop: .endpointFault(fault.0, fault.1))
    }
    guard let pendingCompletion else {
      return BlockDriverRingDrain(stop: .idle)
    }
    switch completions.push(pendingCompletion.record()) {
    case .transferred(let notifyPeer):
      self.pendingCompletion = nil
      return BlockDriverRingDrain(
        completions: 1, notifyCompletionPeer: notifyPeer,
        hasPendingCompletion: false, stop: .idle)
    case .wait:
      return BlockDriverRingDrain(hasPendingCompletion: true, stop: .completionCapacity)
    case .wrongSide:
      terminalFault = (.completion, .wrongSide)
      return BlockDriverRingDrain(
        hasPendingCompletion: true, stop: .endpointFault(.completion, .wrongSide))
    case .invalidPeer, .exhausted:
      terminalFault = (.completion, .invalidPeer)
      return BlockDriverRingDrain(
        hasPendingCompletion: true, stop: .endpointFault(.completion, .invalidPeer))
    }
  }

  /// Perform one bounded driver service turn. A nonzero budget first retries
  /// at most one retained completion and then consumes up to `budget` request
  /// records. A zero budget touches no shared-memory state, consumes nothing
  /// and does not retry even a retained completion, so callers can use budget
  /// exhaustion as a hard scheduling boundary.
  ///
  /// `serve` is the media backend boundary. It receives a private validated
  /// request copy and returns only status. The pair constructs the exact
  /// completion from that request, preserving kernel/driver identity parity.
  /// The closure must not re-enter this pair or either endpoint; reentrancy
  /// would violate the serialized endpoint ownership rule.
  public mutating func drain(
    budget: UInt32, serve: (borrowing BlockRequest) -> BlockStatus
  ) -> BlockDriverRingDrain {
    if budget == 0 {
      return BlockDriverRingDrain(
        hasPendingCompletion: pendingCompletion != nil, stop: .budget)
    }
    if let fault = terminalFault {
      return BlockDriverRingDrain(
        hasPendingCompletion: pendingCompletion != nil,
        stop: .endpointFault(fault.0, fault.1))
    }

    var consumed: UInt32 = 0
    var served: UInt32 = 0
    var malformed: UInt32 = 0
    var completed: UInt32 = 0
    var notifyRequestPeer = false
    var notifyCompletionPeer = false

    if pendingCompletion != nil {
      let retry = publishPendingCompletion()
      completed += retry.completions
      notifyCompletionPeer = notifyCompletionPeer || retry.notifyCompletionPeer
      if retry.hasPendingCompletion {
        return BlockDriverRingDrain(
          requests: consumed, served: served, malformed: malformed,
          completions: completed, notifyRequestPeer: notifyRequestPeer,
          notifyCompletionPeer: notifyCompletionPeer,
          hasPendingCompletion: true, stop: retry.stop)
      }
    }

    var stop = BlockDriverRingStop.idle
    service: while consumed < budget {
      var raw = RingRecord()
      switch requests.pop(into: &raw) {
      case .transferred(let notifyPeer):
        consumed += 1
        notifyRequestPeer = notifyRequestPeer || notifyPeer
        guard let request = BlockRequest(record: raw, epoch: epoch, queue: queue) else {
          malformed += 1
          continue
        }
        let status = serve(request)
        served += 1
        let completion = BlockCompletion(
          id: request.id, epoch: request.epoch, queue: request.queue, status: status)
        switch completions.push(completion.record()) {
        case .transferred(let completionNotify):
          completed += 1
          notifyCompletionPeer = notifyCompletionPeer || completionNotify
        case .wait:
          pendingCompletion = completion
          stop = .completionCapacity
          break service
        case .wrongSide:
          pendingCompletion = completion
          terminalFault = (.completion, .wrongSide)
          stop = .endpointFault(.completion, .wrongSide)
          break service
        case .invalidPeer, .exhausted:
          pendingCompletion = completion
          terminalFault = (.completion, .invalidPeer)
          stop = .endpointFault(.completion, .invalidPeer)
          break service
        }
      case .wait:
        stop = .idle
        break service
      case .wrongSide:
        terminalFault = (.request, .wrongSide)
        stop = .endpointFault(.request, .wrongSide)
        break service
      case .invalidPeer, .exhausted:
        terminalFault = (.request, .invalidPeer)
        stop = .endpointFault(.request, .invalidPeer)
        break service
      }
    }
    if consumed == budget, stop == .idle { stop = .budget }
    return BlockDriverRingDrain(
      requests: consumed, served: served, malformed: malformed,
      completions: completed, notifyRequestPeer: notifyRequestPeer,
      notifyCompletionPeer: notifyCompletionPeer,
      hasPendingCompletion: pendingCompletion != nil, stop: stop)
  }
}
