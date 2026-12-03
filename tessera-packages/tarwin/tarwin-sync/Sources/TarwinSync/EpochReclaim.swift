import Synchronization

/// Intrusive link the owner embeds in storage it retires through an
/// `EpochReclaimer`. The owner recovers its container from the node address;
/// the reclaimer never interprets the storage around the link.
public struct EpochRetired {
  fileprivate var next: UnsafeMutablePointer<EpochRetired>? = nil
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
/// most `limit` link reads in `advance`. A composition that retires from
/// interrupt context masks interrupts around both calls.
public struct EpochReclaimer: ~Copyable, @unchecked Sendable {
  /// Readers enter this domain (`domain.withRead(slot:)`, with their CPU's
  /// slot) around every access to storage that may be retired here.
  public let domain: EpochDomain
  private let gate = KernelSpinLock()
  private let pendingHead = Atomic<UnsafeMutablePointer<EpochRetired>?>(nil)
  private let pendingTail = Atomic<UnsafeMutablePointer<EpochRetired>?>(nil)
  private let graceHead = Atomic<UnsafeMutablePointer<EpochRetired>?>(nil)
  private let graceTail = Atomic<UnsafeMutablePointer<EpochRetired>?>(nil)
  private let readyHead = Atomic<UnsafeMutablePointer<EpochRetired>?>(nil)
  private let readyTail = Atomic<UnsafeMutablePointer<EpochRetired>?>(nil)
  // Zero means no grace period is in flight; EpochDomain tickets are odd.
  private let graceTicket = Atomic<UInt64>(0)
  private let outstanding = Atomic<UInt64>(0)

  /// `slots` is the domain's per-CPU reader storage (`EpochDomain.init`).
  public init?(slots: UnsafeMutableBufferPointer<EpochReaderSlot>) {
    guard let domain = EpochDomain(slots: slots) else { return nil }
    self.domain = domain
  }

  /// Nodes retired and not yet handed to a `reclaim` callback. Writers use it
  /// for backpressure: a count that keeps growing means a reader is stuck.
  public var outstandingCount: UInt64 { outstanding.load(ordering: .acquiring) }

  /// Queue storage that is already unreachable for new readers. The node must
  /// stay valid and untouched by its owner until `advance` hands it back.
  public borrowing func retire(_ node: UnsafeMutablePointer<EpochRetired>) {
    node.pointee.next = nil
    gate.lock()
    if let tail = pendingTail.load(ordering: .relaxed) {
      tail.pointee.next = node
    } else {
      pendingHead.store(node, ordering: .relaxed)
    }
    pendingTail.store(node, ordering: .relaxed)
    outstanding.wrappingAdd(1, ordering: .relaxed)
    gate.unlock()
  }

  // Caller holds the gate. Finish the batch in flight when its readers have
  // left, then start the next one. Both happen under the gate, so a node is
  // in `pending` exactly when it was retired after the last flip.
  private borrowing func step() {
    let ticket = graceTicket.load(ordering: .relaxed)
    if ticket != 0 {
      guard domain.finishGracePeriod(ticket) else { return }
      graceTicket.store(0, ordering: .relaxed)
      if let head = graceHead.load(ordering: .relaxed) {
        if let tail = readyTail.load(ordering: .relaxed) {
          tail.pointee.next = head
        } else {
          readyHead.store(head, ordering: .relaxed)
        }
        readyTail.store(graceTail.load(ordering: .relaxed), ordering: .relaxed)
        graceHead.store(nil, ordering: .relaxed)
        graceTail.store(nil, ordering: .relaxed)
      }
    }
    guard let head = pendingHead.load(ordering: .relaxed),
      let next = domain.beginGracePeriod()
    else { return }
    graceHead.store(head, ordering: .relaxed)
    graceTail.store(pendingTail.load(ordering: .relaxed), ordering: .relaxed)
    pendingHead.store(nil, ordering: .relaxed)
    pendingTail.store(nil, ordering: .relaxed)
    graceTicket.store(next, ordering: .relaxed)
  }

  /// Drive grace periods and hand back at most `limit` nodes whose readers
  /// have all left, oldest first. `reclaim` runs outside the gate and owns the
  /// node from then on. Returns the number handed back. Never blocks: call it
  /// again (from a timer tick, an idle CPU or the next retirement) while
  /// `outstandingCount` is nonzero.
  @discardableResult
  public borrowing func advance(
    limit: Int, reclaim: (UnsafeMutablePointer<EpochRetired>) -> Void
  ) -> Int {
    gate.lock()
    step()
    var taken = 0
    let first = readyHead.load(ordering: .relaxed)
    var cursor = first
    while taken < limit, let node = cursor {
      cursor = node.pointee.next
      taken += 1
    }
    readyHead.store(cursor, ordering: .relaxed)
    if cursor == nil { readyTail.store(nil, ordering: .relaxed) }
    outstanding.wrappingSubtract(UInt64(taken), ordering: .relaxed)
    gate.unlock()
    cursor = first
    for _ in 0..<taken {
      let node = cursor!
      // The callback may free the node; read its link first.
      cursor = node.pointee.next
      reclaim(node)
    }
    return taken
  }
}
