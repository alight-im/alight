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

/// Consistent fixed-chain accounting for one `EpochReclaimer` at the edge
/// of its state gate. `graceTicket` is zero when no grace period is in
/// flight. The three chain counts partition the outstanding nodes: pending
/// nodes retired after the latest flip, grace nodes whose reader bank is
/// still draining and ready nodes already safe to reclaim but not yet handed
/// to a bounded `advance` quantum.
///
/// This report is constant-time even when the chains are long because the
/// counts are maintained beside the intrusive links. It is diagnostic and
/// backpressure evidence, not a second ownership protocol: only `advance`
/// hands nodes back.
public struct EpochReclaimReport: Equatable, Sendable {
  public let pendingCount: UInt64
  public let graceCount: UInt64
  public let readyCount: UInt64
  public let outstandingCount: UInt64
  public let graceTicket: UInt64

  @_semantics("tarwin.context.any")
  public init(
    pendingCount: UInt64, graceCount: UInt64, readyCount: UInt64,
    outstandingCount: UInt64, graceTicket: UInt64
  ) {
    self.pendingCount = pendingCount
    self.graceCount = graceCount
    self.readyCount = readyCount
    self.outstandingCount = outstandingCount
    self.graceTicket = graceTicket
  }
}

/// Result of asking a reclaimer which participant slots still pin its
/// current grace period. `inactive` is distinct from `noGrace`: the reclaimer
/// had a ticket when interrogated, but that ticket completed before a full
/// scan could be proven race-free. An active report carries aggregate exact
/// evidence while the visitor receives every lagging slot in slot order.
public enum EpochReclaimLagReport: Equatable, Sendable {
  case noGrace
  case inactive(ticket: UInt64)
  case active(ticket: UInt64, laggingSlots: Int, readers: UInt64)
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
/// The gate is a FIFO spinlock held for constant work in `retire` or one
/// prelinked `retireBatch` splice and for at most `limit` link reads in
/// `advance`. Batch linking itself happens before the gate while the nodes are
/// still private to their owner. State-moving operations accept a caller-shaped
/// non-sleeping relaxation hint; it runs only on a lost retry of that short
/// gate, never as epoch waiting, never on an uncontended fast path and never
/// inside a reclaim callback. A composition whose retirement or
/// advancement can run both in interrupt context and below it uses
/// `retireInterrupts`, `retireBatchInterrupts` or `advanceInterrupts`:
/// masking only around the outer call is easy to miss, and entering the gate
/// unmasked lets an interrupt on the same CPU spin on a lock its interrupted
/// victim already holds.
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
  // Exact node cardinalities of the three chains. They change only under
  // the gate, so a report taken there is one consistent chain snapshot even
  // though readers outside the gate can inspect each word independently.
  private let pendingCount = Atomic<UInt64>(0)
  private let graceCount = Atomic<UInt64>(0)
  private let readyCount = Atomic<UInt64>(0)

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
    pendingCount.wrappingAdd(1, ordering: .relaxed)
    outstanding.wrappingAdd(1, ordering: .relaxed)
  }

  /// Queue storage that is already unreachable for new readers. The node must
  /// stay valid and untouched by its owner until `advance` hands it back.
  /// `pause` shapes only contention on the reclamation gate. Use
  /// `retireInterrupts` instead where an interrupt context on the same
  /// CPU can retire from or advance this reclaimer.
  // Invariant: `node` is valid and exclusively the reclaimer's from here until
  // `advance` hands it back (the caller's promise above), and every chain
  // link is such a node; the chains change only under the gate.
  @_semantics("tarwin.context.any")
  public borrowing func retire(
    _ node: UnsafeMutablePointer<EpochRetired>,
    pause: () -> Void = {}
  ) {
    unsafe node.pointee.next = nil
    gate.lock(pause: pause)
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
    pause: () -> Void = {},
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) {
    unsafe node.pointee.next = nil
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    unsafe enqueueRetired(node)
    gate.unlockInterrupts(ticket, restore: restore)
  }

  // Link a privately owned batch outside the gate. The caller's staging
  // buffer is read-only evidence; ownership transfers node by node, in buffer
  // order, when the batch is appended. Every element must be distinct and
  // exclusively transferrable, just as with repeated `retire` calls.
  // Invariant: every node named by `nodes` is valid and untouched by its old
  // owner during this call; the links written here are private until the
  // caller appends the batch under the gate.
  @_semantics("tarwin.context.any")
  private borrowing func linkRetiredBatch(
    _ nodes: UnsafeBufferPointer<UnsafeMutablePointer<EpochRetired>>
  ) -> (first: UnsafeMutablePointer<EpochRetired>, last: UnsafeMutablePointer<EpochRetired>, count: UInt64)? {
    guard let first = unsafe nodes.first, let last = unsafe nodes.last else { return nil }
    for index in nodes.indices {
      let node = unsafe nodes[index]
      unsafe node.pointee.next = index + 1 == nodes.count ? nil : nodes[index + 1]
    }
    return unsafe (first, last, UInt64(nodes.count))
  }

  // Caller holds the gate. Append a batch already linked in retirement order.
  // The gate edge is constant-time because the order and terminal nil link
  // were prepared while the nodes were still private to the caller.
  // Invariant: as `enqueueRetired`, for every node in the batch.
  @_semantics("tarwin.context.any")
  private borrowing func enqueueRetiredBatch(
    first: UnsafeMutablePointer<EpochRetired>,
    last: UnsafeMutablePointer<EpochRetired>,
    count: UInt64
  ) {
    if let tail = unsafe pendingTail.load(ordering: .relaxed) {
      unsafe tail.pointee.next = first
    } else {
      unsafe pendingHead.store(first, ordering: .relaxed)
    }
    unsafe pendingTail.store(last, ordering: .relaxed)
    pendingCount.wrappingAdd(count, ordering: .relaxed)
    outstanding.wrappingAdd(count, ordering: .relaxed)
  }

  /// Queue a batch of already unreachable nodes in buffer order. The batch
  /// is linked while private to the caller and appended with one gate
  /// acquisition, so a replacement of a table or tree does not pay one gate
  /// round trip per node. `nodes` is only staging evidence for the call; use
  /// fixed caller storage for it in kernel compositions. Its elements must be
  /// distinct. An empty batch is a no-op.
  // Invariant: as `retire`, for every distinct element of `nodes`.
  @_semantics("tarwin.context.any")
  public borrowing func retireBatch(
    _ nodes: UnsafeBufferPointer<UnsafeMutablePointer<EpochRetired>>,
    pause: () -> Void = {}
  ) {
    guard let batch = unsafe linkRetiredBatch(nodes) else { return }
    gate.lock(pause: pause)
    unsafe enqueueRetiredBatch(first: batch.first, last: batch.last, count: batch.count)
    gate.unlock()
  }

  /// Interrupt-safe batch retirement. The caller's mask is taken once around
  /// the constant-time append, after batch linking has completed and before
  /// the gate; the exact token is restored immediately after gate release.
  // Invariant: as `retireBatch`.
  @_semantics("tarwin.context.any")
  public borrowing func retireBatchInterrupts(
    _ nodes: UnsafeBufferPointer<UnsafeMutablePointer<EpochRetired>>,
    pause: () -> Void = {},
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) {
    guard let batch = unsafe linkRetiredBatch(nodes) else { return }
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    unsafe enqueueRetiredBatch(first: batch.first, last: batch.last, count: batch.count)
    gate.unlockInterrupts(ticket, restore: restore)
  }

  // Caller holds the gate. The atomics are relaxed because the gate is the
  // consistency edge: every mutation of these counts happens in this same
  // critical section.
  @_semantics("tarwin.context.any")
  private borrowing func reportLocked() -> EpochReclaimReport {
    EpochReclaimReport(
      pendingCount: pendingCount.load(ordering: .relaxed),
      graceCount: graceCount.load(ordering: .relaxed),
      readyCount: readyCount.load(ordering: .relaxed),
      outstandingCount: outstanding.load(ordering: .relaxed),
      graceTicket: graceTicket.load(ordering: .relaxed))
  }

  /// Take one consistent constant-time account of the fixed reclamation
  /// chains. The report lets a writer distinguish work not yet assigned to a
  /// grace period, work waiting on readers and work already safe but outside
  /// the current bounded handback quantum. It does not scan any chain, so its
  /// cost is independent of both backlog and participant count. Use
  /// `reportInterrupts` where interrupt context can enter this reclaimer.
  @_semantics("tarwin.context.any")
  public borrowing func report(pause: () -> Void = {}) -> EpochReclaimReport {
    gate.lock(pause: pause)
    let result = reportLocked()
    gate.unlock()
    return result
  }

  /// Interrupt-safe form of `report`. Only the tiny accounting snapshot is
  /// masked; no chain or participant slot is walked inside the critical
  /// section.
  @_semantics("tarwin.context.any")
  public borrowing func reportInterrupts(
    pause: () -> Void = {},
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> EpochReclaimReport {
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = reportLocked()
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  /// Identify the participant slots still pinning the reclaimer's current
  /// grace period. The ticket is sampled atomically and the domain scan
  /// rechecks it after visiting every slot, so `.active` evidence is known
  /// not to have raced completion. If completion won concurrently the result
  /// is `.inactive` with the ticket that was being inspected, never a
  /// half-valid mixture of reader evidence. This operation takes no
  /// reclaimer gate and therefore needs no interrupt-safe variant; it is
  /// already a bounded scan of atomic reader slots.
  @_semantics("tarwin.context.any")
  public borrowing func inspectLag(
    visit: (EpochReaderLag) -> Void = { _ in }
  ) -> EpochReclaimLagReport {
    let ticket = graceTicket.load(ordering: .acquiring)
    guard ticket != 0 else { return .noGrace }
    switch domain.scanLaggingReaders(ticket: ticket, visit: visit) {
    case .notActive:
      return .inactive(ticket: ticket)
    case .complete(let laggingSlots, let readers):
      return .active(ticket: ticket, laggingSlots: laggingSlots, readers: readers)
    }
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
        readyCount.wrappingAdd(graceCount.load(ordering: .relaxed), ordering: .relaxed)
        graceCount.store(0, ordering: .relaxed)
      }
    }
    guard let head = unsafe pendingHead.load(ordering: .relaxed),
      let next = domain.beginGracePeriod()
    else { return }
    unsafe graceHead.store(head, ordering: .relaxed)
    unsafe graceTail.store(pendingTail.load(ordering: .relaxed), ordering: .relaxed)
    unsafe pendingHead.store(nil, ordering: .relaxed)
    unsafe pendingTail.store(nil, ordering: .relaxed)
    graceCount.store(pendingCount.load(ordering: .relaxed), ordering: .relaxed)
    pendingCount.store(0, ordering: .relaxed)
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
    readyCount.wrappingSubtract(UInt64(taken), ordering: .relaxed)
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
  /// `outstandingCount` is nonzero. `pause` shapes only a lost retry of the
  /// bounded epoch-step/chain-cut gate and is never invoked by handback. Use
  /// `advanceInterrupts` instead where an interrupt context on the same CPU
  /// can retire from or advance this reclaimer.
  // Invariant: Every chain link is a retired node the reclaimer still owns.
  // The chain is cut under the gate; the `taken` nodes are then private to
  // this call, and each link is read before its node is handed back.
  @_semantics("tarwin.context.any")
  @discardableResult
  public borrowing func advance(
    pause: () -> Void = {},
    limit: Int, reclaim: (UnsafeMutablePointer<EpochRetired>) -> Void
  ) -> Int {
    gate.lock(pause: pause)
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
    pause: () -> Void = {},
    limit: Int,
    mask: () -> UInt64, restore: (UInt64) -> Void,
    reclaim: (UnsafeMutablePointer<EpochRetired>) -> Void
  ) -> Int {
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let batch = unsafe cutReady(limit: limit)
    let taken = unsafe batch.taken
    gate.unlockInterrupts(ticket, restore: restore)
    unsafe handback(batch.first, taken: taken, reclaim: reclaim)
    return taken
  }
}
