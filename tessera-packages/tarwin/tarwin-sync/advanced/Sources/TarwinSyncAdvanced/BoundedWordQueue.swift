import TarwinSync

/// Accounting state pinned beside a `KernelBoundedWordQueue` by its caller.
///
/// `head` and `tail` are circular indexes into the value slab and `count` is
/// exact live occupancy. The outer gate serializes every mutation, so these
/// are plain words rather than a lock-free position protocol.
public struct KernelBoundedWordQueueState {
  fileprivate var head = 0
  fileprivate var tail = 0
  fileprivate var count = 0
  fileprivate var closed = false

  @_semantics("tarwin.context.any")
  public init() {}
}

/// Which side of a bounded word queue one sleeping ticket belongs to.
public enum BoundedWordQueueSide: UInt8, Equatable, Sendable {
  /// The ticket is a producer waiting for free value storage.
  case producer
  /// The ticket is a consumer waiting for a published value.
  case consumer
}

/// One exactly-once blocking admission to a bounded word queue.
///
/// The wrapped edge ticket remains module-private so a composition cannot
/// cancel or consume directly against one of the queue's private edge queues.
/// Owner-side consumption still matters: a slot whose wake has not been
/// consumed remains occupied fixed storage even though it is no longer queued.
public struct BoundedWordQueueTicket: Equatable, Sendable {
  /// Side whose admission edge created the ticket.
  public let side: BoundedWordQueueSide
  let wait: EdgeWaitTicket
}

/// Publication evidence frozen for one winning bounded-queue wait.
///
/// For a producer `.transferred` carries exact post-transfer occupancy: its
/// word is already in circular storage. For a consumer it carries the exact
/// word directly transferred or otherwise granted to that consumer. `.closed`
/// means the queue close edge won before the waiter's publication transfer;
/// it is deliberately not encoded in the data word, which may be any UInt64.
public enum BoundedWordWakeEvidence: Equatable, Sendable {
  case transferred(UInt64)
  case closed
}

/// The kind byte pinned beside one producer or consumer waiter slot.
private enum BoundedWordPublicationKind: UInt8 {
  case none = 0
  case transferred = 1
  case closed = 2
}

/// Result of enqueue admission that may sleep.
public enum BoundedWordEnqueueResult: Equatable {
  /// The value entered circular storage.
  case stored
  /// A consumer was already waiting and the value transferred directly into
  /// its frozen wake snapshot without ever occupying circular storage.
  case transferred
  /// The queue was full and the producer owns one exactly-once wait ticket.
  case queued(BoundedWordQueueTicket)
  /// The queue was full and fixed producer-wait storage had no free slot,
  /// including slots retained by unconsumed completed grants.
  case waitStorageFull
  /// The queue is closed. The word remains the caller's unpublished input.
  case closed
  /// The thread or context identity was zero.
  case invalid
}

/// Result of dequeue admission that may sleep.
public enum BoundedWordDequeueResult: Equatable {
  /// One value was removed exactly once. If a producer was waiting, its value
  /// entered the freed position inside the same gate edge.
  case value(UInt64)
  /// The queue was empty and the consumer owns one exactly-once wait ticket.
  case queued(BoundedWordQueueTicket)
  /// The queue was empty and fixed consumer-wait storage had no free slot,
  /// including slots retained by unconsumed completed wakes.
  case waitStorageFull
  /// The queue is closed and empty. Existing circular values remain
  /// drainable after close, so this is terminal evidence rather than merely
  /// the absence of a value at one instant.
  case closed
  /// The thread or context identity was zero.
  case invalid
}

/// Result of a nonblocking publication attempt.
public enum BoundedWordTryEnqueueResult: Equatable {
  case stored
  case transferred
  /// No free circular position and no waiting consumer existed at the edge.
  case full
  /// The queue is closed; publication was refused before mutation.
  case closed
}

/// Result of a nonblocking consumption attempt.
public enum BoundedWordTryDequeueResult: Equatable {
  case value(UInt64)
  /// No circular value and no directly waiting producer value existed at the
  /// edge. A producer cannot be queued unless the queue is full, so empty
  /// means no value was available anywhere in the composition.
  case empty
  /// The queue is closed and circular storage is empty.
  case closed
}

/// Exact evidence of one close transition.
public struct KernelBoundedWordQueueCloseReport: Equatable, Sendable {
  /// Buffered occupancy preserved for draining at the close edge.
  public let occupancy: Int
  /// Queued producers whose unpublished sends were terminated by close.
  public let closedProducers: Int
  /// Queued consumers terminated by close.
  public let closedConsumers: Int

  @_semantics("tarwin.context.any")
  public init(occupancy: Int, closedProducers: Int, closedConsumers: Int) {
    self.occupancy = occupancy
    self.closedProducers = closedProducers
    self.closedConsumers = closedConsumers
  }
}

/// Result of closing a bounded word queue.
public enum BoundedWordCloseResult: Equatable {
  /// This call performed the close edge and carried out every queued close
  /// publication in FIFO order on each side.
  case closed(KernelBoundedWordQueueCloseReport)
  /// An earlier close already won; no further waiter or publication exists
  /// for this call to terminate.
  case alreadyClosed
}

/// Timeout/cancellation resolution against typed frozen wake evidence.
public enum BoundedWordFinishResult: Equatable {
  /// Timeout or cancellation retracted a still queued ticket.
  case ended
  /// Publication or close had already won. The evidence is exact: transferred
  /// producer occupancy, a transferred consumer word, or close.
  case alreadyWoken(BoundedWordWakeEvidence)
  case stale
  case invalid
}

/// Owner-side consumption of typed frozen wake evidence.
public enum BoundedWordConsumeResult: Equatable {
  /// This owner consumed the winning edge and released its fixed waiter slot.
  case consumed(BoundedWordWakeEvidence)
  case notWoken
  case alreadyConsumed
  case stale
  case invalid
}

/// Why a nonblocking enqueue batch stopped consuming its input.
public enum BoundedWordBatchEnqueueStop: Equatable, Sendable {
  /// Every input word was accepted. This does not mean every word entered
  /// circular storage: direct consumer handoff is also acceptance.
  case complete
  /// At least one input word remains because circular storage was full and no
  /// consumer was queued at the serialized batch edge.
  case full
  /// The queue was already closed. No input word was accepted.
  case closed
}

/// Exact accounting for one serialized nonblocking enqueue batch.
public struct KernelBoundedWordQueueEnqueueBatchReport: Equatable, Sendable {
  /// Words consumed from the caller's input, exactly `stored + transferred`.
  public let accepted: Int
  /// Accepted words inserted into circular storage.
  public let stored: Int
  /// Accepted words transferred directly into frozen consumer wake evidence.
  public let transferred: Int
  public let stop: BoundedWordBatchEnqueueStop

  @_semantics("tarwin.context.any")
  public init(
    accepted: Int, stored: Int, transferred: Int,
    stop: BoundedWordBatchEnqueueStop
  ) {
    self.accepted = accepted
    self.stored = stored
    self.transferred = transferred
    self.stop = stop
  }
}

/// Why a nonblocking dequeue batch stopped filling its output.
public enum BoundedWordBatchDequeueStop: Equatable, Sendable {
  /// Every output position was filled. This is output-capacity evidence, not
  /// proof that the queue became empty.
  case complete
  /// The queue was open and had no circular value at the stopping edge.
  case empty
  /// The queue was closed and circular storage had drained at the stopping
  /// edge. Values already copied into the output remain exact.
  case closed
}

/// Exact accounting for one serialized nonblocking dequeue batch.
public struct KernelBoundedWordQueueDequeueBatchReport: Equatable, Sendable {
  /// Values copied into the caller's output. They occupy positions
  /// `0..<dequeued` in FIFO order.
  public let dequeued: Int
  /// Queued producer words transferred into circular storage because these
  /// removals freed positions. Each corresponds to one exact producer wake.
  public let producerTransfers: Int
  public let stop: BoundedWordBatchDequeueStop

  @_semantics("tarwin.context.any")
  public init(
    dequeued: Int, producerTransfers: Int,
    stop: BoundedWordBatchDequeueStop
  ) {
    self.dequeued = dequeued
    self.producerTransfers = producerTransfers
    self.stop = stop
  }
}

/// Gate-consistent occupancy and waiting-cardinality evidence.
public struct KernelBoundedWordQueueSnapshot: Equatable, Sendable {
  public let capacity: Int
  public let occupancy: Int
  public let queuedProducers: Int
  public let queuedConsumers: Int
  /// Whether the monotonic close edge has happened. Buffered values remain
  /// drainable after close; this bit is lifecycle evidence, not occupancy.
  public let closed: Bool

  @_semantics("tarwin.context.any")
  public init(
    capacity: Int,
    occupancy: Int,
    queuedProducers: Int,
    queuedConsumers: Int,
    closed: Bool = false
  ) {
    self.capacity = capacity
    self.occupancy = occupancy
    self.queuedProducers = queuedProducers
    self.queuedConsumers = queuedConsumers
    self.closed = closed
  }
}

/// Fixed-storage FIFO bounded word queue with exact sleeping edges.
///
/// This is the blocking counterpart of the fixed lock-free word rings. It is
/// for machine-internal streams whose producer or consumer absence is itself a
/// thread dependency rather than merely backpressure evidence. Values remain
/// words; wider payloads live in fixed external storage named by those words.
///
/// The outer accounting gate makes capacity, circular storage and waiting
/// admission one serialized edge. A consumer may queue only while occupancy is
/// zero, and a producer may queue only while occupancy is capacity. Those
/// invariants are preserved by direct transfer: an enqueue reaching a queued
/// consumer places the word in that consumer's frozen wake snapshot instead
/// of circular storage, while a dequeue reaching a queued producer copies the
/// producer's retained word into the freed circular position inside the same
/// gate edge. The exact FIFO wait order is therefore the data-transfer order;
/// no later producer can overtake the grant that freed its position and no
/// later consumer can overtake a direct handoff.
///
/// Cancellation follows the edge-wait lifecycle. Retracting a still queued
/// ticket means timeout or cancellation won. Failure to retract means the
/// transfer grant had already won: a producer's word is already published in
/// circular storage, or a consumer's word is already frozen in its wake
/// snapshot. The owner-side `consumeWake` edge is still required before that
/// fixed slot can be re-armed. The queue carries no priority inheritance,
/// because there is no single owner of free space or of a future publication.
/// Subsystems that know which peer is missing must represent that scheduling
/// policy explicitly.
///
/// Close is the monotonic teardown edge. It refuses future publication,
/// preserves already circular words for exact draining, terminates every
/// producer still waiting for space without publishing its retained word and
/// terminates every unsatisfied consumer. A producer grant that transferred
/// before close is never revoked. Because a word may be any UInt64, close is
/// not encoded as a reserved snapshot value: per-slot publication kind storage
/// makes transferred data and close evidence distinct even when the data is
/// zero or UInt64.max.
///
/// Nonblocking batch forms are the high-throughput surface for peers that
/// already have several machine words ready or several output positions
/// pinned. A batch is one serialized accounting edge, not a loop of separate
/// queue operations that other peers may interleave. Enqueue consumes an
/// exact input prefix and reports how much was stored versus directly
/// transferred; dequeue fills an exact output prefix and reports how many
/// queued producer grants it transferred in the same edge. This removes one
/// gate and interrupt-mask round trip per word while retaining the single-word
/// ownership and FIFO rules. Batch length is deliberately caller-selected:
/// work and interrupt latency are proportional to that batch, never to queue
/// history.
///
/// All circular storage, accounting state, waiter slots, per-producer
/// retained words and publication discriminators are caller-pinned. The
/// primitive allocates nothing, never
/// parks by itself and performs constant work per transfer except for the
/// bounded fixed work of removing one edge-queue waiter. Interrupt-safe forms
/// mask exactly the outer accounting edge; the private edge queues are never
/// entered without that outer edge, so one mask preserves the complete
/// composition order.
///
/// The caller's bounded architecture `pause` shapes only contention on the
/// short outer accounting gate. It never represents producer or consumer
/// waiting, which is exact FIFO admission followed by scheduler parking,
/// never runs on an uncontended gate fast path and cannot change value,
/// producer or consumer FIFO order because every mutation still occurs only
/// inside the gate. Interrupt forms run any lost gate retry inside the
/// caller's mask, so the closure remains bounded, non-sleeping, non-faulting
/// and non-allocating fixed work. Diagnostic snapshots and frozen-evidence
/// reads do not expose the hint.
public struct KernelBoundedWordQueue: ~Copyable {
  private let gate = KernelSpinLock(class: .blockingWordQueueState)
  private let state: AdvancedPinnedCell<KernelBoundedWordQueueState>
  private let values: AdvancedPinnedSlab<UInt64>
  private let producerValues: AdvancedPinnedSlab<UInt64>
  private let producerPublications: AdvancedPinnedSlab<UInt8>
  private let consumerPublications: AdvancedPinnedSlab<UInt8>
  private let producers: KernelEdgeWaitQueue
  private let consumers: KernelEdgeWaitQueue

  /// Create a bounded queue over caller-pinned state and storage by adopting
  /// two empty edge wait queues. After adoption both queues are private to
  /// this value. `producerValues` and both publication slabs must have exactly
  /// their corresponding edge queue's fixed sleeper capacity. Producer values
  /// retain each queued producer's word so a later dequeue can transfer the
  /// oldest word without resampling caller state. The publication slabs carry
  /// the transfer/close discriminator that cannot be encoded in an arbitrary
  /// word. The value slab is the complete circular capacity and must be
  /// nonempty.
  // Invariant: The caller's promise, taken once (see the type's comment):
  // the storage is initialized, pinned and reached only through this value
  // for as long as it exists.
  @_semantics("tarwin.context.any")
  public init?(
    state: UnsafeMutablePointer<KernelBoundedWordQueueState>,
    values: UnsafeMutableBufferPointer<UInt64>,
    producerValues: UnsafeMutableBufferPointer<UInt64>,
    producerPublications: UnsafeMutableBufferPointer<UInt8>,
    consumerPublications: UnsafeMutableBufferPointer<UInt8>,
    producerQueue: consuming KernelEdgeWaitQueue,
    consumerQueue: consuming KernelEdgeWaitQueue
  ) {
    guard let values = unsafe AdvancedPinnedSlab(values),
      let producerValues = unsafe AdvancedPinnedSlab(producerValues),
      let producerPublications = unsafe AdvancedPinnedSlab(producerPublications),
      let consumerPublications = unsafe AdvancedPinnedSlab(consumerPublications),
      producerValues.count == producerQueue.capacity(),
      producerPublications.count == producerQueue.capacity(),
      consumerPublications.count == consumerQueue.capacity()
    else { return nil }
    let state = unsafe AdvancedPinnedCell(state)
    state.pointee = KernelBoundedWordQueueState()
    for index in values.indices { values[index] = 0 }
    for index in producerValues.indices { producerValues[index] = 0 }
    for index in producerPublications.indices {
      producerPublications[index] = BoundedWordPublicationKind.none.rawValue
    }
    for index in consumerPublications.indices {
      consumerPublications[index] = BoundedWordPublicationKind.none.rawValue
    }
    self.state = state
    self.values = values
    self.producerValues = producerValues
    self.producerPublications = producerPublications
    self.consumerPublications = consumerPublications
    producers = consume producerQueue
    consumers = consume consumerQueue
  }

  // Caller holds the gate. Store one word in the circular position whose
  // existence the caller has already proven or reserved.
  @_semantics("tarwin.context.any")
  private borrowing func storeLocked(_ value: UInt64) {
    values[state.pointee.tail] = value
    state.pointee.tail += 1
    if state.pointee.tail == values.count { state.pointee.tail = 0 }
    state.pointee.count += 1
  }

  // Caller holds the gate and has proven occupancy. Copy out the oldest word
  // and erase its fixed storage so stale object tokens cannot be re-read.
  @_semantics("tarwin.context.any")
  private borrowing func takeLocked() -> UInt64 {
    let index = state.pointee.head
    let value = values[index]
    values[index] = 0
    state.pointee.head += 1
    if state.pointee.head == values.count { state.pointee.head = 0 }
    state.pointee.count -= 1
    return value
  }

  // Caller holds the outer gate. Decode the publication kind pinned beside
  // the exact woken slot. The outer gate prevents re-arming between the edge
  // queue's completion and this decode, so `.none` or corruption is invalid
  // evidence rather than a data word with a reserved value.
  @_semantics("tarwin.context.any")
  private borrowing func evidenceLocked(
    side: BoundedWordQueueSide,
    slot: Int,
    snapshot: UInt64
  ) -> BoundedWordWakeEvidence? {
    let kind: UInt8
    switch side {
    case .producer: kind = producerPublications[slot]
    case .consumer: kind = consumerPublications[slot]
    }
    switch kind {
    case BoundedWordPublicationKind.transferred.rawValue: return .transferred(snapshot)
    case BoundedWordPublicationKind.closed.rawValue: return .closed
    default: return nil
    }
  }

  // Caller holds the outer gate. Clear the publication discriminator at the
  // exact owner-side consumption edge, or when timeout/cancellation retracts
  // a live ticket before publication.
  @_semantics("tarwin.context.any")
  private borrowing func clearPublicationLocked(_ ticket: BoundedWordQueueTicket) {
    switch ticket.side {
    case .producer:
      producerPublications[ticket.wait.slot] = BoundedWordPublicationKind.none.rawValue
    case .consumer:
      consumerPublications[ticket.wait.slot] = BoundedWordPublicationKind.none.rawValue
    }
  }

  // Caller holds the outer gate. Wake the oldest producer, if any, and move
  // its retained word into circular storage before scheduler wake evidence is
  // published. `snapshot` is the exact post-transfer occupancy, which equals
  // the occupancy before the dequeue that created the free position.
  @_semantics("tarwin.context.any")
  private borrowing func transferOldestProducerLocked(
    snapshot: UInt64,
    ready: (EdgeWake) -> Void
  ) -> UInt32 {
    producers.wake(count: 1, snapshot: snapshot) { wake in
      let slot = wake.ticket.slot
      let value = producerValues[slot]
      producerValues[slot] = 0
      producerPublications[slot] = BoundedWordPublicationKind.transferred.rawValue
      storeLocked(value)
      ready(wake)
    }
  }

  // Caller holds the gate. Directly transfer one publication to the oldest
  // waiting consumer. The snapshot is the word itself, so consumer wake
  // evidence carries the exact publication rather than a later resample.
  @_semantics("tarwin.context.any")
  private borrowing func transferToConsumerLocked(
    _ value: UInt64,
    ready: (EdgeWake) -> Void
  ) -> UInt32 {
    consumers.wake(count: 1, snapshot: value) { wake in
      consumerPublications[wake.ticket.slot] =
        BoundedWordPublicationKind.transferred.rawValue
      ready(wake)
    }
  }

  @_semantics("tarwin.context.any")
  private borrowing func tryEnqueueCritical(
    _ value: UInt64,
    ready: (EdgeWake) -> Void
  ) -> BoundedWordTryEnqueueResult {
    guard !state.pointee.closed else { return .closed }
    if consumers.queuedCount() != 0 {
      let woken = transferToConsumerLocked(value, ready: ready)
      if woken == 1 { return .transferred }
      // The outer edge makes this unreachable for a well-formed private queue.
      // Falling through to circular storage is still value-preserving if the
      // fixed queue's storage were corrupted by a contract violation.
    }
    guard state.pointee.count != values.count else { return .full }
    storeLocked(value)
    return .stored
  }

  /// Publish without sleeping. `.full` leaves ownership of the word with the
  /// caller and mutates neither circular storage nor waiter state.
  @_semantics("tarwin.context.any")
  public borrowing func tryEnqueue(
    _ value: UInt64,
    ready: (EdgeWake) -> Void = { _ in }
  ) -> BoundedWordTryEnqueueResult {
    tryEnqueue(pause: {}, value, ready: ready)
  }

  /// Architecture-shaped form; the hint shapes only lost accounting-gate retries.
  @_semantics("tarwin.context.any")
  public borrowing func tryEnqueue(
    pause: () -> Void,
    _ value: UInt64,
    ready: (EdgeWake) -> Void = { _ in }
  ) -> BoundedWordTryEnqueueResult {
    gate.lock(pause: pause)
    let result = tryEnqueueCritical(value, ready: ready)
    gate.unlock()
    return result
  }

  /// Interrupt-safe nonblocking publication. The architecture mask covers
  /// exactly the capacity/direct-transfer accounting edge.
  @_semantics("tarwin.context.any")
  public borrowing func tryEnqueueInterrupts(
    _ value: UInt64,
    ready: (EdgeWake) -> Void = { _ in },
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BoundedWordTryEnqueueResult {
    tryEnqueueInterrupts(pause: {}, value, ready: ready, mask: mask, restore: restore)
  }

  /// Architecture-shaped form; the hint shapes only lost accounting-gate retries.
  @_semantics("tarwin.context.any")
  public borrowing func tryEnqueueInterrupts(
    pause: () -> Void,
    _ value: UInt64,
    ready: (EdgeWake) -> Void = { _ in },
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BoundedWordTryEnqueueResult {
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = tryEnqueueCritical(value, ready: ready)
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  // Caller holds the outer gate. Consume as much of the caller-selected
  // batch as the exact capacity/consumer edge permits. Input indexing and word
  // copies are simple fixed work; no caller closure runs here.
  @_semantics("tarwin.context.any")
  private borrowing func tryEnqueueBatchCritical(
    _ input: UnsafeBufferPointer<UInt64>,
    ready: (EdgeWake) -> Void
  ) -> KernelBoundedWordQueueEnqueueBatchReport {
    guard input.count != 0 else {
      return KernelBoundedWordQueueEnqueueBatchReport(
        accepted: 0, stored: 0, transferred: 0, stop: .complete)
    }
    guard !state.pointee.closed else {
      return KernelBoundedWordQueueEnqueueBatchReport(
        accepted: 0, stored: 0, transferred: 0, stop: .closed)
    }
    var accepted = 0
    var stored = 0
    var transferred = 0
    var stop = BoundedWordBatchEnqueueStop.complete
    while accepted < input.count {
      let value = unsafe input[accepted]
      var direct = false
      if consumers.queuedCount() != 0 {
        direct = transferToConsumerLocked(value, ready: ready) == 1
      }
      if direct {
        transferred += 1
      } else {
        guard state.pointee.count != values.count else {
          stop = .full
          break
        }
        storeLocked(value)
        stored += 1
      }
      accepted += 1
    }
    return KernelBoundedWordQueueEnqueueBatchReport(
      accepted: accepted, stored: stored, transferred: transferred, stop: stop)
  }

  /// Publish a caller-selected batch without sleeping, serialized as one
  /// accounting edge. Words are consumed in input order. Queued consumers
  /// receive direct frozen handoffs first; remaining words enter circular
  /// storage until capacity. On `.full`, positions from `report.accepted`
  /// onward remain the caller's unpublished input in their original order.
  /// Empty input is a complete no-op.
  ///
  /// The batch is atomic with respect to other queue operations, not a loop
  /// of independently interleaving single enqueues. Its cost is proportional
  /// to the caller-selected batch, never to queue history. Interrupt latency
  /// policy therefore belongs to the caller selecting the batch size. The
  /// input storage must remain owned, initialized and pinned for the call;
  /// the primitive copies words from it and never retains the pointer.
  @_semantics("tarwin.context.any")
  public borrowing func tryEnqueueBatch(
    _ input: UnsafeBufferPointer<UInt64>,
    ready: (EdgeWake) -> Void = { _ in }
  ) -> KernelBoundedWordQueueEnqueueBatchReport {
    unsafe tryEnqueueBatch(pause: {}, input, ready: ready)
  }

  /// Architecture-shaped form; the hint shapes only lost accounting-gate retries.
  @_semantics("tarwin.context.any")
  public borrowing func tryEnqueueBatch(
    pause: () -> Void,
    _ input: UnsafeBufferPointer<UInt64>,
    ready: (EdgeWake) -> Void = { _ in }
  ) -> KernelBoundedWordQueueEnqueueBatchReport {
    gate.lock(pause: pause)
    let result = unsafe tryEnqueueBatchCritical(input, ready: ready)
    gate.unlock()
    return result
  }

  /// Interrupt-safe batch publication. One mask covers the complete
  /// caller-selected accounting edge rather than one mask round trip per
  /// word; parking remains outside this nonblocking primitive.
  @_semantics("tarwin.context.any")
  public borrowing func tryEnqueueBatchInterrupts(
    _ input: UnsafeBufferPointer<UInt64>,
    ready: (EdgeWake) -> Void = { _ in },
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> KernelBoundedWordQueueEnqueueBatchReport {
    unsafe tryEnqueueBatchInterrupts(
      pause: {}, input, ready: ready, mask: mask, restore: restore)
  }

  /// Architecture-shaped form; the hint shapes only lost accounting-gate retries.
  @_semantics("tarwin.context.any")
  public borrowing func tryEnqueueBatchInterrupts(
    pause: () -> Void,
    _ input: UnsafeBufferPointer<UInt64>,
    ready: (EdgeWake) -> Void = { _ in },
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> KernelBoundedWordQueueEnqueueBatchReport {
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = unsafe tryEnqueueBatchCritical(input, ready: ready)
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  @_semantics("tarwin.context.any")
  private borrowing func enqueueCritical(
    _ value: UInt64,
    thread: UInt64,
    context: UInt64,
    ready: (EdgeWake) -> Void
  ) -> BoundedWordEnqueueResult {
    guard thread != 0, context != 0 else { return .invalid }
    switch tryEnqueueCritical(value, ready: ready) {
    case .stored: return .stored
    case .transferred: return .transferred
    case .closed: return .closed
    case .full:
      switch producers.prepare(thread: thread, context: context, sample: { nil }) {
      case .queued(let edgeTicket):
        producerValues[edgeTicket.slot] = value
        producerPublications[edgeTicket.slot] = BoundedWordPublicationKind.none.rawValue
        return .queued(BoundedWordQueueTicket(side: .producer, wait: edgeTicket))
      case .full: return .waitStorageFull
      case .satisfied, .invalid: return .invalid
      }
    }
  }

  /// Publish one word or commit this thread to the FIFO producer wait. The
  /// operation never parks by itself. If `.queued` is returned, the scheduler
  /// owns the park and the queue retains `value` beside the exact ticket so a
  /// later free position can transfer it without resampling mutable caller
  /// state.
  @_semantics("tarwin.context.any")
  public borrowing func enqueue(
    _ value: UInt64,
    thread: UInt64,
    context: UInt64,
    ready: (EdgeWake) -> Void = { _ in }
  ) -> BoundedWordEnqueueResult {
    enqueue(pause: {}, value, thread: thread, context: context, ready: ready)
  }

  /// Architecture-shaped form; the hint shapes only lost accounting-gate retries.
  @_semantics("tarwin.context.any")
  public borrowing func enqueue(
    pause: () -> Void,
    _ value: UInt64,
    thread: UInt64,
    context: UInt64,
    ready: (EdgeWake) -> Void = { _ in }
  ) -> BoundedWordEnqueueResult {
    gate.lock(pause: pause)
    let result = enqueueCritical(
      value, thread: thread, context: context, ready: ready)
    gate.unlock()
    return result
  }

  /// Interrupt-safe form of `enqueue`. Admission, direct consumer transfer,
  /// producer-value retention and wait insertion all occur inside the outer
  /// architecture-masked accounting edge; no park is added to that edge.
  @_semantics("tarwin.context.any")
  public borrowing func enqueueInterrupts(
    _ value: UInt64,
    thread: UInt64,
    context: UInt64,
    ready: (EdgeWake) -> Void = { _ in },
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BoundedWordEnqueueResult {
    enqueueInterrupts(
      pause: {}, value, thread: thread, context: context,
      ready: ready, mask: mask, restore: restore)
  }

  /// Architecture-shaped form; the hint shapes only lost accounting-gate retries.
  @_semantics("tarwin.context.any")
  public borrowing func enqueueInterrupts(
    pause: () -> Void,
    _ value: UInt64,
    thread: UInt64,
    context: UInt64,
    ready: (EdgeWake) -> Void = { _ in },
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BoundedWordEnqueueResult {
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = enqueueCritical(
      value, thread: thread, context: context, ready: ready)
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  @_semantics("tarwin.context.any")
  private borrowing func tryDequeueCritical(
    ready: (EdgeWake) -> Void
  ) -> BoundedWordTryDequeueResult {
    guard state.pointee.count != 0 else {
      return state.pointee.closed ? .closed : .empty
    }
    let occupancyBeforeTake = state.pointee.count
    let value = takeLocked()
    if producers.queuedCount() != 0 {
      _ = transferOldestProducerLocked(
        snapshot: UInt64(occupancyBeforeTake), ready: ready)
    }
    return .value(value)
  }

  /// Consume without sleeping. `.empty` means no circular value existed. A
  /// producer cannot be waiting in that state because producer waits exist
  /// only while circular storage is full.
  @_semantics("tarwin.context.any")
  public borrowing func tryDequeue(
    ready: (EdgeWake) -> Void = { _ in }
  ) -> BoundedWordTryDequeueResult {
    tryDequeue(pause: {}, ready: ready)
  }

  /// Architecture-shaped form; the hint shapes only lost accounting-gate retries.
  @_semantics("tarwin.context.any")
  public borrowing func tryDequeue(
    pause: () -> Void,
    ready: (EdgeWake) -> Void = { _ in }
  ) -> BoundedWordTryDequeueResult {
    gate.lock(pause: pause)
    let result = tryDequeueCritical(ready: ready)
    gate.unlock()
    return result
  }

  /// Interrupt-safe nonblocking consumption. The mask covers the exact value
  /// removal and any same-edge producer grant/insertion.
  @_semantics("tarwin.context.any")
  public borrowing func tryDequeueInterrupts(
    ready: (EdgeWake) -> Void = { _ in },
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BoundedWordTryDequeueResult {
    tryDequeueInterrupts(pause: {}, ready: ready, mask: mask, restore: restore)
  }

  /// Architecture-shaped form; the hint shapes only lost accounting-gate retries.
  @_semantics("tarwin.context.any")
  public borrowing func tryDequeueInterrupts(
    pause: () -> Void,
    ready: (EdgeWake) -> Void = { _ in },
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BoundedWordTryDequeueResult {
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = tryDequeueCritical(ready: ready)
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  // Caller holds the outer gate. Fill as much of the caller-selected output
  // as the exact occupancy edge permits. Every copied value precedes any
  // retained-producer insertion into the position its removal freed.
  @_semantics("tarwin.context.any")
  private borrowing func tryDequeueBatchCritical(
    into output: UnsafeMutableBufferPointer<UInt64>,
    ready: (EdgeWake) -> Void
  ) -> KernelBoundedWordQueueDequeueBatchReport {
    guard output.count != 0 else {
      return KernelBoundedWordQueueDequeueBatchReport(
        dequeued: 0, producerTransfers: 0, stop: .complete)
    }
    var dequeued = 0
    var producerTransfers = 0
    var stop = BoundedWordBatchDequeueStop.complete
    while dequeued < output.count {
      guard state.pointee.count != 0 else {
        stop = state.pointee.closed ? .closed : .empty
        break
      }
      let occupancyBeforeTake = state.pointee.count
      unsafe output[dequeued] = takeLocked()
      dequeued += 1
      if producers.queuedCount() != 0 {
        producerTransfers += Int(transferOldestProducerLocked(
          snapshot: UInt64(occupancyBeforeTake), ready: ready))
      }
    }
    return KernelBoundedWordQueueDequeueBatchReport(
      dequeued: dequeued, producerTransfers: producerTransfers, stop: stop)
  }

  /// Consume a caller-selected batch without sleeping, serialized as one
  /// accounting edge. Values occupy output positions `0..<report.dequeued` in
  /// exact FIFO order. Each removal that creates space transfers the oldest
  /// retained producer word into circular storage before that producer's wake
  /// evidence is published, so batch draining cannot overtake waiting
  /// producers or leave their grants to be raced for later.
  ///
  /// `.empty` means the open queue had no circular value at the stopping
  /// edge; `.closed` means the monotonic close edge had happened and circular
  /// storage had drained. Positions at or beyond `report.dequeued` are not
  /// part of the result. Empty output is a complete no-op. The batch is
  /// atomic with respect to other queue operations and costs in proportion to
  /// the caller-selected output capacity, never to queue history. The output
  /// storage must remain owned, initialized and pinned for the call; the
  /// primitive copies into its prefix and never retains the pointer.
  @_semantics("tarwin.context.any")
  public borrowing func tryDequeueBatch(
    into output: UnsafeMutableBufferPointer<UInt64>,
    ready: (EdgeWake) -> Void = { _ in }
  ) -> KernelBoundedWordQueueDequeueBatchReport {
    unsafe tryDequeueBatch(pause: {}, into: output, ready: ready)
  }

  /// Architecture-shaped form; the hint shapes only lost accounting-gate retries.
  @_semantics("tarwin.context.any")
  public borrowing func tryDequeueBatch(
    pause: () -> Void,
    into output: UnsafeMutableBufferPointer<UInt64>,
    ready: (EdgeWake) -> Void = { _ in }
  ) -> KernelBoundedWordQueueDequeueBatchReport {
    gate.lock(pause: pause)
    let result = unsafe tryDequeueBatchCritical(into: output, ready: ready)
    gate.unlock()
    return result
  }

  /// Interrupt-safe batch consumption. One mask covers the complete
  /// caller-selected removal and producer-transfer edge rather than one mask
  /// round trip per value.
  @_semantics("tarwin.context.any")
  public borrowing func tryDequeueBatchInterrupts(
    into output: UnsafeMutableBufferPointer<UInt64>,
    ready: (EdgeWake) -> Void = { _ in },
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> KernelBoundedWordQueueDequeueBatchReport {
    unsafe tryDequeueBatchInterrupts(
      pause: {}, into: output, ready: ready, mask: mask, restore: restore)
  }

  /// Architecture-shaped form; the hint shapes only lost accounting-gate retries.
  @_semantics("tarwin.context.any")
  public borrowing func tryDequeueBatchInterrupts(
    pause: () -> Void,
    into output: UnsafeMutableBufferPointer<UInt64>,
    ready: (EdgeWake) -> Void = { _ in },
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> KernelBoundedWordQueueDequeueBatchReport {
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = unsafe tryDequeueBatchCritical(into: output, ready: ready)
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  @_semantics("tarwin.context.any")
  private borrowing func dequeueCritical(
    thread: UInt64,
    context: UInt64,
    ready: (EdgeWake) -> Void
  ) -> BoundedWordDequeueResult {
    guard thread != 0, context != 0 else { return .invalid }
    switch tryDequeueCritical(ready: ready) {
    case .value(let value): return .value(value)
    case .closed: return .closed
    case .empty:
      switch consumers.prepare(thread: thread, context: context, sample: { nil }) {
      case .queued(let edgeTicket):
        consumerPublications[edgeTicket.slot] = BoundedWordPublicationKind.none.rawValue
        return .queued(BoundedWordQueueTicket(side: .consumer, wait: edgeTicket))
      case .full: return .waitStorageFull
      case .satisfied, .invalid: return .invalid
      }
    }
  }

  /// Consume one word or commit this thread to the FIFO consumer wait. The
  /// operation never parks by itself. A direct producer transfer wakes the
  /// consumer with the word frozen as the edge snapshot.
  @_semantics("tarwin.context.any")
  public borrowing func dequeue(
    thread: UInt64,
    context: UInt64,
    ready: (EdgeWake) -> Void = { _ in }
  ) -> BoundedWordDequeueResult {
    dequeue(pause: {}, thread: thread, context: context, ready: ready)
  }

  /// Architecture-shaped form; the hint shapes only lost accounting-gate retries.
  @_semantics("tarwin.context.any")
  public borrowing func dequeue(
    pause: () -> Void,
    thread: UInt64,
    context: UInt64,
    ready: (EdgeWake) -> Void = { _ in }
  ) -> BoundedWordDequeueResult {
    gate.lock(pause: pause)
    let result = dequeueCritical(thread: thread, context: context, ready: ready)
    gate.unlock()
    return result
  }

  /// Interrupt-safe form of `dequeue`. Removal, producer grant insertion and
  /// consumer admission are one outer architecture-masked accounting edge.
  @_semantics("tarwin.context.any")
  public borrowing func dequeueInterrupts(
    thread: UInt64,
    context: UInt64,
    ready: (EdgeWake) -> Void = { _ in },
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BoundedWordDequeueResult {
    dequeueInterrupts(
      pause: {}, thread: thread, context: context,
      ready: ready, mask: mask, restore: restore)
  }

  /// Architecture-shaped form; the hint shapes only lost accounting-gate retries.
  @_semantics("tarwin.context.any")
  public borrowing func dequeueInterrupts(
    pause: () -> Void,
    thread: UInt64,
    context: UInt64,
    ready: (EdgeWake) -> Void = { _ in },
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BoundedWordDequeueResult {
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = dequeueCritical(thread: thread, context: context, ready: ready)
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  // Caller holds the outer gate. Resolve timeout/cancellation and decode the
  // winning edge while slot reuse is still impossible.
  @_semantics("tarwin.context.any")
  private borrowing func finishCritical(
    _ ticket: BoundedWordQueueTicket,
    as end: EdgeWaitEnd
  ) -> BoundedWordFinishResult {
    let raw: EdgeWaitFinishResult
    switch ticket.side {
    case .producer: raw = producers.finish(ticket.wait, as: end)
    case .consumer: raw = consumers.finish(ticket.wait, as: end)
    }
    switch raw {
    case .ended:
      if ticket.side == .producer { producerValues[ticket.wait.slot] = 0 }
      clearPublicationLocked(ticket)
      return .ended
    case .alreadyWoken(let snapshot):
      guard let evidence = evidenceLocked(
        side: ticket.side, slot: ticket.wait.slot, snapshot: snapshot)
      else { return .invalid }
      return .alreadyWoken(evidence)
    case .stale: return .stale
    case .invalid: return .invalid
    }
  }

  // Caller holds the outer gate. Decode and consume one owner-side completion.
  @_semantics("tarwin.context.any")
  private borrowing func consumeCritical(
    _ ticket: BoundedWordQueueTicket
  ) -> BoundedWordConsumeResult {
    let raw: EdgeWakeConsumeResult
    switch ticket.side {
    case .producer: raw = producers.consumeWake(ticket.wait)
    case .consumer: raw = consumers.consumeWake(ticket.wait)
    }
    switch raw {
    case .consumed(let snapshot):
      guard let evidence = evidenceLocked(
        side: ticket.side, slot: ticket.wait.slot, snapshot: snapshot)
      else { return .invalid }
      clearPublicationLocked(ticket)
      return .consumed(evidence)
    case .notWoken: return .notWoken
    case .alreadyConsumed: return .alreadyConsumed
    case .stale: return .stale
    case .invalid: return .invalid
    }
  }

  // Caller holds the outer gate. Read typed evidence without consuming it.
  @_semantics("tarwin.context.any")
  private borrowing func wakeEvidenceCritical(
    _ ticket: BoundedWordQueueTicket
  ) -> BoundedWordWakeEvidence? {
    let snapshot: UInt64?
    switch ticket.side {
    case .producer: snapshot = producers.wakeSnapshot(ticket.wait)
    case .consumer: snapshot = consumers.wakeSnapshot(ticket.wait)
    }
    guard let snapshot else { return nil }
    return evidenceLocked(side: ticket.side, slot: ticket.wait.slot, snapshot: snapshot)
  }

  // Caller holds the outer gate. Close future publication and terminate every
  // queued unpublished producer and unsatisfied consumer. Buffered circular
  // words deliberately remain drainable; a producer whose word had already
  // transferred before close is not revoked either.
  @_semantics("tarwin.context.any")
  private borrowing func closeCritical(
    ready: (EdgeWake) -> Void
  ) -> BoundedWordCloseResult {
    guard !state.pointee.closed else { return .alreadyClosed }
    state.pointee.closed = true
    let closedProducers = Int(producers.wake(count: .max, snapshot: 0) { wake in
      let slot = wake.ticket.slot
      producerValues[slot] = 0
      producerPublications[slot] = BoundedWordPublicationKind.closed.rawValue
      ready(wake)
    })
    let closedConsumers = Int(consumers.wake(count: .max, snapshot: 0) { wake in
      consumerPublications[wake.ticket.slot] = BoundedWordPublicationKind.closed.rawValue
      ready(wake)
    })
    return .closed(
      KernelBoundedWordQueueCloseReport(
        occupancy: state.pointee.count,
        closedProducers: closedProducers,
        closedConsumers: closedConsumers))
  }

  /// Close the queue to future publication. Already buffered words remain
  /// drainable, while every producer still waiting for space and every
  /// consumer waiting for a word receives exact `.closed` wake evidence in
  /// FIFO order on its side. Close is monotonic and idempotent.
  @_semantics("tarwin.context.any")
  public borrowing func close(
    ready: (EdgeWake) -> Void = { _ in }
  ) -> BoundedWordCloseResult {
    close(pause: {}, ready: ready)
  }

  /// Architecture-shaped form; the hint shapes only lost accounting-gate retries.
  @_semantics("tarwin.context.any")
  public borrowing func close(
    pause: () -> Void,
    ready: (EdgeWake) -> Void = { _ in }
  ) -> BoundedWordCloseResult {
    gate.lock(pause: pause)
    let result = closeCritical(ready: ready)
    gate.unlock()
    return result
  }

  /// Interrupt-safe close. The mask covers the monotonic close transition and
  /// every exact waiter termination caused by that edge; it does not park or
  /// wake threads by itself beyond the bounded scheduler evidence callback.
  @_semantics("tarwin.context.any")
  public borrowing func closeInterrupts(
    ready: (EdgeWake) -> Void = { _ in },
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BoundedWordCloseResult {
    closeInterrupts(pause: {}, ready: ready, mask: mask, restore: restore)
  }

  /// Architecture-shaped form; the hint shapes only lost accounting-gate retries.
  @_semantics("tarwin.context.any")
  public borrowing func closeInterrupts(
    pause: () -> Void,
    ready: (EdgeWake) -> Void = { _ in },
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BoundedWordCloseResult {
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = closeCritical(ready: ready)
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  /// Resolve timeout or cancellation against an exact ticket. `.ended` means
  /// the end won while the ticket was still queued. `.alreadyWoken` means a
  /// transfer or close had already won and carries typed frozen evidence. A
  /// transferred producer word is in circular storage whether or not its
  /// thread ever resumes; a close-woken producer's word was not published.
  @_semantics("tarwin.context.any")
  public borrowing func finish(
    pause: () -> Void = {},
    _ ticket: BoundedWordQueueTicket,
    as end: EdgeWaitEnd
  ) -> BoundedWordFinishResult {
    gate.lock(pause: pause)
    let result = finishCritical(ticket, as: end)
    gate.unlock()
    return result
  }

  /// Interrupt-safe timeout/cancellation linearization. The mask covers the
  /// outer accounting edge as well as the private edge ticket's exactly-once
  /// finish, so cancellation cannot split a simultaneous transfer or close.
  @_semantics("tarwin.context.any")
  public borrowing func finishInterrupts(
    pause: () -> Void = {},
    _ ticket: BoundedWordQueueTicket,
    as end: EdgeWaitEnd,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BoundedWordFinishResult {
    let interruptTicket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = finishCritical(ticket, as: end)
    gate.unlockInterrupts(interruptTicket, restore: restore)
    return result
  }

  /// Consume the owner-side completion of a winning transfer or close. This
  /// is the edge that makes the fixed waiter slot reusable. Repeating it is
  /// explicit `.alreadyConsumed` evidence rather than a second publication.
  @_semantics("tarwin.context.any")
  public borrowing func consumeWake(
    pause: () -> Void = {},
    _ ticket: BoundedWordQueueTicket
  ) -> BoundedWordConsumeResult {
    gate.lock(pause: pause)
    let result = consumeCritical(ticket)
    gate.unlock()
    return result
  }

  /// Interrupt-safe owner-side wake consumption.
  @_semantics("tarwin.context.any")
  public borrowing func consumeWakeInterrupts(
    pause: () -> Void = {},
    _ ticket: BoundedWordQueueTicket,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BoundedWordConsumeResult {
    let interruptTicket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = consumeCritical(ticket)
    gate.unlockInterrupts(interruptTicket, restore: restore)
    return result
  }

  /// Typed frozen evidence for an unconsumed winning ticket, or nil when the
  /// ticket is not in that exact state. Callers must not replace this with a
  /// later queue sample: close and data transfer are both exact wake edges.
  @_semantics("tarwin.context.any")
  public borrowing func wakeEvidence(
    _ ticket: BoundedWordQueueTicket
  ) -> BoundedWordWakeEvidence? {
    gate.lock()
    let result = wakeEvidenceCritical(ticket)
    gate.unlock()
    return result
  }

  /// Interrupt-safe typed frozen-transfer evidence read.
  @_semantics("tarwin.context.any")
  public borrowing func wakeEvidenceInterrupts(
    _ ticket: BoundedWordQueueTicket,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BoundedWordWakeEvidence? {
    let interruptTicket = gate.lockInterrupts(mask: mask)
    let result = wakeEvidenceCritical(ticket)
    gate.unlockInterrupts(interruptTicket, restore: restore)
    return result
  }

  /// Exact gate-consistent occupancy and queued-cardinality evidence. A
  /// woken but unconsumed ticket is not queued; it still occupies the fixed
  /// edge storage visible through future `.waitStorageFull` outcomes.
  @_semantics("tarwin.context.any")
  public borrowing func snapshot() -> KernelBoundedWordQueueSnapshot {
    gate.lock()
    let result = KernelBoundedWordQueueSnapshot(
      capacity: values.count,
      occupancy: state.pointee.count,
      queuedProducers: producers.queuedCount(),
      queuedConsumers: consumers.queuedCount(),
      closed: state.pointee.closed)
    gate.unlock()
    return result
  }

  /// Interrupt-safe form of `snapshot`.
  @_semantics("tarwin.context.any")
  public borrowing func snapshotInterrupts(
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> KernelBoundedWordQueueSnapshot {
    let ticket = gate.lockInterrupts(mask: mask)
    let result = KernelBoundedWordQueueSnapshot(
      capacity: values.count,
      occupancy: state.pointee.count,
      queuedProducers: producers.queuedCount(),
      queuedConsumers: consumers.queuedCount(),
      closed: state.pointee.closed)
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  /// Immutable circular value capacity. This is storage shape rather than a
  /// live occupancy sample and therefore needs no gate.
  @_semantics("tarwin.context.any")
  public borrowing func capacity() -> Int {
    values.count
  }
}

/// Completion of a blocking bounded-queue publication.
public enum BlockingWordEnqueueEnd: Equatable, Sendable {
  /// The word was stored, directly transferred, or its queued grant won even
  /// if a timeout/cancellation answer raced that grant.
  case enqueued
  case timeout
  case cancelled
  /// Fixed producer-wait storage was full.
  case full
  /// Close won before the word was stored or transferred.
  case closed
  /// Invalid input or a scheduler machine violated exact-ticket consumption.
  case invalid
}

/// Completion of a blocking bounded-queue consumption.
public enum BlockingWordDequeueEnd: Equatable, Sendable {
  /// One word was consumed exactly once.
  case value(UInt64)
  case timeout
  case cancelled
  /// Fixed consumer-wait storage was full.
  case full
  /// Close won before a word was available to this consumer.
  case closed
  /// Invalid input or a scheduler machine violated exact-ticket consumption.
  case invalid
}

extension KernelBoundedWordQueue {
  @_semantics("tarwin.context.any")
  private borrowing func consumeWokenWordTicket(
    _ ticket: BoundedWordQueueTicket,
    pause: () -> Void
  ) -> BoundedWordWakeEvidence? {
    switch consumeWake(pause: pause, ticket) {
    case .consumed(let evidence): return evidence
    case .notWoken, .alreadyConsumed, .stale, .invalid: return nil
    }
  }

  @_semantics("tarwin.context.any")
  private borrowing func consumeWokenWordTicketInterrupts(
    _ ticket: BoundedWordQueueTicket,
    pause: () -> Void,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BoundedWordWakeEvidence? {
    switch consumeWakeInterrupts(pause: pause, ticket, mask: mask, restore: restore) {
    case .consumed(let evidence): return evidence
    case .notWoken, .alreadyConsumed, .stale, .invalid: return nil
    }
  }

  @_semantics("tarwin.context.any")
  private borrowing func producerBlockingEnd(
    after evidence: BoundedWordWakeEvidence?
  ) -> BlockingWordEnqueueEnd {
    guard let evidence else { return .invalid }
    switch evidence {
    case .transferred: return .enqueued
    case .closed: return .closed
    }
  }

  @_semantics("tarwin.context.any")
  private borrowing func consumerBlockingEnd(
    after evidence: BoundedWordWakeEvidence?
  ) -> BlockingWordDequeueEnd {
    guard let evidence else { return .invalid }
    switch evidence {
    case .transferred(let value): return .value(value)
    case .closed: return .closed
    }
  }

  /// Publish and, when circular storage is full, park through the scheduler
  /// boundary. A winning producer grant means the retained word was inserted
  /// by the consuming edge before the scheduler wake existed; returning
  /// `.enqueued` therefore never depends on the producer re-running its fast
  /// path or racing another producer for the position.
  @_semantics("tarwin.context.any")
  public borrowing func enqueueBlocking<M: EdgeWaitBlockingMachine>(
    pause: () -> Void = {},
    _ value: UInt64,
    thread: UInt64,
    context: UInt64,
    deadline: UInt64 = .max,
    machine: inout M
  ) -> BlockingWordEnqueueEnd {
    switch enqueue(pause: pause, value, thread: thread, context: context, ready: { wake in
      machine.wakeEdgeWait(wake)
    }) {
    case .stored, .transferred: return .enqueued
    case .waitStorageFull: return .full
    case .closed: return .closed
    case .invalid: return .invalid
    case .queued(let ticket):
      switch machine.parkEdgeWait(ticket.wait, deadline: deadline) {
      case .woken:
        return producerBlockingEnd(after: consumeWokenWordTicket(ticket, pause: pause))
      case .timeout:
        switch finish(pause: pause, ticket, as: .timeout) {
        case .ended: return .timeout
        case .alreadyWoken(_):
          return producerBlockingEnd(after: consumeWokenWordTicket(ticket, pause: pause))
        case .stale, .invalid: return .invalid
        }
      case .cancelled:
        switch finish(pause: pause, ticket, as: .cancelled) {
        case .ended: return .cancelled
        case .alreadyWoken(_):
          return producerBlockingEnd(after: consumeWokenWordTicket(ticket, pause: pause))
        case .stale, .invalid: return .invalid
        }
      }
    }
  }

  /// Interrupt-safe scheduler-boundary publication. The primitive masks only
  /// its accounting edges; the machine park remains outside the mask.
  @_semantics("tarwin.context.any")
  public borrowing func enqueueBlockingInterrupts<M: EdgeWaitBlockingMachine>(
    pause: () -> Void = {},
    _ value: UInt64,
    thread: UInt64,
    context: UInt64,
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingWordEnqueueEnd {
    switch enqueueInterrupts(
      pause: pause, value, thread: thread, context: context,
      ready: { wake in machine.wakeEdgeWait(wake) },
      mask: mask, restore: restore)
    {
    case .stored, .transferred: return .enqueued
    case .waitStorageFull: return .full
    case .closed: return .closed
    case .invalid: return .invalid
    case .queued(let ticket):
      switch machine.parkEdgeWait(ticket.wait, deadline: deadline) {
      case .woken:
        return producerBlockingEnd(
          after: consumeWokenWordTicketInterrupts(ticket, pause: pause, mask: mask, restore: restore))
      case .timeout:
        switch finishInterrupts(pause: pause, ticket, as: .timeout, mask: mask, restore: restore) {
        case .ended: return .timeout
        case .alreadyWoken(_):
          return producerBlockingEnd(
            after: consumeWokenWordTicketInterrupts(ticket, pause: pause, mask: mask, restore: restore))
        case .stale, .invalid: return .invalid
        }
      case .cancelled:
        switch finishInterrupts(pause: pause, ticket, as: .cancelled, mask: mask, restore: restore) {
        case .ended: return .cancelled
        case .alreadyWoken(_):
          return producerBlockingEnd(
            after: consumeWokenWordTicketInterrupts(ticket, pause: pause, mask: mask, restore: restore))
        case .stale, .invalid: return .invalid
        }
      }
    }
  }

  /// Consume and, when no value exists, park through the scheduler boundary.
  /// The returned word is the frozen wake snapshot even when a timeout or
  /// cancellation answer loses to the transfer edge.
  @_semantics("tarwin.context.any")
  public borrowing func dequeueBlocking<M: EdgeWaitBlockingMachine>(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    deadline: UInt64 = .max,
    machine: inout M
  ) -> BlockingWordDequeueEnd {
    switch dequeue(pause: pause, thread: thread, context: context, ready: { wake in
      machine.wakeEdgeWait(wake)
    }) {
    case .value(let value): return .value(value)
    case .waitStorageFull: return .full
    case .closed: return .closed
    case .invalid: return .invalid
    case .queued(let ticket):
      switch machine.parkEdgeWait(ticket.wait, deadline: deadline) {
      case .woken:
        return consumerBlockingEnd(after: consumeWokenWordTicket(ticket, pause: pause))
      case .timeout:
        switch finish(pause: pause, ticket, as: .timeout) {
        case .ended: return .timeout
        case .alreadyWoken(_):
          return consumerBlockingEnd(after: consumeWokenWordTicket(ticket, pause: pause))
        case .stale, .invalid: return .invalid
        }
      case .cancelled:
        switch finish(pause: pause, ticket, as: .cancelled) {
        case .ended: return .cancelled
        case .alreadyWoken(_):
          return consumerBlockingEnd(after: consumeWokenWordTicket(ticket, pause: pause))
        case .stale, .invalid: return .invalid
        }
      }
    }
  }

  /// Interrupt-safe scheduler-boundary consumption. Cancellation resolution
  /// and owner-side consumption cross the same masked primitive edges while
  /// the thread park remains scheduler work outside them.
  @_semantics("tarwin.context.any")
  public borrowing func dequeueBlockingInterrupts<M: EdgeWaitBlockingMachine>(
    pause: () -> Void = {},
    thread: UInt64,
    context: UInt64,
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingWordDequeueEnd {
    switch dequeueInterrupts(
      pause: pause, thread: thread, context: context,
      ready: { wake in machine.wakeEdgeWait(wake) },
      mask: mask, restore: restore)
    {
    case .value(let value): return .value(value)
    case .waitStorageFull: return .full
    case .closed: return .closed
    case .invalid: return .invalid
    case .queued(let ticket):
      switch machine.parkEdgeWait(ticket.wait, deadline: deadline) {
      case .woken:
        return consumerBlockingEnd(
          after: consumeWokenWordTicketInterrupts(ticket, pause: pause, mask: mask, restore: restore))
      case .timeout:
        switch finishInterrupts(pause: pause, ticket, as: .timeout, mask: mask, restore: restore) {
        case .ended: return .timeout
        case .alreadyWoken(_):
          return consumerBlockingEnd(
            after: consumeWokenWordTicketInterrupts(ticket, pause: pause, mask: mask, restore: restore))
        case .stale, .invalid: return .invalid
        }
      case .cancelled:
        switch finishInterrupts(pause: pause, ticket, as: .cancelled, mask: mask, restore: restore) {
        case .ended: return .cancelled
        case .alreadyWoken(_):
          return consumerBlockingEnd(
            after: consumeWokenWordTicketInterrupts(ticket, pause: pause, mask: mask, restore: restore))
        case .stale, .invalid: return .invalid
        }
      }
    }
  }

  /// Nonblocking publication with exact scheduler forwarding for any direct
  /// consumer handoff. The operation still never parks; `Blocking` in the
  /// name denotes the scheduler-boundary composition rather than a sleeping
  /// admission.
  @_semantics("tarwin.context.any")
  public borrowing func tryEnqueueBlocking<M: EdgeWaitBlockingMachine>(
    pause: () -> Void = {},
    _ value: UInt64,
    machine: inout M
  ) -> BoundedWordTryEnqueueResult {
    tryEnqueue(pause: pause, value) { wake in machine.wakeEdgeWait(wake) }
  }

  /// Interrupt-safe nonblocking publication and exact scheduler forwarding.
  @_semantics("tarwin.context.any")
  public borrowing func tryEnqueueBlockingInterrupts<M: EdgeWaitBlockingMachine>(
    pause: () -> Void = {},
    _ value: UInt64,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BoundedWordTryEnqueueResult {
    tryEnqueueInterrupts(
      pause: pause, value,
      ready: { wake in machine.wakeEdgeWait(wake) },
      mask: mask, restore: restore)
  }

  /// Serialized batch publication with exact scheduler forwarding for every
  /// direct consumer handoff. Batch admission remains nonblocking: words at
  /// or beyond `report.accepted` stay unpublished and caller-owned.
  @_semantics("tarwin.context.any")
  public borrowing func tryEnqueueBatchBlocking<M: EdgeWaitBlockingMachine>(
    pause: () -> Void = {},
    _ input: UnsafeBufferPointer<UInt64>,
    machine: inout M
  ) -> KernelBoundedWordQueueEnqueueBatchReport {
    unsafe tryEnqueueBatch(pause: pause, input) { wake in machine.wakeEdgeWait(wake) }
  }

  /// Interrupt-safe serialized batch publication and scheduler forwarding.
  @_semantics("tarwin.context.any")
  public borrowing func tryEnqueueBatchBlockingInterrupts<M: EdgeWaitBlockingMachine>(
    pause: () -> Void = {},
    _ input: UnsafeBufferPointer<UInt64>,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> KernelBoundedWordQueueEnqueueBatchReport {
    unsafe tryEnqueueBatchInterrupts(
      pause: pause, input,
      ready: { wake in machine.wakeEdgeWait(wake) },
      mask: mask, restore: restore)
  }

  /// Nonblocking consumption with exact scheduler forwarding for the oldest
  /// producer grant created by the freed circular position.
  @_semantics("tarwin.context.any")
  public borrowing func tryDequeueBlocking<M: EdgeWaitBlockingMachine>(
    pause: () -> Void = {},
    machine: inout M
  ) -> BoundedWordTryDequeueResult {
    tryDequeue(pause: pause) { wake in machine.wakeEdgeWait(wake) }
  }

  /// Interrupt-safe nonblocking consumption and exact scheduler forwarding.
  @_semantics("tarwin.context.any")
  public borrowing func tryDequeueBlockingInterrupts<M: EdgeWaitBlockingMachine>(
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BoundedWordTryDequeueResult {
    tryDequeueInterrupts(
      pause: pause,
      ready: { wake in machine.wakeEdgeWait(wake) },
      mask: mask, restore: restore)
  }

  /// Serialized batch consumption with exact scheduler forwarding for every
  /// retained-producer transfer caused by positions the batch frees.
  @_semantics("tarwin.context.any")
  public borrowing func tryDequeueBatchBlocking<M: EdgeWaitBlockingMachine>(
    pause: () -> Void = {},
    into output: UnsafeMutableBufferPointer<UInt64>,
    machine: inout M
  ) -> KernelBoundedWordQueueDequeueBatchReport {
    unsafe tryDequeueBatch(pause: pause, into: output) { wake in machine.wakeEdgeWait(wake) }
  }

  /// Interrupt-safe serialized batch consumption and scheduler forwarding.
  @_semantics("tarwin.context.any")
  public borrowing func tryDequeueBatchBlockingInterrupts<M: EdgeWaitBlockingMachine>(
    pause: () -> Void = {},
    into output: UnsafeMutableBufferPointer<UInt64>,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> KernelBoundedWordQueueDequeueBatchReport {
    unsafe tryDequeueBatchInterrupts(
      pause: pause,
      into: output,
      ready: { wake in machine.wakeEdgeWait(wake) },
      mask: mask, restore: restore)
  }

  /// Close future publication and forward every exact producer/consumer
  /// termination edge to the scheduler in the primitive's FIFO order.
  @_semantics("tarwin.context.any")
  public borrowing func closeBlocking<M: EdgeWaitBlockingMachine>(
    pause: () -> Void = {},
    machine: inout M
  ) -> BoundedWordCloseResult {
    close(pause: pause) { wake in machine.wakeEdgeWait(wake) }
  }

  /// Interrupt-safe close publication and exact scheduler forwarding.
  @_semantics("tarwin.context.any")
  public borrowing func closeBlockingInterrupts<M: EdgeWaitBlockingMachine>(
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BoundedWordCloseResult {
    closeInterrupts(
      pause: pause,
      ready: { wake in machine.wakeEdgeWait(wake) },
      mask: mask, restore: restore)
  }
}

/// Result of a scoped bounded-word-queue publication section. The body is
/// the work whose completion publishes the exact word the caller supplied
/// at entry; except for upfront invalid-thread refusal it runs exactly once
/// before the publication edge. `.enqueued` means the word was stored,
/// directly transferred, or its queued grant won even if a timeout or
/// cancellation answer raced that grant. `.timeout` and `.cancelled` mean
/// the exact producer ticket was retracted after the body, so the body
/// result exists but the word was never published. `.full` means fixed
/// producer-wait storage had no slot and `.closed` means close won before
/// the word was stored or transferred; both carry the body result because
/// the work happened even though its publication did not. `.invalid` is
/// zero-thread input refused before the body runs and therefore carries no
/// result.
///
/// This is completion assistance rather than circular-storage admission:
/// a throwing body still attempts exactly the same publication before the
/// error escapes, so a failed producer cannot silently strand a consumer
/// the composition had already represented as the work's continuation.
public enum BlockingScopedWordPublicationResult<R: ~Copyable>: ~Copyable {
  case enqueued(R)
  case timeout(R)
  case cancelled(R)
  case full(R)
  case closed(R)
  case invalid
}

/// Result of a scoped bounded-word-queue consumption section. `.value`
/// means exactly one word was consumed exactly once and the body ran exactly
/// once with that word as its input. Every other case is the exact
/// blocking-consumption evidence and means no word existed for this scope,
/// so the body did not run and no result exists. Consumption is complete
/// before the body: even when the body throws, no compensation publication
/// is possible because the exactly-once transfer edge already removed the
/// word from the queue, and manufacturing a replacement word would corrupt
/// the producer's ownership evidence.
public enum BlockingScopedWordConsumptionResult<R: ~Copyable>: ~Copyable {
  case value(R, word: UInt64)
  case timeout
  case cancelled
  case full
  case closed
  case invalid
}

/// Result of a scoped nonblocking bounded-word-queue publication section.
/// The body is the producing work whose completion attempts exactly one
/// publication of the caller-supplied word. `.stored` means the word entered
/// circular storage and `.transferred` means it moved directly into the
/// oldest waiting consumer's frozen wake snapshot. `.full` and `.closed` are
/// the exact nonblocking admission evidence; both carry the body result
/// because the producing work happened even though its word remained
/// unpublished and caller-owned. No thread identity, timeout, cancellation
/// or waiter-storage case exists because this scope never queues or parks.
public enum BlockingScopedWordTryPublicationResult<R: ~Copyable>: ~Copyable {
  case stored(R)
  case transferred(R)
  case full(R)
  case closed(R)
}

/// Result of a scoped nonblocking bounded-word-queue consumption section.
/// `.value` means exactly one word was consumed exactly once before the body
/// ran, and pairs the body result with that word. `.empty` and `.closed` are
/// the exact nonblocking admission evidence and run no body. No thread
/// identity, timeout, cancellation or waiter-storage case exists because
/// this scope never queues or parks. Consumption of a won word is complete
/// before the body: a throwing body cannot trigger compensation publication
/// without reordering or duplicating the stream.
public enum BlockingScopedWordTryConsumptionResult<R: ~Copyable>: ~Copyable {
  case value(R, word: UInt64)
  case empty
  case closed
}

/// Result of a scoped bounded-word-queue batch publication section.
/// `.published` pairs the body result with the exact serialized batch
/// report. The report is the complete evidence: `accepted` and the stored/
/// transferred split name how much of the input entered the queue, while
/// `stop` distinguishes complete publication, capacity exhaustion with an
/// unpublished caller-owned suffix and close before any publication. Batch
/// admission is deliberately nonblocking, so there are no timeout,
/// cancellation or fixed-wait-storage cases.
public enum BlockingScopedWordBatchPublicationResult<R: ~Copyable>: ~Copyable {
  case published(R, report: KernelBoundedWordQueueEnqueueBatchReport)
}

/// Result of a scoped bounded-word-queue batch consumption section.
/// `.consumed` pairs the body result with the exact serialized batch
/// report. The body has already received the consumed FIFO prefix whose
/// length is `report.dequeued`; `stop` distinguishes output-capacity
/// completion, open-queue emptiness and drained-close evidence. Batch
/// removal is deliberately nonblocking, so there are no timeout,
/// cancellation or fixed-wait-storage cases.
public enum BlockingScopedWordBatchConsumptionResult<R: ~Copyable>: ~Copyable {
  case consumed(R, report: KernelBoundedWordQueueDequeueBatchReport)
}

/// Result of a scoped bounded-word-queue close publication section.
/// `.closed` means this scope's publication edge won the monotonic close
/// transition and pairs the body result with the exact close report —
/// buffered occupancy preserved for draining plus the producer and consumer
/// terminations that edge caused. `.alreadyClosed` means an earlier close
/// had already won; the body result is exact evidence of completed work
/// whose terminating close was redundant rather than absent. Both cases
/// carry the body result because close publication has no input the scope
/// could refuse before the body runs: close carries neither a word nor a
/// waiting-thread identity.
public enum BlockingScopedWordCloseResult<R: ~Copyable>: ~Copyable {
  case closed(R, report: KernelBoundedWordQueueCloseReport)
  case alreadyClosed(R)
}

extension KernelBoundedWordQueue {
  /// Run `body` as the work whose completion publishes `word` and perform
  /// exactly that publication through the blocking adapter before returning,
  /// including when the body throws. A zero thread identifier is invalid
  /// input and is refused before the body runs because it can never
  /// constitute a producer. Otherwise the body runs outside every primitive
  /// gate, after which the scope publishes, parks as needed and resolves
  /// timeout or cancellation exactly as `enqueueBlocking` does.
  ///
  /// Normal return pairs the body value with the exact publication
  /// evidence. Timeout, cancellation, storage exhaustion and close therefore
  /// still carry that value: the work happened, but its word was never
  /// stored or transferred and remains caller-owned evidence. On throwing
  /// return the same publication and resolution happen before the error
  /// escapes.
  @_semantics("tarwin.context.any")
  public borrowing func withPublicationBlocking<M: EdgeWaitBlockingMachine, R: ~Copyable>(
    word: UInt64,
    thread: UInt64,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedWordPublicationResult<R> {
    guard thread != 0 else { return .invalid }
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = enqueueBlocking(
          pause: pause, word, thread: thread, context: context,
          deadline: deadline, machine: &machine)
      }
    }
    let value = try body()
    bodySucceeded = true

    switch enqueueBlocking(
      pause: pause, word, thread: thread, context: context,
      deadline: deadline, machine: &machine)
    {
    case .enqueued: return .enqueued(value)
    case .timeout: return .timeout(value)
    case .cancelled: return .cancelled(value)
    case .full: return .full(value)
    case .closed: return .closed(value)
    case .invalid:
      // Upfront validation admitted this exact thread; a contradiction here
      // is primitive or machine corruption rather than body evidence.
      preconditionFailure("scoped word publication contradicted validated admission input")
    }
  }

  /// Interrupt-safe form of `withPublicationBlocking`. The mask/restore
  /// pair wraps only the accounting-gate sections in publication, wake
  /// consumption and timeout or cancellation resolution. Neither scheduler
  /// parking nor the caller body is part of that architecture-masked
  /// interval.
  @_semantics("tarwin.context.any")
  public borrowing func withPublicationBlockingInterrupts<M: EdgeWaitBlockingMachine, R: ~Copyable>(
    word: UInt64,
    thread: UInt64,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedWordPublicationResult<R> {
    guard thread != 0 else { return .invalid }
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = enqueueBlockingInterrupts(
          pause: pause, word, thread: thread, context: context,
          deadline: deadline, machine: &machine, mask: mask, restore: restore)
      }
    }
    let value = try body()
    bodySucceeded = true

    switch enqueueBlockingInterrupts(
      pause: pause, word, thread: thread, context: context,
      deadline: deadline, machine: &machine, mask: mask, restore: restore)
    {
    case .enqueued: return .enqueued(value)
    case .timeout: return .timeout(value)
    case .cancelled: return .cancelled(value)
    case .full: return .full(value)
    case .closed: return .closed(value)
    case .invalid:
      preconditionFailure("scoped word publication contradicted validated admission input")
    }
  }

  /// Consume exactly one word through the blocking adapter and run `body`
  /// once with that word. The scope performs consumption before the body
  /// because the word is the work's input; a timeout, cancellation, full
  /// consumer-wait storage, close or invalid input means no word exists for
  /// this scope and the body does not run. On normal return the body value
  /// is paired with the exact consumed word.
  ///
  /// When the body throws, the error escapes without any compensating
  /// publication: the exactly-once consumption edge already transferred
  /// ownership of the word to this scope, and re-inserting it would reorder
  /// the circular stream and duplicate what a later consumer may already
  /// have been granted. Compositions that need exact retry or dead-letter
  /// handling perform it above this scope with the word they can still
  /// observe through the throwing body's own evidence.
  @_semantics("tarwin.context.any")
  public borrowing func withConsumptionBlocking<M: EdgeWaitBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    _ body: (UInt64) throws -> R
  ) rethrows -> BlockingScopedWordConsumptionResult<R> {
    switch dequeueBlocking(
      pause: pause, thread: thread, context: context,
      deadline: deadline, machine: &machine)
    {
    case .value(let word):
      return .value(try body(word), word: word)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .closed: return .closed
    case .invalid: return .invalid
    }
  }

  /// Interrupt-safe form of `withConsumptionBlocking`. The mask/restore
  /// pair wraps only the accounting-gate sections in consumption, wake
  /// consumption and timeout or cancellation resolution. Neither scheduler
  /// parking nor the caller body is part of that architecture-masked
  /// interval.
  @_semantics("tarwin.context.any")
  public borrowing func withConsumptionBlockingInterrupts<M: EdgeWaitBlockingMachine, R: ~Copyable>(
    thread: UInt64,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: (UInt64) throws -> R
  ) rethrows -> BlockingScopedWordConsumptionResult<R> {
    switch dequeueBlockingInterrupts(
      pause: pause, thread: thread, context: context,
      deadline: deadline, machine: &machine, mask: mask, restore: restore)
    {
    case .value(let word):
      return .value(try body(word), word: word)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .closed: return .closed
    case .invalid: return .invalid
    }
  }

  /// Run `body` as the work whose completion attempts exactly one
  /// nonblocking publication of `word`, then perform that publication through
  /// the scheduler-forwarding adapter before returning, including when the
  /// body throws. The body runs outside every primitive gate. Because the
  /// publication edge is deliberately nonblocking, fullness and close are
  /// exact evidence rather than admission into waiter storage; the operation
  /// never names a thread, spins, queues or parks.
  ///
  /// Normal return pairs the body value with the exact transfer evidence.
  /// `.stored` and `.transferred` both mean the queue accepted the word;
  /// `.full` and `.closed` mean it remained unpublished caller-owned input.
  /// A waiting consumer handoff is forwarded to the same machine inside the
  /// publication edge. On throwing return the same nonblocking publication
  /// happens before the error escapes, so producer failure cannot silently
  /// drop a word the composition had already represented as completed work.
  @_semantics("tarwin.context.any")
  public borrowing func withTryPublicationBlocking<M: EdgeWaitBlockingMachine, R: ~Copyable>(
    word: UInt64,
    pause: () -> Void = {},
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedWordTryPublicationResult<R> {
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = tryEnqueueBlocking(pause: pause, word, machine: &machine)
      }
    }
    let value = try body()
    bodySucceeded = true

    switch tryEnqueueBlocking(pause: pause, word, machine: &machine) {
    case .stored: return .stored(value)
    case .transferred: return .transferred(value)
    case .full: return .full(value)
    case .closed: return .closed(value)
    }
  }

  /// Interrupt-safe form of `withTryPublicationBlocking`. The mask/restore
  /// pair wraps only the nonblocking publication and any direct consumer
  /// wake forwarding edge; the arbitrary caller body is never part of that
  /// architecture-masked interval.
  @_semantics("tarwin.context.any")
  public borrowing func withTryPublicationBlockingInterrupts<M: EdgeWaitBlockingMachine, R: ~Copyable>(
    word: UInt64,
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedWordTryPublicationResult<R> {
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = tryEnqueueBlockingInterrupts(
          pause: pause, word, machine: &machine, mask: mask, restore: restore)
      }
    }
    let value = try body()
    bodySucceeded = true

    switch tryEnqueueBlockingInterrupts(
      pause: pause, word, machine: &machine, mask: mask, restore: restore)
    {
    case .stored: return .stored(value)
    case .transferred: return .transferred(value)
    case .full: return .full(value)
    case .closed: return .closed(value)
    }
  }

  /// Consume exactly one word through the nonblocking scheduler-forwarding
  /// adapter and run `body` once with it. The consumption edge completes
  /// before the body because the word is the work's input. Empty and drained-
  /// closed evidence run no body. A producer wake caused by freeing circular
  /// storage is forwarded to the same machine inside the consumption edge.
  ///
  /// When the body throws, the error escapes without any compensating
  /// publication for the same exactly-once ownership reason as the blocking
  /// scoped consumption form: the word already belongs to this scope and
  /// reinsertion would reorder the circular stream or duplicate a later
  /// consumer's grant.
  @_semantics("tarwin.context.any")
  public borrowing func withTryConsumptionBlocking<M: EdgeWaitBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    machine: inout M,
    _ body: (UInt64) throws -> R
  ) rethrows -> BlockingScopedWordTryConsumptionResult<R> {
    switch tryDequeueBlocking(pause: pause, machine: &machine) {
    case .value(let word):
      return .value(try body(word), word: word)
    case .empty: return .empty
    case .closed: return .closed
    }
  }

  /// Interrupt-safe form of `withTryConsumptionBlocking`. The mask/restore
  /// pair wraps only the nonblocking consumption and any producer-grant wake
  /// forwarding edge; the arbitrary caller body is never part of that
  /// architecture-masked interval.
  @_semantics("tarwin.context.any")
  public borrowing func withTryConsumptionBlockingInterrupts<M: EdgeWaitBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: (UInt64) throws -> R
  ) rethrows -> BlockingScopedWordTryConsumptionResult<R> {
    switch tryDequeueBlockingInterrupts(
      pause: pause, machine: &machine, mask: mask, restore: restore)
    {
    case .value(let word):
      return .value(try body(word), word: word)
    case .empty: return .empty
    case .closed: return .closed
    }
  }

  /// Run `body` as the work whose completion publishes the exact caller-
  /// supplied word batch, then perform that serialized nonblocking batch
  /// publication before returning, including when the body throws. The input
  /// storage is the batch itself: the caller must initialize and pin it before
  /// entry, freeze its contents before the body starts and neither mutate nor
  /// reuse that storage until this operation has performed its publication.
  /// The primitive copies no defensive batch because kernel scoped sections
  /// cannot allocate; violating the freeze is caller-contract corruption.
  /// The body runs outside every primitive gate. Publication is one atomic
  /// accounting edge rather than a loop of single-word operations: direct consumer
  /// handoffs are forwarded to the machine in FIFO order, circular storage
  /// accepts the remaining prefix until capacity, and words at or beyond
  /// `report.accepted` remain unpublished caller-owned input.
  ///
  /// Empty input is the primitive's complete empty publication, so the body
  /// still runs exactly once and the returned report has `accepted == 0` and
  /// `.complete`. This scope adds no sleeping admission: capacity exhaustion
  /// and close are exact report evidence rather than hidden blocking or
  /// partial retry. On throwing return the same batch publication happens
  /// before the error escapes, giving failed batch production the same
  /// completion assistance as the single-word scoped form.
  @_semantics("tarwin.context.any")
  public borrowing func withPublicationBatchBlocking<M: EdgeWaitBlockingMachine, R: ~Copyable>(
    words input: UnsafeBufferPointer<UInt64>,
    pause: () -> Void = {},
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedWordBatchPublicationResult<R> {
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = unsafe tryEnqueueBatchBlocking(pause: pause, input, machine: &machine)
      }
    }
    let value = try body()
    bodySucceeded = true
    let report = unsafe tryEnqueueBatchBlocking(pause: pause, input, machine: &machine)
    return .published(value, report: report)
  }

  /// Interrupt-safe form of `withPublicationBatchBlocking`. One mask/restore
  /// pair wraps the complete caller-selected accounting edge exactly as in
  /// `tryEnqueueBatchBlockingInterrupts`; the arbitrary caller body is never
  /// part of that architecture-masked interval.
  @_semantics("tarwin.context.any")
  public borrowing func withPublicationBatchBlockingInterrupts<M: EdgeWaitBlockingMachine, R: ~Copyable>(
    words input: UnsafeBufferPointer<UInt64>,
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedWordBatchPublicationResult<R> {
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = unsafe tryEnqueueBatchBlockingInterrupts(
          pause: pause, input, machine: &machine, mask: mask, restore: restore)
      }
    }
    let value = try body()
    bodySucceeded = true
    let report = unsafe tryEnqueueBatchBlockingInterrupts(
      pause: pause, input, machine: &machine, mask: mask, restore: restore)
    return .published(value, report: report)
  }

  /// Consume one serialized nonblocking batch into `output` and run `body`
  /// once with the exact consumed FIFO prefix. The batch edge completes
  /// before the body because those words are the work's input. The buffer
  /// passed to the body starts at `output` and has length
  /// `report.dequeued`; positions outside that prefix are not consumption
  /// evidence. The pointer is valid only for the body invocation and must
  /// not be stored or used after it returns.
  ///
  /// Empty output is the primitive's complete empty consumption, so the body
  /// runs once with an empty prefix and the returned report has
  /// `dequeued == 0` and `.complete`. When the body throws, the error escapes
  /// without compensation publication: every word in the prefix was already
  /// removed exactly once, and re-inserting it would reorder the stream and
  /// can duplicate a later consumer's grant. Compositions needing retry or
  /// dead-letter policy must carry that policy in the throwing body's own
  /// evidence.
  @_semantics("tarwin.context.any")
  public borrowing func withConsumptionBatchBlocking<M: EdgeWaitBlockingMachine, R: ~Copyable>(
    into output: UnsafeMutableBufferPointer<UInt64>,
    pause: () -> Void = {},
    machine: inout M,
    _ body: (UnsafeBufferPointer<UInt64>) throws -> R
  ) rethrows -> BlockingScopedWordBatchConsumptionResult<R> {
    let report = unsafe tryDequeueBatchBlocking(pause: pause, into: output, machine: &machine)
    precondition(
      report.dequeued <= output.count,
      "bounded word batch consumption report exceeded its output storage")
    let words = unsafe UnsafeBufferPointer(start: output.baseAddress, count: report.dequeued)
    return unsafe .consumed(try body(words), report: report)
  }

  /// Interrupt-safe form of `withConsumptionBatchBlocking`. One mask/restore
  /// pair wraps the complete caller-selected removal and producer-transfer
  /// edge exactly as in `tryDequeueBatchBlockingInterrupts`; the arbitrary
  /// caller body is never part of that architecture-masked interval.
  @_semantics("tarwin.context.any")
  public borrowing func withConsumptionBatchBlockingInterrupts<M: EdgeWaitBlockingMachine, R: ~Copyable>(
    into output: UnsafeMutableBufferPointer<UInt64>,
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: (UnsafeBufferPointer<UInt64>) throws -> R
  ) rethrows -> BlockingScopedWordBatchConsumptionResult<R> {
    let report = unsafe tryDequeueBatchBlockingInterrupts(
      pause: pause, into: output, machine: &machine, mask: mask, restore: restore)
    precondition(
      report.dequeued <= output.count,
      "bounded word batch consumption report exceeded its output storage")
    let words = unsafe UnsafeBufferPointer(start: output.baseAddress, count: report.dequeued)
    return unsafe .consumed(try body(words), report: report)
  }

  /// Run `body` as the producing work whose termination closes the queue
  /// and perform exactly one close publication through the blocking adapter
  /// before returning, including when the body throws. The body runs outside
  /// every primitive gate; close has no word or waiting-thread input the
  /// scope could refuse upfront, so the body always runs exactly once.
  ///
  /// Normal return pairs the body value with the exact close evidence:
  /// `.closed` when this scope's edge won the monotonic transition — its
  /// report naming the drainable occupancy and every producer and consumer
  /// termination the edge caused — or `.alreadyClosed` when an earlier
  /// close had already won. On throwing return the same close publication
  /// happens before the error escapes, so a failing producer composition
  /// cannot silently strand consumers behind a queue it had already
  /// represented as terminating. Every termination edge the close causes
  /// reaches the same scheduler machine inside the publication's exact FIFO
  /// order before the result or error escapes.
  ///
  /// This is termination assistance rather than admission: compositions
  /// whose failed body must leave the queue open need a different explicit
  /// state publication, exactly as with scoped permanent completion.
  @_semantics("tarwin.context.any")
  public borrowing func withCloseBlocking<M: EdgeWaitBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedWordCloseResult<R> {
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = closeBlocking(pause: pause, machine: &machine)
      }
    }
    let value = try body()
    bodySucceeded = true

    switch closeBlocking(pause: pause, machine: &machine) {
    case .closed(let report):
      return .closed(value, report: report)
    case .alreadyClosed:
      return .alreadyClosed(value)
    }
  }

  /// Interrupt-safe form of `withCloseBlocking`. The mask/restore pair
  /// wraps only the accounting-gate section of the close publication — the
  /// monotonic transition and every exact waiter termination forwarding —
  /// while the caller body is never part of that architecture-masked
  /// interval.
  @_semantics("tarwin.context.any")
  public borrowing func withCloseBlockingInterrupts<M: EdgeWaitBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedWordCloseResult<R> {
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = closeBlockingInterrupts(
          pause: pause, machine: &machine, mask: mask, restore: restore)
      }
    }
    let value = try body()
    bodySucceeded = true

    switch closeBlockingInterrupts(
      pause: pause, machine: &machine, mask: mask, restore: restore)
    {
    case .closed(let report):
      return .closed(value, report: report)
    case .alreadyClosed:
      return .alreadyClosed(value)
    }
  }
}
