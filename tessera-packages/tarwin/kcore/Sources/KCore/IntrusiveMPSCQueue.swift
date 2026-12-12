/// Result of one consumer attempt on an intrusive multi-producer/single-consumer
/// queue.
@unsafe
public enum KernelIntrusiveMPSCDequeue: @unsafe Equatable {
  /// No node is currently linked and no producer's link publication is known
  /// to be in flight.
  case empty
  /// Either another consumer attempt is active or a producer has claimed its
  /// place at the head but has not yet linked its node. This is transient;
  /// it is never loss and never permission to reclaim queue storage.
  case busy
  /// The oldest visible node and the opaque payload supplied with it. Once
  /// returned, the node is no longer referenced by the queue; ownership of it
  /// transfers entirely to the consumer.
  case node(
    UnsafeMutablePointer<KernelIntrusiveMPSCNode>, payload: UInt64)

  /// Compare two dequeue outcomes. Pointer equality is an address comparison
  /// only: it neither dereferences nor retains the node, and it exists so
  /// tests and diagnostic state machines can compare outcomes without
  /// reimplementing the enum's shape. The strict-memory-safety proof is
  /// explicit because the payload type is unsafe even though comparison does
  /// not access the memory it names.
  // Invariant: every unsafe typed value is only pattern-matched or compared
  // by address inside the marked expressions; no node memory is dereferenced.
  @_semantics("tarwin.context.any")
  public static func == (
    left: KernelIntrusiveMPSCDequeue, right: KernelIntrusiveMPSCDequeue
  ) -> Bool {
    switch (unsafe left, unsafe right) {
    case (.empty, .empty), (.busy, .busy):
      return true
    case let (.node(leftNode, payload: leftPayload), .node(rightNode, payload: rightPayload)):
      return unsafe leftNode == rightNode && leftPayload == rightPayload
    default:
      return false
    }
  }
}

/// Why a bounded multi-producer/single-consumer queue drain stopped.
public enum KernelIntrusiveMPSCDrainEnd: UInt8, Equatable, Sendable {
  /// No node remained visibly linked when the last consumer attempt ran.
  case queueEmpty = 0
  /// The caller's node-count quantum was reached. The queue may be empty or
  /// may still contain nodes; a later drain is the exact way to distinguish
  /// those states without consuming beyond the quantum.
  case quantum = 1
  /// A producer claimed a queue position but its link was not yet visible.
  /// Nothing is lost; a later drain observes the completed publication.
  case producerInFlight = 2
  /// Another consumer attempt was active before this drain began.
  case consumerBusy = 3
}

/// Accounting for one bounded MPSC drain. `popped` is exactly the number of
/// nodes whose ownership transferred to the consumer callback in this
/// invocation. The count bound is exact even when producers publish
/// concurrently; whether such a producer enters the quantum depends on when
/// its link completes.
public struct KernelIntrusiveMPSCDrainReport: Equatable, Sendable {
  public var popped: Int
  public var end: KernelIntrusiveMPSCDrainEnd

  @_semantics("tarwin.context.any")
  public init(popped: Int = 0, end: KernelIntrusiveMPSCDrainEnd = .quantum) {
    self.popped = popped
    self.end = end
  }
}

/// The fixed link cell of `KernelIntrusiveMPSCQueue`. The cell is normally
/// embedded in, or kept beside, the object being queued. It never owns that
/// object and the queue never allocates a copy of either one.
///
/// A cell may be reused only after the consumer has returned it from `pop` or
/// transferred it to a `drain` callback. Reusing it while linked aliases queue
/// memory and corrupts the queue. The
/// opaque payload word is written by each push before publication; it commonly
/// names the containing object, a generation or a type-tagged token. Its
/// meaning is entirely the composition's.
@safe
public struct KernelIntrusiveMPSCNode: ~Copyable, @unchecked Sendable {
  // Invariant: the cell starts as nil; no pointer is formed or dereferenced.
  fileprivate let next = unsafe KernelAtomicRawPointer()
  fileprivate let payloadWord = KernelAtomicUInt64(0)

  @_semantics("tarwin.context.any")
  public init() {}
}

/// A lock-free multi-producer/single-consumer FIFO queue over caller-owned
/// intrusive nodes. Producers may post concurrently from any processor and any
/// kernel context; each successful push is a constant number of atomic
/// operations. Exactly one logical consumer may pop or drain at a time. The
/// consumer does not allocate or wait, and `drain` makes a bounded FIFO
/// quantum one consumer exclusion however many nodes producers have queued.
///
/// The queue uses a permanent caller-pinned stub cell. The stub is never
/// returned as a producer's node. It exists so the final real node can be
/// unlinked completely before ownership transfers to the consumer: a returned
/// node is not secretly retained as queue linkage. This is the memory-safety
/// property that makes the queue suitable for reclamation paths.
///
/// Empty means no visible node. Busy means a producer is between the atomic
/// head claim and the link publication, or another consumer attempt is active;
/// the caller may retry but must not treat it as emptiness. A consumer that
/// cannot tolerate that distinction must serialize producers before deciding
/// that the queue is quiescent.
@safe
public struct KernelIntrusiveMPSCQueue: ~Copyable, @unchecked Sendable {
  private let head: KernelAtomicRawPointer
  private let tail: KernelAtomicRawPointer
  private let consumerActive = KernelAtomicUInt32(0)
  private let stub: UnsafeMutableRawPointer

  /// Form the queue over an initialized, pinned stub node. The stub must be
  /// unaliased by producer nodes and must live at least as long as the queue.
  /// Forming the queue reinitializes its link; no other queue may use it.
  // Invariant: the caller of this `@unsafe` initializer vouches that `stub`
  // names initialized node storage pinned for the queue's lifetime. Only the
  // link word is written here, before any producer can observe the queue.
  @_semantics("tarwin.context.any")
  @unsafe public init(stub: UnsafeMutablePointer<KernelIntrusiveMPSCNode>) {
    unsafe stub.pointee.next.storeRelaxed(nil)
    let raw = UnsafeMutableRawPointer(stub)
    // Invariant: the atomic cells are initialized before the queue value can
    // be published; the raw stub pointer is not dereferenced here.
    unsafe self.head = KernelAtomicRawPointer(raw)
    unsafe self.tail = KernelAtomicRawPointer(raw)
    unsafe self.stub = raw
  }

  // Invariant: converts the consumer-owned tail word to the node pointer the
  // queue invariant proves it names. The pointer dereference is confined to
  // the caller-visible operation; forming it dereferences nothing.
  @_semantics("tarwin.context.any")
  private static func node(_ raw: UnsafeMutableRawPointer?) -> UnsafeMutablePointer<
    KernelIntrusiveMPSCNode
  >? {
    guard let raw = unsafe raw else { return nil }
    return unsafe raw.assumingMemoryBound(to: KernelIntrusiveMPSCNode.self)
  }

  /// Publish `node` with an opaque payload word. The producer must own the
  /// node exclusively and keep it pinned until the consumer returns it. The
  /// push is lock-free: a producer delayed after claiming the head can make a
  /// consumer report `.busy`, but cannot lose or reorder nodes already
  /// linked, and completion of either producer repairs the visible chain.
  ///
  /// Payload zero is valid data. Equality of payloads has no queue meaning.
  // Invariant: the caller of this `@unsafe` function vouches that `node` is
  // initialized node storage pinned until popped and that no queue currently
  // references it. The release/acquire exchange publishes the initialized
  // link and payload to the consumer, while the predecessor link store is the
  // release edge that lets the consumer acquire this node.
  @_semantics("tarwin.context.any")
  @unsafe public borrowing func push(
    _ node: UnsafeMutablePointer<KernelIntrusiveMPSCNode>, payload: UInt64
  ) {
    unsafe node.pointee.next.storeRelaxed(nil)
    unsafe node.pointee.payloadWord.storeRelaxed(payload)
    let raw = UnsafeMutableRawPointer(node)
    guard let predecessor = unsafe head.exchangeAcqRel(raw),
      let predecessorNode = unsafe Self.node(predecessor)
    else {
      // `head` starts at the pinned stub and is thereafter replaced only with
      // pinned nodes, so nil here is queue-memory corruption rather than a
      // normal empty queue.
      preconditionFailure("KernelIntrusiveMPSCQueue head was not initialized")
    }
    unsafe predecessorNode.pointee.next.storeRelease(raw)
  }

  /// Remove the oldest visible node while the caller already owns the
  /// consumer-activity word. This helper performs no consumer exclusion of its
  /// own; `pop` and `drain` establish exactly one active consumer before
  /// calling it.
  // Invariant: every non-stub pointer in the chain was supplied by `push`,
  // whose contract pins it until this operation returns it. The caller owns
  // the tail word through the active-consumer compare-exchange. Before a node
  // is returned `tail` is advanced beyond it, so the queue no longer
  // references that node and the consumer may consume or reuse it.
  @_semantics("tarwin.context.any")
  @unsafe private borrowing func popActive() -> KernelIntrusiveMPSCDequeue {
    var tailRaw = unsafe tail.loadRelaxed()
    guard var tailNode = unsafe Self.node(tailRaw) else {
      preconditionFailure("KernelIntrusiveMPSCQueue tail was not initialized")
    }
    var nextRaw = unsafe tailNode.pointee.next.loadAcquire()

    if unsafe tailRaw == stub {
      guard let first = unsafe nextRaw else {
        // A producer may already have claimed the head but not yet linked
        // behind the stub. Empty is correct only when head and tail still
        // both name the stub after that link load.
        return unsafe head.loadAcquire() == tailRaw ? .empty : .busy
      }
      // Consume the permanent stub. It leaves the chain here and is pushed
      // again only when the last real node is being removed.
      unsafe tail.storeRelaxed(first)
      unsafe tailRaw = first
      guard let firstNode = unsafe Self.node(tailRaw) else {
        preconditionFailure("KernelIntrusiveMPSCQueue chain contained no node")
      }
      unsafe tailNode = firstNode
      unsafe nextRaw = tailNode.pointee.next.loadAcquire()
    }

    if let next = unsafe nextRaw {
      unsafe tail.storeRelaxed(next)
      return unsafe .node(tailNode, payload: tailNode.pointee.payloadWord.loadRelaxed())
    }

    if unsafe head.loadAcquire() != tailRaw {
      // A producer has exchanged the head but has not yet linked its node.
      // Empty would be a lie; the next consumer attempt can observe the link.
      return unsafe .busy
    }

    // The chain contains only `tailNode` as its head. Reinsert the stub
    // behind it so the tail can advance to storage the queue still owns
    // before the final node is returned. Only the consumer pushes the stub,
    // and only after proving that it is not currently linked.
    //
    // A producer may interpose after the head comparison above. In that case
    // the consumer's stub is appended behind that producer's node rather than
    // behind `tailNode`, and `tailNode.next` remains unpublished until the
    // producer completes its half of the chain. That is the same transient
    // producer-in-flight state as every other incomplete link, never queue
    // corruption: ownership of `tailNode` has not transferred, so report busy
    // and let a later pop consume it once the chain is visible.
    unsafe push(stub.assumingMemoryBound(to: KernelIntrusiveMPSCNode.self), payload: 0)
    unsafe nextRaw = tailNode.pointee.next.loadAcquire()
    guard let next = unsafe nextRaw else { return unsafe .busy }
    unsafe tail.storeRelaxed(next)
    return unsafe .node(tailNode, payload: tailNode.pointee.payloadWord.loadRelaxed())
  }

  /// Remove the oldest visible node, if one is completely linked. Exactly one
  /// logical consumer may call this operation; the atomic consumer guard makes
  /// accidental concurrent or reentrant use fail as `.busy` instead of
  /// corrupting the tail. Interrupt-driven compositions must treat that busy
  /// result as a reason to let the outer consumer finish.
  // Invariant: the active-consumer compare-exchange transfers the tail word to
  // this invocation for the duration of `popActive`; every node it returns was
  // supplied by `push` and remains pinned until that ownership transfer.
  @_semantics("tarwin.context.any")
  @unsafe public borrowing func pop() -> KernelIntrusiveMPSCDequeue {
    guard
      consumerActive.compareExchangeAcqRel(expected: 0, desired: 1).exchanged
    else { return unsafe .busy }
    defer { consumerActive.storeRelease(0) }
    return unsafe popActive()
  }

  /// Consume at most `maximum` oldest visible nodes in FIFO order, invoking
  /// `consume` once for each. Ownership of a node transfers before its
  /// callback runs: the queue has already advanced beyond it, so the callback
  /// may destroy or reuse the containing object and the drain never touches
  /// that storage again. Passing zero is valid, pops nothing and reports
  /// `.quantum`. The quantum is a count bound, not a snapshot of the queue at
  /// entry: a producer whose link completes while the drain is running may be
  /// consumed in the same invocation when the count bound permits.
  ///
  /// Exactly one logical consumer may drain the queue. A reentrant or
  /// concurrent attempt reports `.consumerBusy` without consuming anything;
  /// a producer whose head claim is visible before its link reports
  /// `.producerInFlight` after any complete nodes before it have transferred.
  /// Neither result is loss. Reaching `maximum` reports `.quantum` even if
  /// the queue is now empty: the quantum bound remains exact and emptiness is
  /// left to the next consumer attempt rather than adding hidden
  /// synchronization work to a full quantum. The callback runs in the caller's
  /// execution context; in AnyContext use it must not sleep.
  // Invariant: the active-consumer compare-exchange transfers the tail word
  // to this invocation for the whole quantum. Every node passed to `consume`
  // was supplied by `push`, pinned until ownership transfer, and is no longer
  // referenced by the queue; the invocation never dereferences it after the
  // callback.
  @_semantics("tarwin.context.any")
  @unsafe public borrowing func drain(
    maximum: Int,
    consume: (UnsafeMutablePointer<KernelIntrusiveMPSCNode>, UInt64) -> Void
  ) -> KernelIntrusiveMPSCDrainReport {
    guard maximum > 0 else {
      return KernelIntrusiveMPSCDrainReport(end: .quantum)
    }
    guard
      consumerActive.compareExchangeAcqRel(expected: 0, desired: 1).exchanged
    else {
      return KernelIntrusiveMPSCDrainReport(end: .consumerBusy)
    }
    defer { consumerActive.storeRelease(0) }

    var report = KernelIntrusiveMPSCDrainReport(end: .quantum)
    while report.popped < maximum {
      switch unsafe popActive() {
      case .node(let node, payload: let payload):
        report.popped += 1
        unsafe consume(node, payload)
      case .empty:
        report.end = .queueEmpty
        return report
      case .busy:
        report.end = .producerInFlight
        return report
      }
    }
    return report
  }

  /// Diagnostic snapshot for tests and debug compositions. Because producers
  /// are concurrent, this is not a stable predicate unless the composition
  /// separately serializes them.
  // Invariant: compares address words only and dereferences nothing.
  @_semantics("tarwin.context.any")
  public borrowing func appearsEmpty() -> Bool {
    unsafe head.loadAcquire() == stub && tail.loadRelaxed() == stub
  }
}
