import Synchronization

/// Result of one nonblocking fixed-ring publication.
public enum KernelRingEnqueue: Equatable, Sendable {
  /// The value was published. A consumer that later observes it can use every
  /// value published before it under the ring's release/acquire edges.
  case enqueued
  /// Every fixed slot was live at the admission edge. No value was written.
  case full
}

/// Result of one nonblocking fixed-ring consumption attempt.
public enum KernelRingDequeue: Equatable, Sendable {
  /// One value was removed exactly once.
  case value(UInt64)
  /// No published value existed at the consumption edge.
  case empty
}

/// A diagnostic pair of ring positions.
///
/// The two positions are loaded independently, so the pair is evidence for
/// metrics and debugging rather than one atomic state sample. `outstanding`
/// can therefore transiently exceed capacity in a racing snapshot; correctness
/// never depends on it. The operations themselves use the protocol-specific
/// atomic edges and do not consult this diagnostic form.
public struct KernelRingPositions: Equatable, Sendable {
  /// Next position the producer side will claim or write.
  public let producer: UInt64
  /// Next position the consumer side will claim or read.
  public let consumer: UInt64
  /// Number of fixed value slots.
  public let capacity: UInt64

  /// Saturating distance between the two independently loaded positions.
  public var outstanding: UInt64 {
    @_semantics("tarwin.context.any")
    get {
      let distance = producer &- consumer
      return distance > capacity ? capacity : distance
    }
  }

  /// Whether the diagnostic sample looked empty. This is instantaneous
  /// evidence only and is not an admission predicate.
  public var emptyHint: Bool {
    @_semantics("tarwin.context.any")
    get { outstanding == 0 }
  }

  /// Whether the diagnostic sample looked full. This is instantaneous
  /// evidence only and is not an admission predicate.
  public var fullHint: Bool {
    @_semantics("tarwin.context.any")
    get { outstanding == capacity }
  }

  @_semantics("tarwin.context.any")
  public init(producer: UInt64, consumer: UInt64, capacity: UInt64) {
    self.producer = producer
    self.consumer = consumer
    self.capacity = capacity
  }
}

/// Why a fixed-ring batch stopped consuming input or filling output.
public enum KernelRingBatchStop: Equatable, Sendable {
  /// Every caller-supplied position was used. For a dequeue batch this means
  /// the output capacity was filled, not that the ring became empty.
  case complete
  /// Input words remain because every fixed slot was live at the batch's
  /// admission sample.
  case full
  /// Output positions remain because no published value existed at the
  /// batch's admission sample or the published prefix was exhausted.
  case empty
}

/// Exact accounting for one single-producer publication batch.
public struct KernelRingEnqueueBatchReport: Equatable, Sendable {
  /// Input prefix length published by the batch. Positions at and after this
  /// index remain the caller's unpublished words in original order.
  public let accepted: Int
  public let stop: KernelRingBatchStop

  @_semantics("tarwin.context.any")
  public init(accepted: Int, stop: KernelRingBatchStop) {
    self.accepted = accepted
    self.stop = stop
  }
}

/// Exact accounting for one single-consumer drainage batch.
public struct KernelRingDequeueBatchReport: Equatable, Sendable {
  /// Output prefix length filled by the batch. Values occupy positions
  /// `0..<dequeued` in ring FIFO order; later positions were not written.
  public let dequeued: Int
  public let stop: KernelRingBatchStop

  @_semantics("tarwin.context.any")
  public init(dequeued: Int, stop: KernelRingBatchStop) {
    self.dequeued = dequeued
    self.stop = stop
  }
}

/// Result of a scoped fixed-ring single-word publication section. The body
/// runs before the one publication edge, so even capacity refusal carries the
/// body result: the work happened even though its word remains unpublished
/// caller-owned evidence. `.enqueued` means exactly that word was published
/// by this scope's edge.
public enum KernelRingScopedPublicationResult<R: ~Copyable>: ~Copyable {
  case enqueued(R)
  case full(R)
}

/// Result of a scoped fixed-ring single-word consumption section. `.value`
/// means exactly one word was removed exactly once and the body ran exactly
/// once with that word as its input. `.empty` means no word existed at the
/// consumption edge, so the body did not run and no result exists.
public enum KernelRingScopedConsumptionResult<R: ~Copyable>: ~Copyable {
  case value(R, word: UInt64)
  case empty
}

/// Result of a scoped fixed-ring batch publication section. The body result
/// is paired with the exact report of the one publication edge performed
/// after the body ended: positions before `accepted` were published in input
/// order, while positions from `accepted` onward remain unpublished caller
/// input even when the stop reason is `.full`.
public enum KernelRingScopedBatchPublicationResult<R: ~Copyable>: ~Copyable {
  case published(R, report: KernelRingEnqueueBatchReport)
}

/// Result of a scoped fixed-ring batch consumption section. The body result
/// is paired with the exact report of the one removal edge whose copied FIFO
/// prefix was passed to that body. Positions outside `0..<dequeued` were not
/// consumption evidence.
public enum KernelRingScopedBatchConsumptionResult<R: ~Copyable>: ~Copyable {
  case consumed(R, report: KernelRingDequeueBatchReport)
}

/// Bounded single-producer/single-consumer word ring in caller-pinned storage.
///
/// This is the specialized ring for exactly one publication context and
/// exactly one consumption context. A context may be a thread, CPU or
/// interrupt level, but each side remains singular for the lifetime of the
/// ring: two producers would both write `producerPosition`, and two consumers
/// would both write `consumerPosition`. No lock or compare-exchange is needed
/// because each position has one writer. The producer writes the value before
/// releasing the producer position; the consumer acquires that position before
/// reading the value and releases the consumer position only after the read.
/// The producer acquires the consumer position before reusing a slot.
///
/// Capacity is the complete pinned value count and must be a power of two.
/// Positions are monotonically increasing wrapping words rather than indexes,
/// so every slot is usable; no slot is sacrificed to distinguish full from
/// empty. Publication and consumption are wait-free for their singular roles
/// except for interruption by the machine itself: neither operation loops on
/// another operation's progress. The ring is therefore naturally usable in an
/// interrupt path when that path is the sole producer or sole consumer. No
/// interrupt-masked form exists because no gate or shared mutable position is
/// owned inside the operation.
///
/// All storage is caller-pinned. The primitive allocates nothing, copies no
/// value larger than a word and never blocks. Blocking channel behavior is a
/// higher composition: a producer or consumer that observes `.full` or
/// `.empty` may queue itself through the package's edge or scheduler-boundary
/// primitives, but this ring deliberately does not mix lock-free data transfer
/// with sleeping ownership.
public struct KernelSpscWordRing: ~Copyable, Sendable {
  private let producerPosition = Atomic<UInt64>(0)
  // Fifteen words place the consumer position one 128-byte record after the
  // producer position whenever Atomic<UInt64> has its natural word-sized
  // layout. This is a performance layout, not a correctness requirement.
  private var producerPadding: (
    UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
    UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64
  ) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
  private let consumerPosition = Atomic<UInt64>(0)
  private var consumerPadding: (
    UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
    UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64
  ) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
  private let values: AdvancedPinnedSlab<UInt64>
  private let mask: UInt64

  // Invariant: The caller promises the value storage is initialized, pinned
  // and reached only through this value for as long as it exists.
  @_semantics("tarwin.context.any")
  public init?(values: UnsafeMutableBufferPointer<UInt64>) {
    guard let values = unsafe AdvancedPinnedSlab(values),
      Self.validCapacity(values.count)
    else { return nil }
    for index in values.indices { values[index] = 0 }
    self.values = values
    mask = UInt64(values.count - 1)
  }

  @_semantics("tarwin.context.any")
  private static func validCapacity(_ capacity: Int) -> Bool {
    capacity > 1 && (capacity & (capacity - 1)) == 0
  }

  /// Publish one word. The caller must be the ring's one producer. `.full` is
  /// non-destructive: no slot and no position changes, so the value remains
  /// owned by the caller and may be retried or redirected.
  @_semantics("tarwin.context.any")
  public borrowing func enqueue(_ value: UInt64) -> KernelRingEnqueue {
    let producer = producerPosition.load(ordering: .relaxed)
    let consumer = consumerPosition.load(ordering: .acquiring)
    guard producer &- consumer < UInt64(values.count) else { return .full }
    values[Int(producer & mask)] = value
    producerPosition.store(producer &+ 1, ordering: .releasing)
    return .enqueued
  }

  /// Consume one word. The caller must be the ring's one consumer. A value is
  /// copied out before its slot is released for reuse, so the producer cannot
  /// overwrite the value the consumer observed.
  @_semantics("tarwin.context.any")
  public borrowing func dequeue() -> KernelRingDequeue {
    let consumer = consumerPosition.load(ordering: .relaxed)
    let producer = producerPosition.load(ordering: .acquiring)
    guard consumer != producer else { return .empty }
    let value = values[Int(consumer & mask)]
    consumerPosition.store(consumer &+ 1, ordering: .releasing)
    return .value(value)
  }

  /// Publish a caller-selected input prefix as one producer-side batch. The
  /// singular producer computes free capacity once, copies exactly the words
  /// that fit and publishes the whole prefix with one release-position edge.
  /// A consumer can never observe a middle of the batch before its final
  /// position publication. `.full` means the admission sample had no free
  /// slot; a partial report means positions from `accepted` onward remain
  /// unpublished caller input even if the consumer concurrently frees space
  /// after the admission sample. The input storage must be initialized and
  /// pinned for the call and must not alias the ring's value storage.
  @_semantics("tarwin.context.any")
  public borrowing func enqueueBatch(
    _ input: UnsafeBufferPointer<UInt64>
  ) -> KernelRingEnqueueBatchReport {
    guard input.count != 0 else {
      return KernelRingEnqueueBatchReport(accepted: 0, stop: .complete)
    }
    let producer = producerPosition.load(ordering: .relaxed)
    let consumer = consumerPosition.load(ordering: .acquiring)
    let outstanding = producer &- consumer
    let used = outstanding > UInt64(values.count) ? UInt64(values.count) : outstanding
    let available = UInt64(values.count) - used
    let accepted = min(input.count, Int(available))
    for offset in 0..<accepted {
      values[Int((producer &+ UInt64(offset)) & mask)] = unsafe input[offset]
    }
    if accepted != 0 {
      producerPosition.store(producer &+ UInt64(accepted), ordering: .releasing)
    }
    return KernelRingEnqueueBatchReport(
      accepted: accepted,
      stop: accepted == input.count ? .complete : .full)
  }

  /// Drain a caller-selected output prefix as one consumer-side batch. The
  /// singular consumer copies every value visible at its admission sample
  /// before publishing all their slots free with one release-position edge.
  /// A producer cannot overwrite any copied value before that publication.
  /// Values concurrently published after the sample are not skipped: they
  /// remain for a later operation, while `.empty` means no value was visible
  /// at the sample edge. The output storage must be initialized or assignable
  /// raw memory pinned for the call and must not alias the ring's value
  /// storage.
  @_semantics("tarwin.context.any")
  public borrowing func dequeueBatch(
    into output: UnsafeMutableBufferPointer<UInt64>
  ) -> KernelRingDequeueBatchReport {
    guard output.count != 0 else {
      return KernelRingDequeueBatchReport(dequeued: 0, stop: .complete)
    }
    let consumer = consumerPosition.load(ordering: .relaxed)
    let producer = producerPosition.load(ordering: .acquiring)
    let visible64 = producer &- consumer
    let visible = visible64 > UInt64(values.count) ? values.count : Int(visible64)
    let dequeued = min(output.count, visible)
    for offset in 0..<dequeued {
      unsafe output[offset] = values[Int((consumer &+ UInt64(offset)) & mask)]
    }
    if dequeued != 0 {
      consumerPosition.store(consumer &+ UInt64(dequeued), ordering: .releasing)
    }
    return KernelRingDequeueBatchReport(
      dequeued: dequeued,
      stop: dequeued == output.count ? .complete : .empty)
  }

  /// Independently loaded producer and consumer positions for diagnostics.
  @_semantics("tarwin.context.any")
  public borrowing func positions() -> KernelRingPositions {
    KernelRingPositions(
      producer: producerPosition.load(ordering: .relaxed),
      consumer: consumerPosition.load(ordering: .relaxed),
      capacity: UInt64(values.count))
  }
}

/// One padded cell of a bounded multi-producer/multi-consumer word ring.
///
/// Callers pin a power-of-two slab of these cells and pass it to
/// `KernelMpmcWordRing`. The sequence word is the synchronization edge for
/// the value in the same cell: a producer writes `value` before publishing the
/// occupied sequence, and a consumer copies `value` before publishing the
/// sequence that makes the cell free for a later generation. Sequence and
/// value are intentionally in one cache-line-scale record so a slot's metadata
/// and payload transfer together; the padding reduces false sharing between
/// adjacent slots and is not protocol state.
public struct KernelMpmcCell: ~Copyable, Sendable {
  fileprivate let sequence = Atomic<UInt64>(0)
  fileprivate var value: UInt64 = 0
  fileprivate var padding: (
    UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
    UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64
  ) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)

  @_semantics("tarwin.context.any")
  public init() {}
}

/// Advance one contention invocation without letting a long-running retry
/// loop wrap the shaping evidence back to zero. Saturating at `UInt32.max` is
/// deliberate: the count is backoff evidence, not protocol state.
@_semantics("tarwin.context.any")
private func nextRingContentionInvocation(_ retries: inout UInt32) -> UInt32 {
  if retries == UInt32.max { return retries }
  retries += 1
  return retries
}

/// Bounded lock-free multi-producer/single-consumer word ring.
///
/// This is the fixed ring for interrupt publication, telemetry and machine
/// evidence with many publication contexts draining to exactly one consumer.
/// Producers use the same position-claim and cell-generation protocol as the
/// multi-consumer ring. The consumer side needs no compare-exchange because
/// the type contract makes it singular: it observes the next position, copies
/// the occupied payload and releases that cell for a later generation before
/// advancing its own position. Removing the consumer claim is the reason this
/// primitive exists beside `KernelMpmcWordRing`; using it with two consumers
/// is invalid use, not a relaxed ordering mode.
///
/// Capacity is the complete pinned cell count and must be a power of two.
/// Publication is lock-free in the same sense as the general ring: contending
/// producers can retry a position claim, while `.full` remains exact
/// non-destructive capacity evidence. Consumption never scans and never waits
/// inside the ring. `.empty` is exact at the consumption edge even when a
/// producer has claimed but not yet published a later cell; that concurrent
/// publication can linearize after the empty answer. Sleeping policy, thread
/// fairness and cancellation remain compositions outside the data path.
public struct KernelMpscWordRing: ~Copyable, Sendable {
  private let producerPosition = Atomic<UInt64>(0)
  private var producerPadding: (
    UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
    UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64
  ) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
  // Atomic storage lets the noncopyable ring expose a nonmutating consumption
  // operation. Only the singular consumer writes this word; producers never
  // read it for admission. Cell sequences are the actual free/occupied
  // synchronization protocol.
  private let consumerPosition = Atomic<UInt64>(0)
  private var consumerPadding: (
    UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
    UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64
  ) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
  private let cells: AdvancedPinnedSlab<KernelMpmcCell>
  private let mask: UInt64

  // Invariant: The caller promises the cells are initialized, pinned and
  // reached only through this value for as long as it exists.
  @_semantics("tarwin.context.any")
  public init?(cells: UnsafeMutableBufferPointer<KernelMpmcCell>) {
    guard let cells = unsafe AdvancedPinnedSlab(cells),
      Self.validCapacity(cells.count)
    else { return nil }
    for index in cells.indices {
      cells[index].sequence.store(UInt64(index), ordering: .relaxed)
      cells[index].value = 0
    }
    self.cells = cells
    mask = UInt64(cells.count - 1)
  }

  @_semantics("tarwin.context.any")
  private static func validCapacity(_ capacity: Int) -> Bool {
    capacity > 1 && (capacity & (capacity - 1)) == 0
  }

  /// Attempt to publish one word. Any number of producers may call this
  /// operation. `.full` means the cell for the observed producer position
  /// still belonged to an older live generation; no payload or position was
  /// mutated by that answer. `.enqueued` means this producer published its
  /// exact cell generation before returning.
  @_semantics("tarwin.context.any")
  public borrowing func enqueue(_ value: UInt64) -> KernelRingEnqueue {
    enqueue(value, pause: { _ in })
  }

  /// Attempt to publish one word with the caller's architecture relaxation
  /// hint shaping contention retries. `pause` receives the one-based
  /// contention invocation within this call. It runs only after a position
  /// claim compare-exchange fails or an already obsolete position sample is
  /// observed, never before the first admission attempt and never for the
  /// non-retried `.full` evidence. It must be bounded, non-sleeping,
  /// non-faulting, non-allocating fixed work and must not enter another
  /// synchronization primitive. A publication that becomes visible during the
  /// hint is still acquired through the ordinary next position sample.
  @_semantics("tarwin.context.any")
  public borrowing func enqueue(
    _ value: UInt64, pause: (UInt32) -> Void
  ) -> KernelRingEnqueue {
    var retries = UInt32(0)
    while true {
      let position = producerPosition.load(ordering: .relaxed)
      let index = Int(position & mask)
      let sequence = cells[index].sequence.load(ordering: .acquiring)
      let difference = Int64(bitPattern: sequence) &- Int64(bitPattern: position)
      if difference == 0 {
        if producerPosition.compareExchange(
          expected: position, desired: position &+ 1, ordering: .relaxed
        ).exchanged {
          cells[index].value = value
          cells[index].sequence.store(position &+ 1, ordering: .releasing)
          return .enqueued
        }
      } else if difference < 0 {
        return .full
      }
      pause(nextRingContentionInvocation(&retries))
    }
  }

  /// Publish a caller-selected input prefix as one contiguous position batch.
  ///
  /// The batch validates the free generation of every position it can use,
  /// then claims exactly that prefix with one producer-position compare
  /// exchange. A competing claim makes the compare exchange fail and therefore
  /// cannot make the prevalidated cells ambiguous; the operation retries at
  /// the new producer position. If a live generation stops the prefix,
  /// positions before it are still an exact batch: they are the longest
  /// contiguous free prefix at that admission attempt.
  ///
  /// Payloads are all written before any occupied sequence is released, and
  /// sequence publication runs in reverse position order so the first position
  /// is the last one made visible. Because consumption is in position order,
  /// the batch has one ordered visibility edge: before that edge none of it is
  /// consumable, and after it every position in the batch is already
  /// published. `.full` means the first position was live; a partial report
  /// means input from `accepted` onward remains unpublished even if later
  /// consumption frees capacity. The input storage must be initialized and
  /// pinned for the call and must not alias the ring's cells.
  @_semantics("tarwin.context.any")
  public borrowing func enqueueBatch(
    _ input: UnsafeBufferPointer<UInt64>
  ) -> KernelRingEnqueueBatchReport {
    unsafe enqueueBatch(input, pause: { _ in })
  }

  /// Publish a contiguous input prefix with the caller's architecture
  /// relaxation hint shaping position-claim retries. The hint runs only after
  /// a range compare-exchange failure or an obsolete position sample, never
  /// before the first admission attempt and never for terminal `.full`
  /// evidence. It has the same bounded non-sleeping fixed-work contract as the
  /// single-word producer hint.
  @_semantics("tarwin.context.any")
  public borrowing func enqueueBatch(
    _ input: UnsafeBufferPointer<UInt64>, pause: (UInt32) -> Void
  ) -> KernelRingEnqueueBatchReport {
    guard input.count != 0 else {
      return KernelRingEnqueueBatchReport(accepted: 0, stop: .complete)
    }
    var retries = UInt32(0)
    while true {
      let position = producerPosition.load(ordering: .relaxed)
      let maximum = min(input.count, cells.count)
      var accepted = 0
      var full = false
      var obsolete = false
      while accepted < maximum {
        let claimed = position &+ UInt64(accepted)
        let index = Int(claimed & mask)
        let sequence = cells[index].sequence.load(ordering: .acquiring)
        let difference = Int64(bitPattern: sequence) &- Int64(bitPattern: claimed)
        if difference == 0 {
          accepted += 1
        } else if difference < 0 {
          full = true
          break
        } else {
          obsolete = true
          break
        }
      }
      if obsolete {
        pause(nextRingContentionInvocation(&retries))
        continue
      }
      if accepted == 0 {
        if full {
          return KernelRingEnqueueBatchReport(accepted: 0, stop: .full)
        }
        // A nonzero maximum whose first cell is neither free nor full is an
        // obsolete future generation, handled above. This branch is therefore
        // unreachable protocol evidence; retrying is the fail-closed shape.
        pause(nextRingContentionInvocation(&retries))
        continue
      }
      if producerPosition.compareExchange(
        expected: position, desired: position &+ UInt64(accepted), ordering: .relaxed
      ).exchanged {
        for offset in 0..<accepted {
          let claimed = position &+ UInt64(offset)
          cells[Int(claimed & mask)].value = unsafe input[offset]
        }
        var publication = accepted
        while publication != 0 {
          publication -= 1
          let claimed = position &+ UInt64(publication)
          let index = Int(claimed & mask)
          cells[index].sequence.store(claimed &+ 1, ordering: .releasing)
        }
        return KernelRingEnqueueBatchReport(
          accepted: accepted,
          stop: accepted == input.count ? .complete : .full)
      }
      pause(nextRingContentionInvocation(&retries))
    }
  }

  /// Attempt to consume one word. The caller must be the ring's one consumer.
  /// The position is not compare-exchanged: no other consumer can claim it.
  /// The payload copy precedes the free-sequence publication, so a producer
  /// cannot overwrite the generation being consumed.
  @_semantics("tarwin.context.any")
  public borrowing func dequeue() -> KernelRingDequeue {
    let position = consumerPosition.load(ordering: .relaxed)
    let index = Int(position & mask)
    let sequence = cells[index].sequence.load(ordering: .acquiring)
    guard sequence == position &+ 1 else { return .empty }
    let value = cells[index].value
    cells[index].sequence.store(
      position &+ UInt64(cells.count), ordering: .releasing)
    consumerPosition.store(position &+ 1, ordering: .relaxed)
    return .value(value)
  }

  /// Drain a caller-selected output prefix as one consumer-side batch.
  ///
  /// The singular consumer walks the contiguously published generation prefix
  /// from its own position, copies each payload before releasing that cell's
  /// free sequence and advances the consumer position once for the whole
  /// batch. The walk stops at the first cell whose exact occupied generation
  /// is not yet published: a producer that has claimed but not yet published
  /// the next position ends the batch exactly as a genuinely empty ring does,
  /// and the batch never skips or advances beyond that pending generation.
  /// `.complete` means the output capacity was filled, not that the ring was
  /// drained; `.empty` means the contiguous published prefix was shorter than
  /// the output, including the zero-length case at an empty or
  /// publication-pending edge. The output storage must be initialized or
  /// assignable memory pinned for the call and must not alias the ring's
  /// cells.
  ///
  /// Producer batching uses the same cell-generation validation but claims
  /// the whole contiguous prefix in one producer-position compare exchange.
  /// Validation followed by that exact compare exchange is sound because any
  /// competing claim advances the position and makes the batch claim fail;
  /// it cannot claim the prevalidated positions underneath the batch.
  /// Reverse sequence publication gives the admitted prefix one ordered
  /// visibility edge for the contiguous consumer. Consumer batching remains
  /// sound precisely because the consumer position has one writer and
  /// consumption is ordered after publication rather than before it.
  @_semantics("tarwin.context.any")
  public borrowing func dequeueBatch(
    into output: UnsafeMutableBufferPointer<UInt64>
  ) -> KernelRingDequeueBatchReport {
    guard output.count != 0 else {
      return KernelRingDequeueBatchReport(dequeued: 0, stop: .complete)
    }
    var position = consumerPosition.load(ordering: .relaxed)
    var dequeued = 0
    while dequeued < output.count {
      let index = Int(position & mask)
      let sequence = cells[index].sequence.load(ordering: .acquiring)
      guard sequence == position &+ 1 else { break }
      unsafe output[dequeued] = cells[index].value
      cells[index].sequence.store(
        position &+ UInt64(cells.count), ordering: .releasing)
      position &+= 1
      dequeued += 1
    }
    if dequeued != 0 {
      consumerPosition.store(position, ordering: .relaxed)
    }
    return KernelRingDequeueBatchReport(
      dequeued: dequeued,
      stop: dequeued == output.count ? .complete : .empty)
  }

  /// Independently loaded producer and consumer positions for diagnostics.
  /// The producer position can advance before its payload is visible; only a
  /// successful dequeue is consumption evidence.
  @_semantics("tarwin.context.any")
  public borrowing func positions() -> KernelRingPositions {
    KernelRingPositions(
      producer: producerPosition.load(ordering: .relaxed),
      consumer: consumerPosition.load(ordering: .relaxed),
      capacity: UInt64(cells.count))
  }
}

/// Bounded lock-free multi-producer/multi-consumer word ring.
///
/// This is the general fixed ring for concurrent kernel producers and
/// consumers. Each cell carries a generation sequence. A producer claims one
/// producer position with a compare-exchange, writes the cell payload and
/// releases `position + 1` as its occupied sequence. A consumer claims one
/// consumer position, waits only for the cell sequence that proves the exact
/// generation is occupied, copies the word and releases `position + capacity`
/// as the next free sequence. Positions wrap in the same 64-bit modular space
/// as their cell generations; a live ambiguous generation would require 2^63
/// concurrent operations, far outside Tarwin's fixed machine limits.
///
/// The implementation is lock-free rather than wait-free: one contending
/// producer or consumer can retry when another claims a position first, but a
/// claimed cell always becomes usable independently of the claimant's later
/// scheduling because the payload/sequence edge belongs to the cell. No
/// single-word operation scans capacity; a caller-selected batch costs in
/// proportion to its own width, never unrelated ring state. No operation
/// allocates, blocks or takes a gate. The ring is therefore safe to call from
/// interrupt context without an interrupt-masked form. Full and empty are
/// exact non-destructive admission outcomes, but a
/// contending operation is not promised FIFO service: the ring's ordering
/// guarantee is linearizable position order, not thread-fairness. Callers
/// needing exact thread FIFO or priority inheritance compose sleeping queues
/// around full/empty outcomes instead of hiding that policy inside the data
/// path.
///
/// Capacity is the complete pinned cell count and must be a power of two.
/// Values are words because kernel object references, tickets and small
/// evidence tokens already have word representations. Wider payloads belong
/// in fixed external storage whose word-sized token passes through this ring.
public struct KernelMpmcWordRing: ~Copyable, Sendable {
  private let producerPosition = Atomic<UInt64>(0)
  private var producerPadding: (
    UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
    UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64
  ) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
  private let consumerPosition = Atomic<UInt64>(0)
  private var consumerPadding: (
    UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
    UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64
  ) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
  private let cells: AdvancedPinnedSlab<KernelMpmcCell>
  private let mask: UInt64

  // Invariant: The caller promises the cells are initialized, pinned and
  // reached only through this value for as long as it exists.
  @_semantics("tarwin.context.any")
  public init?(cells: UnsafeMutableBufferPointer<KernelMpmcCell>) {
    guard let cells = unsafe AdvancedPinnedSlab(cells),
      Self.validCapacity(cells.count)
    else { return nil }
    for index in cells.indices {
      cells[index].sequence.store(UInt64(index), ordering: .relaxed)
      cells[index].value = 0
    }
    self.cells = cells
    mask = UInt64(cells.count - 1)
  }

  @_semantics("tarwin.context.any")
  private static func validCapacity(_ capacity: Int) -> Bool {
    capacity > 1 && (capacity & (capacity - 1)) == 0
  }

  /// Attempt to publish one word. `.full` means the producer observed a cell
  /// whose sequence still belonged to an older live generation. `.enqueued`
  /// means this operation claimed a position and published the payload before
  /// returning; the value can never be consumed twice or overwritten before
  /// consumption.
  @_semantics("tarwin.context.any")
  public borrowing func enqueue(_ value: UInt64) -> KernelRingEnqueue {
    enqueue(value, pause: { _ in })
  }

  /// Attempt to publish one word with the caller's architecture relaxation
  /// hint shaping contention retries. `pause` receives the one-based
  /// contention invocation within this call. It runs only after a position
  /// claim compare-exchange fails or an already obsolete position sample is
  /// observed, never before the first admission attempt and never for the
  /// non-retried `.full` evidence. It must be bounded, non-sleeping,
  /// non-faulting, non-allocating fixed work and must not enter another
  /// synchronization primitive.
  @_semantics("tarwin.context.any")
  public borrowing func enqueue(
    _ value: UInt64, pause: (UInt32) -> Void
  ) -> KernelRingEnqueue {
    var retries = UInt32(0)
    while true {
      let position = producerPosition.load(ordering: .relaxed)
      let index = Int(position & mask)
      let sequence = cells[index].sequence.load(ordering: .acquiring)
      let difference = Int64(bitPattern: sequence) &- Int64(bitPattern: position)
      if difference == 0 {
        if producerPosition.compareExchange(
          expected: position, desired: position &+ 1, ordering: .relaxed
        ).exchanged {
          cells[index].value = value
          cells[index].sequence.store(position &+ 1, ordering: .releasing)
          return .enqueued
        }
      } else if difference < 0 {
        return .full
      }
      pause(nextRingContentionInvocation(&retries))
    }
  }

  /// Publish a caller-selected input prefix as one contiguous position batch.
  ///
  /// The batch validates the free generation of every position it can use,
  /// then claims exactly that prefix with one producer-position compare
  /// exchange. A competing claim makes the compare exchange fail and therefore
  /// cannot make the prevalidated cells ambiguous; the operation retries at
  /// the new producer position. Payloads are all written before any occupied
  /// sequence is released, and sequence publication runs in reverse position
  /// order so the first position is the last one made visible. Ordered
  /// consumers therefore cannot observe a middle generation of the batch
  /// before its first position: either the first is still unpublished, or the
  /// complete admitted batch was already published.
  ///
  /// `.full` means the first position was live; a partial report means input
  /// from `accepted` onward remains unpublished even if later consumption
  /// frees capacity. The input storage must be initialized and pinned for the
  /// call and must not alias the ring's cells. Batch admission is lock-free
  /// rather than FIFO or wait-free, exactly like single-word admission.
  @_semantics("tarwin.context.any")
  public borrowing func enqueueBatch(
    _ input: UnsafeBufferPointer<UInt64>
  ) -> KernelRingEnqueueBatchReport {
    unsafe enqueueBatch(input, pause: { _ in })
  }

  /// Publish a contiguous input prefix with the caller's architecture
  /// relaxation hint shaping range-claim retries. The hint runs only after a
  /// compare-exchange failure or an obsolete position sample, never before
  /// the first admission attempt and never for terminal `.full` evidence.
  @_semantics("tarwin.context.any")
  public borrowing func enqueueBatch(
    _ input: UnsafeBufferPointer<UInt64>, pause: (UInt32) -> Void
  ) -> KernelRingEnqueueBatchReport {
    guard input.count != 0 else {
      return KernelRingEnqueueBatchReport(accepted: 0, stop: .complete)
    }
    var retries = UInt32(0)
    while true {
      let position = producerPosition.load(ordering: .relaxed)
      let maximum = min(input.count, cells.count)
      var accepted = 0
      var full = false
      var obsolete = false
      while accepted < maximum {
        let claimed = position &+ UInt64(accepted)
        let index = Int(claimed & mask)
        let sequence = cells[index].sequence.load(ordering: .acquiring)
        let difference = Int64(bitPattern: sequence) &- Int64(bitPattern: claimed)
        if difference == 0 {
          accepted += 1
        } else if difference < 0 {
          full = true
          break
        } else {
          obsolete = true
          break
        }
      }
      if obsolete {
        pause(nextRingContentionInvocation(&retries))
        continue
      }
      if accepted == 0 {
        if full {
          return KernelRingEnqueueBatchReport(accepted: 0, stop: .full)
        }
        pause(nextRingContentionInvocation(&retries))
        continue
      }
      if producerPosition.compareExchange(
        expected: position, desired: position &+ UInt64(accepted), ordering: .relaxed
      ).exchanged {
        for offset in 0..<accepted {
          let claimed = position &+ UInt64(offset)
          cells[Int(claimed & mask)].value = unsafe input[offset]
        }
        var publication = accepted
        while publication != 0 {
          publication -= 1
          let claimed = position &+ UInt64(publication)
          let index = Int(claimed & mask)
          cells[index].sequence.store(claimed &+ 1, ordering: .releasing)
        }
        return KernelRingEnqueueBatchReport(
          accepted: accepted,
          stop: accepted == input.count ? .complete : .full)
      }
      pause(nextRingContentionInvocation(&retries))
    }
  }

  /// Attempt to consume one word. `.empty` means the consumer observed a cell
  /// whose generation was not yet published. `.value` means this operation
  /// claimed the position, copied the word and released the cell for reuse;
  /// no later consumer can observe the same generation of that cell.
  @_semantics("tarwin.context.any")
  public borrowing func dequeue() -> KernelRingDequeue {
    dequeue(pause: { _ in })
  }

  /// Attempt to consume one word with the caller's architecture relaxation
  /// hint shaping contention retries. `pause` receives the one-based
  /// contention invocation within this call. It runs only after a consumer
  /// position claim compare-exchange fails or an already obsolete position
  /// sample is observed, never before the first consumption attempt and never
  /// for the non-retried `.empty` evidence. It has the same bounded
  /// non-sleeping fixed-work contract as the producer hint. A consumption
  /// opportunity lost to another consumer is exact contention, not FIFO
  /// evidence: the ring never promises thread-fair service.
  @_semantics("tarwin.context.any")
  public borrowing func dequeue(pause: (UInt32) -> Void) -> KernelRingDequeue {
    var retries = UInt32(0)
    while true {
      let position = consumerPosition.load(ordering: .relaxed)
      let index = Int(position & mask)
      let sequence = cells[index].sequence.load(ordering: .acquiring)
      let difference = Int64(bitPattern: sequence) &- Int64(bitPattern: position &+ 1)
      if difference == 0 {
        if consumerPosition.compareExchange(
          expected: position, desired: position &+ 1, ordering: .relaxed
        ).exchanged {
          let value = cells[index].value
          cells[index].sequence.store(
            position &+ UInt64(cells.count), ordering: .releasing)
          return .value(value)
        }
      } else if difference < 0 {
        return .empty
      }
      pause(nextRingContentionInvocation(&retries))
    }
  }

  /// Drain a caller-selected output prefix as one contiguous position batch.
  ///
  /// The batch validates the occupied generation of the contiguous prefix it
  /// can use, then claims exactly that prefix with one consumer-position
  /// compare exchange. Competing consumers cannot take the prevalidated
  /// positions without advancing the position and making this claim fail.
  /// Once claimed, every payload is copied before any cell's free sequence is
  /// released, so no producer can overwrite a value that belongs to the
  /// batch. The batch stops at the first unpublished generation and never
  /// skips a producer that has claimed but not yet published that position.
  /// `.complete` means the output capacity was filled; `.empty` means the
  /// contiguous published prefix was shorter than the output, including the
  /// zero-length case. Batch claiming is lock-free contention admission, not
  /// FIFO service among consumers.
  @_semantics("tarwin.context.any")
  public borrowing func dequeueBatch(
    into output: UnsafeMutableBufferPointer<UInt64>
  ) -> KernelRingDequeueBatchReport {
    unsafe dequeueBatch(into: output, pause: { _ in })
  }

  /// Drain a contiguous output prefix with the caller's architecture
  /// relaxation hint shaping range-claim retries. The hint runs only after a
  /// compare-exchange failure or an obsolete position sample, never before
  /// the first consumption attempt and never for terminal `.empty` evidence.
  @_semantics("tarwin.context.any")
  public borrowing func dequeueBatch(
    into output: UnsafeMutableBufferPointer<UInt64>, pause: (UInt32) -> Void
  ) -> KernelRingDequeueBatchReport {
    guard output.count != 0 else {
      return KernelRingDequeueBatchReport(dequeued: 0, stop: .complete)
    }
    var retries = UInt32(0)
    while true {
      let position = consumerPosition.load(ordering: .relaxed)
      let maximum = min(output.count, cells.count)
      var dequeued = 0
      var empty = false
      var obsolete = false
      while dequeued < maximum {
        let claimed = position &+ UInt64(dequeued)
        let index = Int(claimed & mask)
        let sequence = cells[index].sequence.load(ordering: .acquiring)
        let difference = Int64(bitPattern: sequence) &- Int64(bitPattern: claimed &+ 1)
        if difference == 0 {
          dequeued += 1
        } else if difference < 0 {
          empty = true
          break
        } else {
          obsolete = true
          break
        }
      }
      if obsolete {
        pause(nextRingContentionInvocation(&retries))
        continue
      }
      if dequeued == 0 {
        if empty {
          return KernelRingDequeueBatchReport(dequeued: 0, stop: .empty)
        }
        pause(nextRingContentionInvocation(&retries))
        continue
      }
      if consumerPosition.compareExchange(
        expected: position, desired: position &+ UInt64(dequeued), ordering: .relaxed
      ).exchanged {
        for offset in 0..<dequeued {
          let claimed = position &+ UInt64(offset)
          unsafe output[offset] = cells[Int(claimed & mask)].value
        }
        var release = dequeued
        while release != 0 {
          release -= 1
          let claimed = position &+ UInt64(release)
          let index = Int(claimed & mask)
          cells[index].sequence.store(
            claimed &+ UInt64(cells.count), ordering: .releasing)
        }
        return KernelRingDequeueBatchReport(
          dequeued: dequeued,
          stop: dequeued == output.count ? .complete : .empty)
      }
      pause(nextRingContentionInvocation(&retries))
    }
  }

  /// Independently loaded producer and consumer positions for diagnostics.
  @_semantics("tarwin.context.any")
  public borrowing func positions() -> KernelRingPositions {
    KernelRingPositions(
      producer: producerPosition.load(ordering: .relaxed),
      consumer: consumerPosition.load(ordering: .relaxed),
      capacity: UInt64(cells.count))
  }
}

extension KernelSpscWordRing {
  /// Run `body` once as the producer-side work whose end publishes `word`,
  /// then perform exactly that one publication before the result or error
  /// escapes, including when the body throws. The body runs outside every
  /// ring atomic section. Capacity depends on live ring state, so the body
  /// always runs exactly once; `.full` carries its result because the work
  /// happened even though the word remains unpublished caller-owned evidence.
  /// A throwing body does not suppress publication: the scoped contract is
  /// for compositions whose producer-side work ending — successfully or not —
  /// is the edge that makes the prepared word visible.
  @_semantics("tarwin.context.any")
  public borrowing func withPublication<R: ~Copyable>(
    _ word: UInt64,
    _ body: () throws -> R
  ) rethrows -> KernelRingScopedPublicationResult<R> {
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = enqueue(word)
      }
    }
    let value = try body()
    bodySucceeded = true
    switch enqueue(word) {
    case .enqueued:
      return .enqueued(value)
    case .full:
      return .full(value)
    }
  }

  /// Consume one word and run `body` once with it as input. The removal edge
  /// completes before the body because the word is the work's input. `.empty`
  /// is exact consumption evidence and runs no body. When the body throws,
  /// the error escapes without compensation publication: the word was already
  /// removed exactly once, and re-inserting it would reorder the stream or
  /// duplicate a later producer's use of the reclaimed position.
  @_semantics("tarwin.context.any")
  public borrowing func withConsumption<R: ~Copyable>(
    _ body: (UInt64) throws -> R
  ) rethrows -> KernelRingScopedConsumptionResult<R> {
    switch dequeue() {
    case .value(let word):
      return .value(try body(word), word: word)
    case .empty:
      return .empty
    }
  }

  /// Run `body` once as the producer-side work whose end publishes `input`,
  /// then perform exactly that one batch publication before the result or
  /// error escapes, including when the body throws. The body runs outside
  /// every ring atomic section. Publication has no input shape the scope can
  /// refuse upfront — even zero-width input is a complete empty edge — while
  /// capacity depends on live ring state, so the body always runs exactly
  /// once.
  ///
  /// Normal return pairs the body value with the exact report of the scope's
  /// publication edge. Empty input is the primitive's complete empty
  /// publication, and a partial report leaves positions from `accepted`
  /// onward unpublished in original order. A throwing body does not suppress
  /// publication: the scoped contract is for compositions whose producer-side
  /// work ending — successfully or not — is the edge that makes the prepared
  /// batch visible. Compositions whose failed work must leave input
  /// unpublished need a different explicit state publication. Input storage
  /// is the batch itself: the caller must initialize and pin it before entry,
  /// freeze its contents before the body starts and neither mutate nor reuse
  /// that storage until the deferred publication edge has completed. The
  /// primitive copies no defensive batch because kernel scoped sections
  /// cannot allocate; violating the freeze is caller-contract corruption.
  @_semantics("tarwin.context.any")
  public borrowing func withPublicationBatch<R: ~Copyable>(
    words input: UnsafeBufferPointer<UInt64>,
    _ body: () throws -> R
  ) rethrows -> KernelRingScopedBatchPublicationResult<R> {
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = unsafe enqueueBatch(input)
      }
    }
    let value = try body()
    bodySucceeded = true
    let report = unsafe enqueueBatch(input)
    return .published(value, report: report)
  }

  /// Consume one batch into `output` and run `body` once with its exact FIFO
  /// prefix. The removal edge completes before the body because those words
  /// are the work's input. The buffer passed to the body starts at `output`,
  /// has length `report.dequeued` and is valid only for that invocation;
  /// positions outside the prefix are not consumption evidence.
  ///
  /// Empty output is the primitive's complete empty consumption, while an
  /// empty ring gives a zero-length prefix with `.empty` evidence. In both
  /// cases the body still runs once because the report, not hidden control
  /// flow, carries admission evidence. When the body throws, the error escapes
  /// without compensation publication: every word in the prefix was already
  /// removed exactly once, and re-inserting it would reorder the stream or
  /// duplicate a later producer's use of the reclaimed position.
  @_semantics("tarwin.context.any")
  public borrowing func withConsumptionBatch<R: ~Copyable>(
    into output: UnsafeMutableBufferPointer<UInt64>,
    _ body: (UnsafeBufferPointer<UInt64>) throws -> R
  ) rethrows -> KernelRingScopedBatchConsumptionResult<R> {
    let report = unsafe dequeueBatch(into: output)
    precondition(
      report.dequeued <= output.count,
      "ring batch consumption report exceeded its output storage")
    let words = unsafe UnsafeBufferPointer(start: output.baseAddress, count: report.dequeued)
    return unsafe .consumed(try body(words), report: report)
  }
}

extension KernelMpscWordRing {
  /// Multi-producer form of the scoped ring single-word publication section.
  /// The caller's relaxation hint shapes only position-claim retries of the
  /// deferred publication edge, never the arbitrary body. The body runs
  /// exactly once, exactly one publication edge follows normal or throwing
  /// exit, and the result distinguishes exact publication from non-destructive
  /// capacity refusal while carrying the body value in both cases.
  @_semantics("tarwin.context.any")
  public borrowing func withPublication<R: ~Copyable>(
    _ word: UInt64,
    pause: (UInt32) -> Void = { _ in },
    _ body: () throws -> R
  ) rethrows -> KernelRingScopedPublicationResult<R> {
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = enqueue(word, pause: pause)
      }
    }
    let value = try body()
    bodySucceeded = true
    switch enqueue(word, pause: pause) {
    case .enqueued:
      return .enqueued(value)
    case .full:
      return .full(value)
    }
  }

  /// Single-consumer form of the scoped ring single-word consumption
  /// section. The exact occupied cell generation is copied and released
  /// before the body runs; a publication still pending at that position
  /// remains exact `.empty` evidence rather than being skipped. Throwing
  /// consumption performs no compensation because the word was already
  /// removed exactly once.
  @_semantics("tarwin.context.any")
  public borrowing func withConsumption<R: ~Copyable>(
    _ body: (UInt64) throws -> R
  ) rethrows -> KernelRingScopedConsumptionResult<R> {
    switch dequeue() {
    case .value(let word):
      return .value(try body(word), word: word)
    case .empty:
      return .empty
    }
  }

  /// Multi-producer form of the scoped ring batch publication section. The
  /// caller's relaxation hint shapes only position-claim retries of the
  /// deferred publication edge, never the arbitrary body. Every other rule is
  /// the single-producer scope's: the body runs exactly once, exactly one
  /// publication edge follows normal or throwing exit, and the returned report
  /// names the exact input prefix admitted by that edge.
  @_semantics("tarwin.context.any")
  public borrowing func withPublicationBatch<R: ~Copyable>(
    words input: UnsafeBufferPointer<UInt64>,
    pause: (UInt32) -> Void = { _ in },
    _ body: () throws -> R
  ) rethrows -> KernelRingScopedBatchPublicationResult<R> {
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = unsafe enqueueBatch(input, pause: pause)
      }
    }
    let value = try body()
    bodySucceeded = true
    let report = unsafe enqueueBatch(input, pause: pause)
    return .published(value, report: report)
  }

  /// Single-consumer form of the scoped ring batch consumption section. The
  /// contiguous published prefix is copied and its cell generations are
  /// released before the body runs; a publication still pending at the next
  /// position remains exact `.empty` evidence rather than being skipped.
  /// Throwing consumption performs no compensation because the prefix was
  /// already removed exactly once.
  @_semantics("tarwin.context.any")
  public borrowing func withConsumptionBatch<R: ~Copyable>(
    into output: UnsafeMutableBufferPointer<UInt64>,
    _ body: (UnsafeBufferPointer<UInt64>) throws -> R
  ) rethrows -> KernelRingScopedBatchConsumptionResult<R> {
    let report = unsafe dequeueBatch(into: output)
    precondition(
      report.dequeued <= output.count,
      "ring batch consumption report exceeded its output storage")
    let words = unsafe UnsafeBufferPointer(start: output.baseAddress, count: report.dequeued)
    return unsafe .consumed(try body(words), report: report)
  }
}

extension KernelMpmcWordRing {
  /// General-ring scoped single-word publication section. Position admission
  /// remains lock-free contention rather than FIFO service; `pause` shapes
  /// only retries of the deferred claim and never runs around the body. The
  /// scope adds exactly one publication edge after normal or throwing body
  /// exit and preserves exact `.enqueued` or non-destructive `.full` evidence
  /// while carrying the body value in both cases.
  @_semantics("tarwin.context.any")
  public borrowing func withPublication<R: ~Copyable>(
    _ word: UInt64,
    pause: (UInt32) -> Void = { _ in },
    _ body: () throws -> R
  ) rethrows -> KernelRingScopedPublicationResult<R> {
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = enqueue(word, pause: pause)
      }
    }
    let value = try body()
    bodySucceeded = true
    switch enqueue(word, pause: pause) {
    case .enqueued:
      return .enqueued(value)
    case .full:
      return .full(value)
    }
  }

  /// General-ring scoped single-word consumption section. The exact occupied
  /// position is claimed, copied and released before the body runs; `pause`
  /// shapes only consumer-position claim retries, never the arbitrary
  /// consumption work. `.empty` runs no body, and a throwing body escapes
  /// without reinserting or republishing the consumed word.
  @_semantics("tarwin.context.any")
  public borrowing func withConsumption<R: ~Copyable>(
    pause: (UInt32) -> Void = { _ in },
    _ body: (UInt64) throws -> R
  ) rethrows -> KernelRingScopedConsumptionResult<R> {
    switch dequeue(pause: pause) {
    case .value(let word):
      return .value(try body(word), word: word)
    case .empty:
      return .empty
    }
  }

  /// General-ring scoped batch publication section. Position admission
  /// remains lock-free contention rather than FIFO service; `pause` shapes
  /// only retries of the deferred claim and never runs around the body. The
  /// scope adds exactly one publication edge after normal or throwing body
  /// exit and preserves the exact accepted-prefix report on normal return.
  /// Input initialization, pinning and freezing are the single-producer
  /// scope's unchanged caller contract.
  @_semantics("tarwin.context.any")
  public borrowing func withPublicationBatch<R: ~Copyable>(
    words input: UnsafeBufferPointer<UInt64>,
    pause: (UInt32) -> Void = { _ in },
    _ body: () throws -> R
  ) rethrows -> KernelRingScopedBatchPublicationResult<R> {
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = unsafe enqueueBatch(input, pause: pause)
      }
    }
    let value = try body()
    bodySucceeded = true
    let report = unsafe enqueueBatch(input, pause: pause)
    return .published(value, report: report)
  }

  /// General-ring scoped batch consumption section. The contiguous occupied
  /// prefix is claimed, copied and released exactly once before the body
  /// runs; `pause` shapes only consumer-position claim retries, never the
  /// arbitrary consumption work. A throwing body escapes without reinserting
  /// or republishing the consumed prefix.
  @_semantics("tarwin.context.any")
  public borrowing func withConsumptionBatch<R: ~Copyable>(
    into output: UnsafeMutableBufferPointer<UInt64>,
    pause: (UInt32) -> Void = { _ in },
    _ body: (UnsafeBufferPointer<UInt64>) throws -> R
  ) rethrows -> KernelRingScopedBatchConsumptionResult<R> {
    let report = unsafe dequeueBatch(into: output, pause: pause)
    precondition(
      report.dequeued <= output.count,
      "ring batch consumption report exceeded its output storage")
    let words = unsafe UnsafeBufferPointer(start: output.baseAddress, count: report.dequeued)
    return unsafe .consumed(try body(words), report: report)
  }
}
