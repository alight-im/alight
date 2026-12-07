import TarwinBlockWire
import TarwinDevice
import TarwinIPC

/// The media backend's answer to one validated asynchronous submission.
///
/// `accepted` means the backend has taken the request into its hardware or
/// host queue under the lane-local token it was given and will report exactly
/// one later `finish(token:status:)`. `completed` means the backend proved
/// without starting media work that the request is already terminal — most
/// often unsupported shape or unusable DMA evidence — and the pair retains
/// that exact completion for the kernel ring. There is deliberately no
/// transient-refusal case: the pair applies slot backpressure before it
/// consumes a request, and a backend for one hardware lane must reserve one
/// hardware submission resource for every caller-pinned pair slot.
public enum BlockDriverAsyncStart: Equatable {
  case accepted
  case completed(BlockStatus)
}

/// Fixed per-operation driver state for one asynchronous hardware-queue lane.
///
/// The caller pins initialized slots for the whole driver-instance epoch. A
/// slot stays occupied from the moment a request is accepted from the kernel
/// ring until its exact completion has been transferred to the completion
/// ring, not merely until the media operation finishes. That rule is what
/// makes the lane-local token unique: hardware may reuse the token only after
/// the kernel-visible completion can no longer be confused with an earlier
/// operation carrying the same token.
public struct BlockDriverAsyncSlot {
  enum State: UInt8 {
    case empty = 0
    case starting = 1
    case inFlight = 2
    case complete = 3
  }

  var state: State = .empty
  var id: UInt64 = 0
  var status: BlockStatus = .ok
  var nextFree: Int32 = -1
  var nextComplete: Int32 = -1

  public init() {}
}

/// One bounded accounting snapshot of asynchronous completion publication.
/// `completions` is wire records transferred; `remaining` is operations whose
/// media status is known but whose completion evidence is still retained.
public struct BlockDriverAsyncCompletionDrain: Equatable {
  public let completions: UInt32
  public let notifyCompletionPeer: Bool
  public let remaining: UInt32
  public let stop: BlockDriverRingStop

  public init(
    completions: UInt32, notifyCompletionPeer: Bool, remaining: UInt32,
    stop: BlockDriverRingStop
  ) {
    self.completions = completions
    self.notifyCompletionPeer = notifyCompletionPeer
    self.remaining = remaining
    self.stop = stop
  }
}

/// The driver-owned asynchronous half of one hardware-queue data-ring pair.
///
/// `BlockDriverRingPair` is the synchronous host-media form: its service
/// closure completes before the next request is consumed. Real storage
/// hardware is asynchronous. This pair consumes a valid request, gives the
/// backend a small lane-local token and leaves the operation in flight until
/// the backend later reports that token. Completion identity is never taken
/// from the hardware or from driver media code as a request id: the slot
/// bound to the token already carries the validated request's id, epoch and
/// queue, and the pair constructs the completion record itself.
///
/// The type is fixed-storage and allocation-free. Its caller-pinned slots are
/// both the hardware admission bound and the exactly-once completion store.
/// A slot is not reusable while a completion is waiting for completion-ring
/// capacity. Consequently completion backpressure becomes ordinary admission
/// backpressure instead of duplicate media work, dropped completions or a
/// scan through prior operation history.
///
/// Malformed, stale and wrong-queue request records are consumed once and
/// counted but never reach media or receive a fabricated completion, including
/// when every slot is occupied: a hostile malformed record must not become
/// permanent ring backpressure merely because valid media admission is full.
/// Ring consumption is destructive, so when the head record is valid and no
/// slot is free the pair retains that one private validated copy in fixed
/// state. The copy is never media evidence and never receives a completion;
/// it is either admitted to a later-freed slot in ring order or dropped with
/// the old epoch, in which case the kernel scheduler still owns the operation
/// and replays it into the replacement epoch. Endpoint cursor corruption is
/// terminal for the pair. `finish` may be called from the device owner's
/// serialized completion path, including an interrupt bottom half, but the
/// same serialization as `drain` is required; neither method sleeps,
/// allocates or reenters the media backend.
public struct BlockDriverAsyncRingPair: ~Copyable {
  public let queue: UInt32
  public let epoch: UInt64
  /// Number of caller-pinned operation slots. A normal composition sizes this
  /// to the hardware queue depth it registered.
  public let depth: UInt32

  private var requests: RingEndpoint
  private var completions: RingEndpoint
  private let slots: UnsafeMutableBufferPointer<BlockDriverAsyncSlot>
  private var freeHead: Int32 = -1
  private var completeHead: Int32 = -1
  private var completeTail: Int32 = -1
  /// One valid ring-head request consumed while every slot was occupied.
  /// This is not a second operation slab and not backend occupancy: it is
  /// the fixed handoff state needed because consuming a ring record cannot
  /// be undone. It is admitted before any later ring record once a slot
  /// exists, preserving consumption order without scanning or reallocating.
  private var heldRequest: BlockRequest?
  public private(set) var inFlightCount: UInt32 = 0
  public private(set) var retainedCompletionCount: UInt32 = 0
  private var terminalFault: (BlockDriverRingHalf, BlockDriverRingFault)?

  /// Attach the driver endpoints of one fresh pinned A.4 mapping to fixed
  /// initialized slot storage. Every slot must still be in its public initial
  /// state; the initializer links them into the free list exactly once. Nil
  /// means the epoch, endpoints or storage shape is not a fresh lane.
  public init?(
    queue: UInt32, epoch: UInt64, mapping: borrowing IoRingMapping,
    slots: UnsafeMutableBufferPointer<BlockDriverAsyncSlot>
  ) {
    guard epoch != 0, !slots.isEmpty, slots.count <= Int(Int32.max),
      let requestConsumer = mapping.endpoint(completion: false, producer: false),
      let completionProducer = mapping.endpoint(completion: true, producer: true)
    else { return nil }
    for index in slots.indices {
      guard slots[index].state == .empty, slots[index].id == 0,
        slots[index].nextFree == -1, slots[index].nextComplete == -1
      else { return nil }
    }
    self.queue = queue
    self.epoch = epoch
    self.depth = UInt32(slots.count)
    self.requests = requestConsumer
    self.completions = completionProducer
    self.slots = slots
    for index in slots.indices {
      slots[index].nextFree = index + 1 == slots.count ? -1 : Int32(index + 1)
    }
    freeHead = 0
  }

  /// Whether media completions are waiting for kernel completion-ring space.
  public var hasPendingCompletion: Bool { retainedCompletionCount != 0 }

  /// Whether either endpoint has latched terminal wire-contract evidence.
  public var isFailed: Bool { terminalFault != nil }

  /// Number of slots either in hardware flight or retaining unpublished
  /// completion evidence. This is admission evidence for the device owner;
  /// it never requires a scan of the slot slab. A held ring-head request is
  /// deliberately not included: it occupies no hardware submission slot.
  public var occupiedCount: UInt32 { inFlightCount + retainedCompletionCount }

  /// Whether one valid request has been consumed from the ring but not yet
  /// admitted to media because every slot was occupied. This is exact
  /// fixed-state evidence for the composition; it does not gate recovery,
  /// because the operation was never backend work and the scheduler replays
  /// it if the epoch is replaced before admission.
  public var hasUnadmittedRequest: Bool { heldRequest != nil }

  /// Set polling mode on both endpoint halves. Polling does not alter
  /// completion ownership or exact-once ordering.
  public mutating func setBusy(_ value: Bool) {
    requests.setBusy(value)
    completions.setBusy(value)
  }

  private mutating func linkCompletion(at index: Int, status: BlockStatus) {
    slots[index].status = status
    slots[index].state = .complete
    slots[index].nextComplete = -1
    if completeTail >= 0 {
      slots[Int(completeTail)].nextComplete = Int32(index)
    } else {
      completeHead = Int32(index)
    }
    completeTail = Int32(index)
    retainedCompletionCount += 1
  }

  private mutating func releasePublishedCompletion(at index: Int) {
    completeHead = slots[index].nextComplete
    if completeHead < 0 { completeTail = -1 }
    retainedCompletionCount -= 1
    slots[index].state = .empty
    slots[index].id = 0
    slots[index].status = .ok
    slots[index].nextComplete = -1
    slots[index].nextFree = freeHead
    freeHead = Int32(index)
  }

  /// Publish retained completions, oldest completion first, up to `budget`.
  /// A full completion ring leaves the complete list unchanged. A slot is
  /// reused only after its completion record has been transferred, preserving
  /// token uniqueness and exactly-once visibility.
  @discardableResult
  public mutating func publishCompletions(
    budget: UInt32
  ) -> BlockDriverAsyncCompletionDrain {
    if budget == 0 {
      return BlockDriverAsyncCompletionDrain(
        completions: 0, notifyCompletionPeer: false,
        remaining: retainedCompletionCount, stop: .budget)
    }
    if let fault = terminalFault {
      return BlockDriverAsyncCompletionDrain(
        completions: 0, notifyCompletionPeer: false,
        remaining: retainedCompletionCount,
        stop: .endpointFault(fault.0, fault.1))
    }

    var published: UInt32 = 0
    var notify = false
    var stop = BlockDriverRingStop.idle
    while published < budget, completeHead >= 0 {
      let index = Int(completeHead)
      let completion = BlockCompletion(
        id: slots[index].id, epoch: epoch, queue: queue,
        status: slots[index].status)
      switch completions.push(completion.record()) {
      case .transferred(let notifyPeer):
        releasePublishedCompletion(at: index)
        published += 1
        notify = notify || notifyPeer
      case .wait:
        stop = .completionCapacity
        return BlockDriverAsyncCompletionDrain(
          completions: published, notifyCompletionPeer: notify,
          remaining: retainedCompletionCount, stop: stop)
      case .wrongSide:
        terminalFault = (.completion, .wrongSide)
        return BlockDriverAsyncCompletionDrain(
          completions: published, notifyCompletionPeer: notify,
          remaining: retainedCompletionCount,
          stop: .endpointFault(.completion, .wrongSide))
      case .invalidPeer, .exhausted:
        terminalFault = (.completion, .invalidPeer)
        return BlockDriverAsyncCompletionDrain(
          completions: published, notifyCompletionPeer: notify,
          remaining: retainedCompletionCount,
          stop: .endpointFault(.completion, .invalidPeer))
      }
    }
    if published == budget, completeHead >= 0 { stop = .budget }
    return BlockDriverAsyncCompletionDrain(
      completions: published, notifyCompletionPeer: notify,
      remaining: retainedCompletionCount, stop: stop)
  }

  /// Report the hardware completion of one previously accepted token.
  ///
  /// False is exact evidence that the backend is confused or hostile: the
  /// token is outside the lane, was never accepted, or was already completed.
  /// The pair never searches by request id and never trusts media code to
  /// supply one. Completion records become visible only through the bounded
  /// publication drain.
  @discardableResult
  public mutating func finish(token: UInt32, status: BlockStatus) -> Bool {
    guard token < depth else { return false }
    let index = Int(token)
    guard slots[index].state == .inFlight else { return false }
    inFlightCount -= 1
    linkCompletion(at: index, status: status)
    return true
  }

  /// Perform one bounded asynchronous service turn.
  ///
  /// Completion publication is attempted before new request consumption and
  /// again with any remaining completion budget after newly started immediate
  /// completions. At most `requestBudget` kernel request records are consumed
  /// and at most `completionBudget` completion records are published. A
  /// malformed record is consumed even when no slot is free because it needs
  /// no submission resource. A valid record consumed behind full slots is
  /// held as the one fixed ring-head copy and admitted before any later ring
  /// record once a slot is freed; a zero request budget does not admit it,
  /// which is what lets recovery stop new media work after consumption.
  ///
  /// `start` receives a private validated request copy and the unique token
  /// of its slot. It must not reenter this pair. `.accepted` requires exactly
  /// one later `finish`; `.completed` means no media operation was started
  /// and the returned status is the operation's terminal evidence.
  @discardableResult
  public mutating func drain(
    requestBudget: UInt32, completionBudget: UInt32,
    start: (borrowing BlockRequest, UInt32) -> BlockDriverAsyncStart
  ) -> BlockDriverRingDrain {
    if requestBudget == 0 && completionBudget == 0 {
      return BlockDriverRingDrain(
        hasPendingCompletion: hasPendingCompletion, stop: .budget)
    }
    if let fault = terminalFault {
      return BlockDriverRingDrain(
        hasPendingCompletion: hasPendingCompletion,
        stop: .endpointFault(fault.0, fault.1))
    }

    var consumed: UInt32 = 0
    var served: UInt32 = 0
    var malformed: UInt32 = 0
    var published: UInt32 = 0
    var notifyRequestPeer = false
    var notifyCompletionPeer = false
    var completionCapacity = false
    var slotCapacity = false
    var endpointStop: BlockDriverRingStop? = nil

    func publish(_ budget: UInt32) {
      guard budget > published, endpointStop == nil else { return }
      let completionDrain = publishCompletions(budget: budget - published)
      published += completionDrain.completions
      notifyCompletionPeer = notifyCompletionPeer || completionDrain.notifyCompletionPeer
      switch completionDrain.stop {
      case .completionCapacity:
        completionCapacity = true
      case .endpointFault:
        endpointStop = completionDrain.stop
      default:
        break
      }
    }

    publish(completionBudget)

    func admit(_ request: BlockRequest) {
      let index = Int(freeHead)
      freeHead = slots[index].nextFree
      slots[index].nextFree = -1
      slots[index].id = request.id
      slots[index].state = .starting
      served += 1
      switch start(request, UInt32(index)) {
      case .accepted:
        slots[index].state = .inFlight
        inFlightCount += 1
      case .completed(let status):
        linkCompletion(at: index, status: status)
      }
    }

    service: while endpointStop == nil, consumed < requestBudget {
      // A valid record already consumed behind full slots is the ring's
      // logical head. Admit it before copying any later record, but never
      // when this turn has no request budget: recovery uses a zero budget to
      // mean that no further media work may start.
      if let held = heldRequest {
        guard freeHead >= 0 else {
          slotCapacity = true
          break service
        }
        heldRequest = nil
        admit(held)
        continue
      }
      var raw = RingRecord()
      switch requests.pop(into: &raw) {
      case .transferred(let notifyPeer):
        consumed += 1
        notifyRequestPeer = notifyRequestPeer || notifyPeer
        guard let request = BlockRequest(record: raw, epoch: epoch, queue: queue) else {
          malformed += 1
          continue
        }
        guard freeHead >= 0 else {
          // Consumption cannot be undone. Keep exactly this ring-head copy in
          // fixed state rather than dropping it, double-acknowledging it or
          // letting malformed traffic behind full media admission become
          // permanent backpressure.
          heldRequest = request
          slotCapacity = true
          break service
        }
        admit(request)
      case .wait:
        break service
      case .wrongSide:
        terminalFault = (.request, .wrongSide)
        endpointStop = .endpointFault(.request, .wrongSide)
        break service
      case .invalidPeer, .exhausted:
        terminalFault = (.request, .invalidPeer)
        endpointStop = .endpointFault(.request, .invalidPeer)
        break service
      }
    }

    publish(completionBudget)

    let stop: BlockDriverRingStop
    if let endpointStop {
      stop = endpointStop
    } else if completionCapacity {
      stop = .completionCapacity
    } else if slotCapacity {
      stop = .slotCapacity
    } else if consumed == requestBudget {
      stop = .budget
    } else {
      stop = .idle
    }
    return BlockDriverRingDrain(
      requests: consumed, served: served, malformed: malformed,
      completions: published, notifyRequestPeer: notifyRequestPeer,
      notifyCompletionPeer: notifyCompletionPeer,
      hasPendingCompletion: hasPendingCompletion, stop: stop)
  }
}
