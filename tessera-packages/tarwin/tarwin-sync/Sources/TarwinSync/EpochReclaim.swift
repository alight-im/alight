import Synchronization

/// Intrusive link the owner embeds in storage it retires through an
/// `EpochReclaimer`. The owner recovers its container from the node address;
/// the reclaimer never interprets the storage around the link.
@safe
public struct EpochRetired {
  fileprivate var next: UnsafeMutablePointer<EpochRetired>? = nil
  @_semantics("tarwin.context.any")
  public init() {}
}

/// Deferred reclamation over one `EpochDomain` (Tarwin §15.1): readers enter
/// the domain without locking, writers unpublish storage and retire it here,
/// and it is handed back for freeing only after every reader that could have
/// seen it has left.
///
/// Retired nodes move through three intrusive FIFO chains. `pending` holds
/// nodes retired since the last reader-bank flip, `grace` the one batch whose
/// grace period is in flight, and `ready` the nodes whose readers have all
/// left. A retirement that arrives after a flip joins the next batch, and the
/// domain runs one grace period at a time, so a reader that never leaves
/// holds back its batch and every later one: `outstandingCount` then grows
/// and the writer sees it. Nothing is ever freed early, and nothing is
/// allocated.
///
/// The gate is a plain spinlock held for constant work in `retire` and for at
/// most `limit` link reads in `advance`. A composition whose retirement or
/// advancement can run both in interrupt context and below it uses
/// `retireInterrupts` or `advanceInterrupts`: masking only around the outer
/// call is easy to miss, and entering the gate unmasked lets an interrupt on
/// the same CPU spin on a lock its interrupted victim already holds.
@safe
public struct EpochReclaimer: ~Copyable, @unchecked Sendable {
  /// Readers enter this domain (`domain.withRead(slot:)`, with their CPU's
  /// slot) around every access to storage that may be retired here.
  public let domain: EpochDomain
  private let gate = KernelSpinLock(class: .epochReclaim)
  // Invariant: An empty chain; no pointer is formed or followed.
  private let pendingHead = unsafe Atomic<UnsafeMutablePointer<EpochRetired>?>(nil)
  // Invariant: An empty chain; no pointer is formed or followed.
  private let pendingTail = unsafe Atomic<UnsafeMutablePointer<EpochRetired>?>(nil)
  // Invariant: An empty chain; no pointer is formed or followed.
  private let graceHead = unsafe Atomic<UnsafeMutablePointer<EpochRetired>?>(nil)
  // Invariant: An empty chain; no pointer is formed or followed.
  private let graceTail = unsafe Atomic<UnsafeMutablePointer<EpochRetired>?>(nil)
  // Invariant: An empty chain; no pointer is formed or followed.
  private let readyHead = unsafe Atomic<UnsafeMutablePointer<EpochRetired>?>(nil)
  // Invariant: An empty chain; no pointer is formed or followed.
  private let readyTail = unsafe Atomic<UnsafeMutablePointer<EpochRetired>?>(nil)
  // Zero means no grace period is in flight; EpochDomain tickets are odd.
  private let graceTicket = Atomic<UInt64>(0)
  private let outstanding = Atomic<UInt64>(0)

  /// `slots` is the domain's per-CPU reader storage (`EpochDomain.init`).
  // Invariant: The caller's promise for `EpochDomain.init`, passed on.
  @_semantics("tarwin.context.any")
  public init?(slots: UnsafeMutableBufferPointer<EpochReaderSlot>) {
    guard let domain = unsafe EpochDomain(slots: slots) else { return nil }
    self.domain = domain
  }

  /// Nodes retired and not yet handed to a `reclaim` callback. Writers use it
  /// for backpressure: a count that keeps growing means a reader is stuck.
  public var outstandingCount: UInt64 {
    @_semantics("tarwin.context.any") get { outstanding.load(ordering: .acquiring) }
  }

  // Caller holds the gate. Put one privately owned node at the end of the
  // batch accumulating for the next grace period.
  // Invariant: `node` is valid and exclusively the reclaimer's from here until
  // `advance` hands it back, and every chain link is such a node.
  @_semantics("tarwin.context.any")
  private borrowing func enqueueRetired(_ node: UnsafeMutablePointer<EpochRetired>) {
    if let tail = unsafe pendingTail.load(ordering: .relaxed) {
      unsafe tail.pointee.next = node
    } else {
      unsafe pendingHead.store(node, ordering: .relaxed)
    }
    unsafe pendingTail.store(node, ordering: .relaxed)
    outstanding.wrappingAdd(1, ordering: .relaxed)
  }

  /// Queue storage that is already unreachable for new readers. The node must
  /// stay valid and untouched by its owner until `advance` hands it back.
  /// Use `retireInterrupts` instead where an interrupt context on the same
  /// CPU can retire from or advance this reclaimer.
  // Invariant: `node` is valid and exclusively the reclaimer's from here until
  // `advance` hands it back (the caller's promise above), and every chain
  // link is such a node; the chains change only under the gate.
  @_semantics("tarwin.context.any")
  public borrowing func retire(_ node: UnsafeMutablePointer<EpochRetired>) {
    unsafe node.pointee.next = nil
    gate.lock()
    unsafe enqueueRetired(node)
    gate.unlock()
  }

  /// Interrupt-safe retirement. `mask` runs before the gate is taken and the
  /// matching `restore` runs immediately after it is released; the queue
  /// mutation itself is exactly `retire`'s constant-time intrusive append.
  // Invariant: as `retire`.
  @_semantics("tarwin.context.any")
  public borrowing func retireInterrupts(
    _ node: UnsafeMutablePointer<EpochRetired>,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) {
    unsafe node.pointee.next = nil
    let ticket = gate.lockInterrupts(mask: mask)
    unsafe enqueueRetired(node)
    gate.unlockInterrupts(ticket, restore: restore)
  }

  // Caller holds the gate. Finish the batch in flight when its readers have
  // left, then start the next one. Both happen under the gate, so a node is
  // in `pending` exactly when it was retired after the last flip.
  // Invariant: Every chain link is a retired node the reclaimer still owns,
  // and the caller holds the gate.
  @_semantics("tarwin.context.any")
  private borrowing func step() {
    let ticket = graceTicket.load(ordering: .relaxed)
    if ticket != 0 {
      guard domain.finishGracePeriod(ticket) else { return }
      graceTicket.store(0, ordering: .relaxed)
      if let head = unsafe graceHead.load(ordering: .relaxed) {
        if let tail = unsafe readyTail.load(ordering: .relaxed) {
          unsafe tail.pointee.next = head
        } else {
          unsafe readyHead.store(head, ordering: .relaxed)
        }
        unsafe readyTail.store(graceTail.load(ordering: .relaxed), ordering: .relaxed)
        unsafe graceHead.store(nil, ordering: .relaxed)
        unsafe graceTail.store(nil, ordering: .relaxed)
      }
    }
    guard let head = unsafe pendingHead.load(ordering: .relaxed),
      let next = domain.beginGracePeriod()
    else { return }
    unsafe graceHead.store(head, ordering: .relaxed)
    unsafe graceTail.store(pendingTail.load(ordering: .relaxed), ordering: .relaxed)
    unsafe pendingHead.store(nil, ordering: .relaxed)
    unsafe pendingTail.store(nil, ordering: .relaxed)
    graceTicket.store(next, ordering: .relaxed)
  }

  // Caller holds the gate. Drive grace periods and cut at most `limit` ready
  // nodes from the chain. The returned nodes remain linked and become private
  // to the caller when the gate is released.
  // Invariant: Every chain link is a retired node the reclaimer still owns.
  @_semantics("tarwin.context.any")
  private borrowing func cutReady(
    limit: Int
  ) -> (first: UnsafeMutablePointer<EpochRetired>?, taken: Int) {
    step()
    var taken = 0
    let first = unsafe readyHead.load(ordering: .relaxed)
    var cursor = unsafe first
    while taken < limit, let node = unsafe cursor {
      unsafe cursor = node.pointee.next
      taken += 1
    }
    unsafe readyHead.store(cursor, ordering: .relaxed)
    if unsafe cursor == nil { unsafe readyTail.store(nil, ordering: .relaxed) }
    outstanding.wrappingSubtract(UInt64(taken), ordering: .relaxed)
    return unsafe (first, taken)
  }

  // Hand back a chain cut by `cutReady`; each link is read before its node is
  // handed to `reclaim`, because that callback may free the node.
  // Invariant: The `taken` nodes from `first` are private to this call.
  @_semantics("tarwin.context.any")
  private borrowing func handback(
    _ first: UnsafeMutablePointer<EpochRetired>?, taken: Int,
    reclaim: (UnsafeMutablePointer<EpochRetired>) -> Void
  ) {
    var cursor = unsafe first
    for _ in 0..<taken {
      let node = unsafe cursor!
      unsafe cursor = node.pointee.next
      unsafe reclaim(node)
    }
  }

  /// Drive grace periods and hand back at most `limit` nodes whose readers
  /// have all left, oldest first. `reclaim` runs outside the gate and owns the
  /// node from then on. Returns the number handed back. Never blocks: call it
  /// again (from a timer tick, an idle CPU or the next retirement) while
  /// `outstandingCount` is nonzero. Use `advanceInterrupts` instead where an
  /// interrupt context on the same CPU can retire from or advance this
  /// reclaimer.
  // Invariant: Every chain link is a retired node the reclaimer still owns.
  // The chain is cut under the gate; the `taken` nodes are then private to
  // this call, and each link is read before its node is handed back.
  @_semantics("tarwin.context.any")
  @discardableResult
  public borrowing func advance(
    limit: Int, reclaim: (UnsafeMutablePointer<EpochRetired>) -> Void
  ) -> Int {
    gate.lock()
    let batch = unsafe cutReady(limit: limit)
    let taken = unsafe batch.taken
    gate.unlock()
    unsafe handback(batch.first, taken: taken, reclaim: reclaim)
    return taken
  }

  /// Interrupt-safe advancement. Interrupts are masked only for the bounded
  /// critical section that drives the epoch state and cuts the ready chain;
  /// the exact token is restored before any `reclaim` callback runs, so node
  /// destruction and its downstream work never extend the masked section.
  // Invariant: as `advance`.
  @_semantics("tarwin.context.any")
  @discardableResult
  public borrowing func advanceInterrupts(
    limit: Int,
    mask: () -> UInt64, restore: (UInt64) -> Void,
    reclaim: (UnsafeMutablePointer<EpochRetired>) -> Void
  ) -> Int {
    let ticket = gate.lockInterrupts(mask: mask)
    let batch = unsafe cutReady(limit: limit)
    let taken = unsafe batch.taken
    gate.unlockInterrupts(ticket, restore: restore)
    unsafe handback(batch.first, taken: taken, reclaim: reclaim)
    return taken
  }
}
