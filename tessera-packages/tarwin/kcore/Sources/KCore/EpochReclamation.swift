/// Result of asking an epoch reclamation queue to retire one object.
public enum KernelEpochRetireResult: UInt8, Equatable, Sendable {
  /// The object is queued exactly once and will reach a later reclamation
  /// scan. Ownership of its node now belongs to the queue.
  case queued = 0
  /// The node is already queued or is being scanned. Nothing changed; the
  /// caller must not treat the object as retired a second time.
  case busy = 1
  /// The finite epoch space is exhausted. The object was not queued; because
  /// epoch reuse can never be made safe after this point the kernel
  /// composition must treat it as a fatal machine-condition error.
  case epochExhausted = 2
}

/// What a ready-object callback did with the object storage.
public enum KernelEpochReclaimDisposition: UInt8, Equatable, Sendable {
  /// The callback consumed the object and, if it chose to, destroyed or freed
  /// the memory containing the node. The queue never touches that node again.
  case consumed = 0
  /// The object storage remains pinned for reuse. The queue retires the
  /// node's ownership state before `reclaimReady` returns, after which the
  /// owner may initialize another use of the object and eventually retire it
  /// again.
  case retainedForReuse = 1
}

/// Why a bounded reclamation scan stopped.
public enum KernelEpochReclaimEnd: UInt8, Equatable, Sendable {
  case queueEmpty = 0
  case quantum = 1
  /// A producer claimed a queue position but its link was not yet visible.
  /// Nothing is lost; a later scan observes it.
  case producerInFlight = 2
  /// Another scan is active. The outer scan owns the nodes it is moving.
  case consumerBusy = 3
}

/// Accounting for one bounded reclamation quantum. `scanned` is the number of
/// nodes whose retirement epoch was examined; `reclaimed` plus `requeued` is
/// always `scanned`. Counts are exact for the invocation even under producer
/// concurrency because newly posted nodes are not forced into the quantum.
public struct KernelEpochReclaimReport: Equatable, Sendable {
  public var scanned: Int
  public var reclaimed: Int
  public var requeued: Int
  public var end: KernelEpochReclaimEnd

  @_semantics("tarwin.context.any")
  public init(
    scanned: Int = 0, reclaimed: Int = 0, requeued: Int = 0,
    end: KernelEpochReclaimEnd = .quantum
  ) {
    self.scanned = scanned
    self.reclaimed = reclaimed
    self.requeued = requeued
    self.end = end
  }
}

/// Fixed state embedded in an object retired through a Tarwin epoch domain.
/// The caller initializes this node inside the object's pinned allocation.
/// Successful retirement transfers the node to the reclamation queue. It may
/// not be reused, moved, deinitialized or freed until a ready-object callback
/// receives it and either consumes the storage or returns `.retainedForReuse`.
///
/// The object must already be unreachable to new epoch readers before it is
/// retired. The queue does not and cannot prove that ordering; it is the
/// writer-side half of the epoch protocol.
@safe
public struct KernelEpochRetirementNode: ~Copyable, @unchecked Sendable {
  fileprivate static let idle: UInt32 = 0
  fileprivate static let queued: UInt32 = 1
  fileprivate static let scanning: UInt32 = 2

  // Invariant: the link and state cells start empty/idle; no pointer is
  // formed or dereferenced by initialization.
  fileprivate let next = unsafe KernelAtomicRawPointer()
  fileprivate let state = KernelAtomicUInt32(KernelEpochRetirementNode.idle)
  fileprivate let retirementEpoch = KernelAtomicUInt64(0)

  @_semantics("tarwin.context.any")
  public init() {}

  /// Whether this node is outside the reclamation queue. For `.consumed`
  /// objects the memory normally does not exist any more, so this predicate is
  /// meaningful only for storage that remains pinned for reuse.
  // Invariant: reads the atomic ownership state only.
  @_semantics("tarwin.context.any")
  public borrowing func isIdle() -> Bool {
    state.loadAcquire() == Self.idle
  }
}

/// Deferred-reclamation queue for Tarwin §15.1 epochs. Producers retire
/// objects concurrently in constant time through a lock-free multi-producer
/// chain. A single serialized maintenance consumer scans at most a caller
/// supplied quantum, so reclamation latency and memory pressure do not make
/// one scan grow with queue history.
///
/// A node whose epoch is not yet reclaimable is requeued behind younger
/// retirements rather than scanned again in the same quantum. That inversion
/// is deliberate: one long-lived reader cannot starve every younger object
/// behind it. Correctness never depends on FIFO order because each node
/// carries its exact retirement epoch.
///
/// The queue uses a caller-pinned permanent stub node so a real node returned
/// to the scanner is not secretly referenced as linkage. A `.consumed`
/// callback may therefore free the object inside the callback.
@safe
public struct KernelEpochReclamationQueue: ~Copyable, @unchecked Sendable {
  private let head: KernelAtomicRawPointer
  private let tail: KernelAtomicRawPointer
  private let consumerActive = KernelAtomicUInt32(0)
  private let scanActive = KernelAtomicUInt32(0)
  private let outstanding = KernelAtomicUInt64(0)
  private let stub: UnsafeMutableRawPointer

  /// Form a queue over an initialized pinned stub node. The stub is queue
  /// machinery only; it is never reported as an object. It must not be the
  /// retirement node of a real object and must live at least as long as the
  /// queue.
  // Invariant: the caller of this `@unsafe` initializer vouches that `stub`
  // names initialized node storage pinned for the queue's lifetime. Only its
  // link is initialized here, before the queue can be published.
  @_semantics("tarwin.context.any")
  @unsafe public init(stub: UnsafeMutablePointer<KernelEpochRetirementNode>) {
    unsafe stub.pointee.next.storeRelaxed(nil)
    let raw = UnsafeMutableRawPointer(stub)
    // Invariant: the queue's atomic linkage cells are initialized before the
    // queue value can be published; no object memory is dereferenced.
    unsafe self.head = KernelAtomicRawPointer(raw)
    unsafe self.tail = KernelAtomicRawPointer(raw)
    unsafe self.stub = raw
  }

  // Invariant: converts a queue-owned raw link word back to the node pointer
  // the producer invariant says it names. Forming the pointer dereferences
  // nothing.
  @_semantics("tarwin.context.any")
  private static func node(
    _ raw: UnsafeMutableRawPointer?
  ) -> UnsafeMutablePointer<KernelEpochRetirementNode>? {
    guard let raw = unsafe raw else { return nil }
    return unsafe raw.assumingMemoryBound(to: KernelEpochRetirementNode.self)
  }

  /// The number of retired objects whose nodes have not yet been transferred
  /// to a ready-object callback. Under concurrent producers this is the exact
  /// linearized count at some instant of the call, not a stable snapshot.
  // Invariant: reads one atomic counter.
  @_semantics("tarwin.context.any")
  public borrowing func outstandingCount() -> UInt64 {
    outstanding.loadSeqCst()
  }

  /// Publish the chain node after its ownership state and epoch have been
  /// initialized. This is the multi-producer half of the intrusive MPSC
  /// state machine.
  // Invariant: the caller establishes exclusive ownership of `node`; the
  // release/acquire exchange and predecessor-link release store publish those
  // initialized words to the consumer. `node` is pinned until scanned.
  @_semantics("tarwin.context.any")
  @unsafe private borrowing func publish(
    _ node: UnsafeMutablePointer<KernelEpochRetirementNode>
  ) {
    unsafe node.pointee.next.storeRelaxed(nil)
    let raw = UnsafeMutableRawPointer(node)
    guard let predecessor = unsafe head.exchangeAcqRel(raw),
      let predecessorNode = unsafe Self.node(predecessor)
    else {
      preconditionFailure("KernelEpochReclamationQueue head was not initialized")
    }
    unsafe predecessorNode.pointee.next.storeRelease(raw)
  }

  /// Retire the object containing `node` after the writer has made it
  /// unreachable to new readers. The object remains pinned until the scan
  /// callback. A busy result means the object was already retired (or its
  /// node is still owned by a scan); it is never a silent drop.
  ///
  /// The epoch is sampled before publication. Advancing the global epoch
  /// after unlink but before this sample can only make reclamation later,
  /// never earlier, because a reader that could still name the object is in
  /// an epoch no newer than the unlink-time epoch.
  // Invariant: the caller of this `@unsafe` function vouches that `node` is
  // initialized storage inside the retired object, pinned until the scan
  // callback, and not currently queue-owned. The compare-exchange claims it;
  // `publish` supplies the release chain that lets the consumer read state
  // and epoch.
  @_semantics("tarwin.context.any")
  @unsafe public borrowing func retire(
    _ node: UnsafeMutablePointer<KernelEpochRetirementNode>,
    domain: borrowing KernelEpochDomain
  ) -> KernelEpochRetireResult {
    guard let epoch = domain.retirementEpoch() else { return .epochExhausted }
    guard
      unsafe node.pointee.state.compareExchangeAcqRel(
        expected: KernelEpochRetirementNode.idle,
        desired: KernelEpochRetirementNode.queued
      ).exchanged
    else { return .busy }
    unsafe node.pointee.retirementEpoch.storeRelaxed(epoch)
    _ = outstanding.wrappingAddSeqCst(1)
    unsafe publish(node)
    return .queued
  }

  /// Pop one completely linked node, or explain why the visible chain cannot
  /// currently yield one. The atomic consumer guard makes an accidental
  /// reentrant pop busy rather than letting it corrupt the consumer tail.
  // Invariant: every non-stub chain pointer came from `publish` under a node
  // pinned until scanning. The active-consumer compare-exchange serializes
  // the tail. Before returning a node the tail is advanced beyond it, so the
  // queue no longer references memory the scan may consume.
  @_semantics("tarwin.context.any")
  @unsafe private borrowing func pop()
    -> (node: UnsafeMutablePointer<KernelEpochRetirementNode>?, busy: Bool)
  {
    guard
      consumerActive.compareExchangeAcqRel(expected: 0, desired: 1).exchanged
    else { return (nil, true) }
    defer { consumerActive.storeRelease(0) }

    var tailRaw = unsafe tail.loadRelaxed()
    guard var tailNode = unsafe Self.node(tailRaw) else {
      preconditionFailure("KernelEpochReclamationQueue tail was not initialized")
    }
    var nextRaw = unsafe tailNode.pointee.next.loadAcquire()

    if unsafe tailRaw == stub {
      guard let first = unsafe nextRaw else {
        // A producer may already have claimed the head but not yet linked
        // behind the stub. Empty is correct only when head and tail still
        // both name the stub after that link load.
        return (nil, unsafe head.loadAcquire() != tailRaw)
      }
      unsafe tail.storeRelaxed(first)
      unsafe tailRaw = first
      guard let firstNode = unsafe Self.node(tailRaw) else {
        preconditionFailure("KernelEpochReclamationQueue chain contained no node")
      }
      unsafe tailNode = firstNode
      unsafe nextRaw = tailNode.pointee.next.loadAcquire()
    }

    if let next = unsafe nextRaw {
      unsafe tail.storeRelaxed(next)
      return unsafe (tailNode, false)
    }

    if unsafe head.loadAcquire() != tailRaw {
      return (nil, true)
    }

    // Republish the permanent stub behind the final visible real node. The
    // tail can then advance to storage the queue still owns before object
    // ownership is transferred. The stub is not linked when this consumer
    // publishes it: it was consumed when the scan crossed it, and only this
    // consumer publishes it again.
    //
    // A retiring producer may interpose after the head comparison above. The
    // stub is then appended behind that producer's node rather than behind
    // `tailNode`, while `tailNode.next` remains unpublished until the producer
    // completes its half of the chain. That is producer-in-flight evidence,
    // not corruption: ownership of `tailNode` has not transferred, so report
    // busy and let a later scan consume it after the link becomes visible.
    unsafe publish(stub.assumingMemoryBound(to: KernelEpochRetirementNode.self))
    // The stub has no object state. Its state word is irrelevant to the
    // scanner because the queue never returns it as a node; the publish
    // operation rewrote only its link.
    unsafe nextRaw = tailNode.pointee.next.loadAcquire()
    guard let next = unsafe nextRaw else { return (nil, true) }
    unsafe tail.storeRelaxed(next)
    return unsafe (tailNode, false)
  }

  /// Put every node of this scan's consumer-local deferred stack back on the
  /// shared chain. New producers may have passed them in the shared chain
  /// meanwhile; that is the intended anti-starvation inversion. Each publish
  /// reinitializes the node's link before appending it, so the consumer-local
  /// linkage is never shared with the queue.
  // Invariant: every deferred node is pinned, queue-owned and linked only
  // through this scan's private stack. `publish` reclaims the link word before
  // making it visible to producers or a later consumer.
  @_semantics("tarwin.context.any")
  @unsafe private borrowing func requeueDeferred(_ head: UnsafeMutableRawPointer?) {
    var deferredHead = unsafe head
    while let raw = unsafe deferredHead {
      guard let node = unsafe Self.node(raw) else {
        preconditionFailure("KernelEpochReclamationQueue deferred a non-node")
      }
      let next = unsafe node.pointee.next.loadRelaxed()
      unsafe publish(node)
      unsafe deferredHead = next
    }
  }

  /// Scan at most `maximumScan` retired nodes. For every ready node the
  /// callback receives the node and its exact retirement epoch and owns the
  /// object storage. It may destroy or free that storage only when it returns
  /// `.consumed`; when it returns `.retainedForReuse` it must leave the object
  /// pinned so the queue can retire the node state for reuse.
  ///
  /// Unready nodes are requeued and counted but never examined twice in one
  /// invocation. Passing zero is valid and performs no queue operation beyond
  /// the consumer-activity check. The scan itself allocates nothing and does
  /// not sleep; it is marked sleepable because object destruction invoked by
  /// the callback ordinarily is.
  // Invariant: the caller of this `@unsafe` function vouches that every node
  // passed to `retire` remains pinned until its callback and observes the
  // disposition contract. Nodes popped here are owned exclusively by this
  // scan; a ready `.consumed` node is never touched after the callback, while
  // a retained or unready node is touched only while pinned.
  @_semantics("tarwin.context.sleepable")
  @unsafe public borrowing func reclaimReady(
    domain: borrowing KernelEpochDomain,
    maximumScan: Int,
    reclaim: (
      UnsafeMutablePointer<KernelEpochRetirementNode>, UInt64
    ) -> KernelEpochReclaimDisposition
  ) -> KernelEpochReclaimReport {
    guard maximumScan > 0 else {
      return KernelEpochReclaimReport(end: .quantum)
    }
    guard scanActive.compareExchangeAcqRel(expected: 0, desired: 1).exchanged else {
      return KernelEpochReclaimReport(end: .consumerBusy)
    }
    defer { scanActive.storeRelease(0) }

    var report = KernelEpochReclaimReport(end: .quantum)
    // Unready nodes are held on this consumer-local intrusive stack until the
    // quantum ends. Keeping them out of the shared chain is what makes the
    // quantum exact: a requeued node cannot circulate back into the same scan.
    // Their owning objects remain pinned; no other scanner can exist, and a
    // producer cannot own one of these nodes again before its ready callback.
    var deferredHead: UnsafeMutableRawPointer?
    scan: while report.scanned < maximumScan {
      let popped = unsafe pop()
      if unsafe popped.busy {
        report.end = .producerInFlight
        break
      }
      guard let node = unsafe popped.node else {
        report.end = .queueEmpty
        break scan
      }

      let becameScanning = unsafe node.pointee.state.compareExchangeAcqRel(
        expected: KernelEpochRetirementNode.queued,
        desired: KernelEpochRetirementNode.scanning)
      precondition(
        becameScanning.exchanged,
        "KernelEpochReclamationQueue popped a node outside queued ownership")
      let epoch = unsafe node.pointee.retirementEpoch.loadRelaxed()
      report.scanned += 1

      if domain.canReclaim(retiredAt: epoch) {
        _ = outstanding.wrappingSubSeqCst(1)
        let disposition = unsafe reclaim(node, epoch)
        switch disposition {
        case .consumed:
          // The object storage may have ceased to exist in the callback. This
          // is the only correct terminal case in which the queue writes nothing.
          break
        case .retainedForReuse:
          unsafe node.pointee.state.storeRelease(KernelEpochRetirementNode.idle)
        }
        report.reclaimed += 1
      } else {
        unsafe node.pointee.state.storeRelease(KernelEpochRetirementNode.queued)
        let raw = UnsafeMutableRawPointer(node)
        unsafe node.pointee.next.storeRelaxed(deferredHead)
        unsafe deferredHead = raw
        report.requeued += 1
      }
    }

    // Requeue every deferred node after the scan rather than inside the scan.
    // New producers may have passed them in the shared chain meanwhile; that is
    // the intended anti-starvation inversion. Each publish reinitializes the
    // node's link before appending it, so the consumer-local stack linkage is
    // never shared with the queue.
    while let raw = unsafe deferredHead {
      guard let node = unsafe Self.node(raw) else {
        preconditionFailure("KernelEpochReclamationQueue deferred a non-node")
      }
      let next = unsafe node.pointee.next.loadRelaxed()
      unsafe publish(node)
      unsafe deferredHead = next
    }
    return report
  }
}
