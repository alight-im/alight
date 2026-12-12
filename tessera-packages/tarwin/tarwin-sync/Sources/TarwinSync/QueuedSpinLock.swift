import Synchronization

/// One caller-pinned waiting node of a `KernelMcsSpinLock`.
///
/// A node names one execution context that can wait on the lock: for example
/// a CPU while the composition guarantees only one context on that CPU can
/// enter the lock, a thread that cannot be co-rescheduled with another user
/// of the same node while spinning, or an interrupt level represented
/// explicitly by the architecture composition. It must not be used for two
/// acquisitions at once. The lock detects that misuse and returns
/// `.contextBusy` rather than corrupting the queue, but re-entering the same
/// spinlock from one context remains invalid synchronization use:
/// the correct response is to fix the lock nesting, not to treat the refusal
/// as success.
///
/// The waiting word is in the node rather than beside the lock tail. Waiting
/// CPUs therefore spin on separate cache-line-scale records instead of all
/// pulling one owner word exclusive. Padding is performance layout, not
/// protocol state.
public struct KernelMcsNode: ~Copyable, Sendable {
  fileprivate let next = Atomic<UInt64>(0)
  fileprivate let waiting = Atomic<UInt8>(0)
  // Lifecycle and serial share one atomic word. Multiples of four are free,
  // one above a free value is a live acquisition ticket, and three above it is
  // the exclusive releasing state. One atomic compare-exchange can therefore
  // prove both node admission and exactly-once release authority; independent
  // occupied/serial words would leave a double-release race between them.
  fileprivate let state = Atomic<UInt64>(0)
  private let padding: (
    UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
    UInt64, UInt64, UInt64, UInt64, UInt64, UInt64
  ) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)

  /// Initialize a clear node. The node is not independently valid storage for
  /// acquisitions until the caller pins a slab containing it and constructs
  /// the lock, which reinitializes every protocol word as one admission edge.
  @_semantics("tarwin.context.any")
  public init() {}
}

/// Ownership evidence for one acquired MCS queue position. The node index is
/// public because it is the caller's own execution-context storage; the
/// serial stays private so a stale ticket cannot be manufactured outside the
/// primitive.
public struct KernelMcsTicket: Equatable, Sendable {
  public let node: Int
  fileprivate let serial: UInt64

  // Internal rather than public: only the primitive and its module tests may
  // construct ticket evidence. External callers receive tickets exclusively
  // from successful acquisitions.
  @_semantics("tarwin.context.any")
  init(node: Int, serial: UInt64) {
    self.node = node
    self.serial = serial
  }
}

/// Result of a blocking-form MCS spinlock admission. The operation is called
/// blocking only because it can spin for the current owner; it never sleeps,
/// allocates or invokes the scheduler.
public enum KernelMcsAcquireResult: Equatable, Sendable {
  /// This exact queue position owns the lock.
  case acquired(KernelMcsTicket)
  /// The supplied node is already part of an acquisition. Nothing was queued.
  case contextBusy
  /// The node index is outside the pinned node storage.
  case invalid
}

/// Result of a nonblocking MCS spinlock admission.
public enum KernelMcsTryAcquireResult: Equatable, Sendable {
  /// This exact queue position owns the lock.
  case acquired(KernelMcsTicket)
  /// The lock tail was occupied at the admission edge. Nothing was queued.
  case contended
  /// The supplied node is already part of an acquisition. Nothing was queued.
  case contextBusy
  /// The node index is outside the pinned node storage.
  case invalid
}

/// Result of releasing one MCS ticket.
public enum KernelMcsReleaseResult: Equatable, Sendable {
  /// Ownership ended or transferred to the first queued successor.
  case released
  /// The ticket names valid storage but is not its live acquisition serial.
  /// Ownership was not changed.
  case stale
  /// The ticket names storage outside this lock.
  case invalid
}

/// Result of a scoped blocking-form MCS critical section. `.completed` means
/// the lock was acquired, the body ran and the exact ownership was released;
/// the ticket never escapes the scoped operation. Failure cases mean the body
/// did not run and no ownership exists.
public enum KernelMcsScopedLockResult<R: ~Copyable>: ~Copyable {
  case completed(R)
  case contextBusy
  case invalid
}

/// Result of a scoped nonblocking MCS critical section. `.completed` means
/// the empty tail was claimed, the body ran and the exact ownership was
/// released; every refusal leaves the lock and caller-owned node untouched.
public enum KernelMcsScopedTryLockResult<R: ~Copyable>: ~Copyable {
  case completed(R)
  case contended
  case contextBusy
  case invalid
}

/// Interrupt-carrying ownership evidence. `token` is the exact value returned
/// by the architecture mask operation and is consumed only by the matching
/// restore operation supplied to `unlockInterrupts`.
public struct KernelMcsInterruptTicket: Equatable, Sendable {
  /// Ownership evidence for the lock queue position.
  public let ticket: KernelMcsTicket
  /// Opaque architecture token returned by the mask operation and consumed by
  /// its matching restore operation.
  public let token: UInt64
}

/// Result of interrupt-safe blocking-form admission. Failure forms restore
/// the architecture interrupt state before returning, so no token escapes a
/// failed acquisition.
public enum KernelMcsInterruptAcquireResult: Equatable, Sendable {
  /// The lock was acquired while interrupts were masked.
  case acquired(KernelMcsInterruptTicket)
  /// The node was already in use; interrupt state was restored.
  case contextBusy
  /// The node index was outside fixed storage; interrupt state was restored.
  case invalid
}

/// Result of interrupt-safe nonblocking admission. Failure forms restore the
/// architecture interrupt state before returning, so no token escapes a
/// failed attempt.
public enum KernelMcsInterruptTryAcquireResult: Equatable, Sendable {
  /// The empty tail was claimed while interrupts were masked.
  case acquired(KernelMcsInterruptTicket)
  /// The tail was occupied; nothing was queued and interrupt state was restored.
  case contended
  /// The node was already in use; interrupt state was restored.
  case contextBusy
  /// The node index was outside fixed storage; interrupt state was restored.
  case invalid
}

/// Scalable fixed-storage queued spinlock using the MCS queue protocol.
///
/// `KernelSpinLock`'s ticket mechanism is exact and FIFO, but every waiting
/// CPU reads one shared owner word. On a machine with thousands of CPUs a
/// heavily contended short gate can spend much of its cost moving that line
/// around the machine even though every critical section itself is tiny.
/// `KernelMcsSpinLock` keeps the same FIFO ownership order while making each
/// waiter spin on its own padded node. The only global queue operation in an
/// acquisition is one atomic tail exchange; release touches the successor's
/// node once, or compare-exchanges the tail back to empty when no successor is
/// linked.
///
/// Nodes are fixed caller-pinned storage supplied at initialization. A caller
/// chooses one node for every execution context that can enter the lock and
/// passes that node's index to every acquisition. The node remains owned by
/// the acquisition until its matching unlock returns. Supplying one node to
/// two simultaneous acquisitions is answered as `.contextBusy`; supply one
/// node per context instead. Nodes are not a dynamic allocation mechanism:
/// adding or removing execution contexts means composing a lock whose pinned
/// node slab covers the machine's context population.
///
/// The lock is FIFO by tail insertion order. This is not a promise that a
/// waiter makes progress while interrupts or preemption stop its CPU; it is
/// the exact queue order once a context's tail exchange has occurred. The
/// primitive never sleeps, never allocates and never scans the node slab. It
/// is suitable for short critical sections in interrupt-capable code when the
/// caller uses the interrupt forms with the architecture's mask/restore pair.
///
/// In a debug lock-order image a classed instance participates in the same
/// validation as `KernelSpinLock`: blocking-form acquisition records the
/// order before waiting, successful try acquisition records the same held
/// nesting order before its critical section, and release removes the held
/// class after ownership transfer or lock retirement.
public struct KernelMcsSpinLock: ~Copyable, Sendable {
  /// Zero means empty; nonzero is one plus the tail node index. Encoding in
  /// one word keeps the queue-empty state distinguishable from node zero.
  private let tail = Atomic<UInt64>(0)
  private let nodes: PinnedSlab<KernelMcsNode>
  #if TARWIN_LOCK_ORDER
    private let lockClass: UInt16
  #endif

  /// Initialize over freshly initialized, pinned node storage. The storage
  /// must remain alive and must be reached only through this lock until the
  /// lock and every acquisition derived from it are gone. Empty storage is
  /// refused because no execution context could ever acquire the lock.
  // Invariant: The caller's promise, taken once (see the type's comment):
  // the storage is initialized, pinned and reached only through this value
  // for as long as it exists.
  @_semantics("tarwin.context.any")
  public init?(
    nodes: UnsafeMutableBufferPointer<KernelMcsNode>,
    class lockClass: LockClass = .none
  ) {
    guard let nodes = unsafe PinnedSlab(nodes) else { return nil }
    for index in nodes.indices {
      nodes[index].next.store(0, ordering: .relaxed)
      nodes[index].waiting.store(0, ordering: .relaxed)
      nodes[index].state.store(0, ordering: .relaxed)
    }
    self.nodes = nodes
    #if TARWIN_LOCK_ORDER
      self.lockClass = lockClass.raw
    #endif
  }

  /// Number of fixed execution-context nodes. This is immutable storage shape,
  /// not a snapshot of queue occupancy.
  @_semantics("tarwin.context.any")
  public borrowing func capacity() -> Int { nodes.count }

  @_semantics("tarwin.context.any")
  private borrowing func encoded(_ node: Int) -> UInt64 {
    UInt64(truncatingIfNeeded: node) &+ 1
  }

  @_semantics("tarwin.context.any")
  private borrowing func valid(_ node: Int) -> Bool {
    node >= 0 && node < nodes.count
  }

  /// Claim the caller's node and return its exact acquisition serial. The low
  /// two lifecycle bits make overlapping use a typed refusal rather than queue
  /// corruption; correct callers never see it because one execution context
  /// cannot be inside two acquisitions at once. Retrying after a lost compare
  /// exchange is required only because the other claimant may already have
  /// released again; if the observed state is still busy the refusal is exact.
  @_semantics("tarwin.context.any")
  private borrowing func claim(_ node: Int) -> UInt64? {
    while true {
      let current = nodes[node].state.load(ordering: .acquiring)
      guard (current & 3) == 0 else { return nil }
      let ticket = current &+ 1
      if nodes[node].state.compareExchange(
        expected: current, desired: ticket, ordering: .acquiring
      ).exchanged {
        return ticket
      }
    }
  }

  // Caller is the unique releasing owner proven by the release compare-
  // exchange, or is retiring a failed nonblocking claim before any queue
  // ownership existed. Advance to the next free generation in one store so a
  // later claimant cannot observe a half-retired node.
  @_semantics("tarwin.context.any")
  private borrowing func retire(_ node: Int, ticket serial: UInt64) {
    nodes[node].state.store(serial &+ 3, ordering: .releasing)
  }

  // Caller has claimed `node` for the supplied acquisition serial. Reset the
  // queue fields before tail insertion; the tail exchange's release edge is
  // what publishes them to the predecessor and releasing owner.
  @_semantics("tarwin.context.any")
  private borrowing func arm(_ node: Int) {
    nodes[node].next.store(0, ordering: .relaxed)
    nodes[node].waiting.store(1, ordering: .relaxed)
  }

  // Caller has claimed `node` and initialized it for acquisition.
  @_semantics("tarwin.context.any")
  private borrowing func enqueueAndWait(
    node: Int, serial: UInt64, pause: () -> Void
  ) -> KernelMcsTicket {
    let mine = encoded(node)
    let predecessor = tail.exchange(mine, ordering: .acquiringAndReleasing)
    if predecessor != 0 {
      let predecessorNode = Int(predecessor &- 1)
      nodes[predecessorNode].next.store(mine, ordering: .releasing)
      while nodes[node].waiting.load(ordering: .acquiring) != 0 { pause() }
    }
    return KernelMcsTicket(node: node, serial: serial)
  }

  /// Acquire the lock, spinning on this caller's own node until every earlier
  /// queued owner has released. The caller must not already be using `node`
  /// for another acquisition and must eventually pass the returned ticket to
  /// `unlock` exactly once.
  @_semantics("tarwin.context.any")
  public borrowing func lock(node: Int) -> KernelMcsAcquireResult {
    lock(node: node, pause: {})
  }

  /// Acquire with the caller's architecture relaxation hint in the local-node
  /// waiting loop. `pause` runs only after this caller has linked behind an
  /// earlier owner; it is never invoked for immediate empty-tail acquisition,
  /// never changes FIFO order and must be bounded, non-sleeping and unable to
  /// re-enter synchronization. Use the architecture's spin hint (`pause`,
  /// `yield` or the exact machine no-op where none exists).
  @_semantics("tarwin.context.any")
  public borrowing func lock(node: Int, pause: () -> Void) -> KernelMcsAcquireResult {
    guard valid(node) else { return .invalid }
    guard let serial = claim(node) else { return .contextBusy }
    // A refused overlapping acquisition neither waits nor becomes held, so it
    // must not record even a temporary lock-order edge. Validation starts here,
    // after admission but before tail insertion, and therefore covers every
    // acquisition that can actually wait.
    #if TARWIN_LOCK_ORDER
      LockOrderDebug.acquire(lockClass, pause: pause)
    #endif
    arm(node)
    return .acquired(enqueueAndWait(node: node, serial: serial, pause: pause))
  }

  /// Try to acquire without queueing or spinning. `.contended` means the
  /// tail was nonempty at the atomic admission edge; the lock may become free
  /// immediately afterwards, but nothing belonging to this caller was queued.
  /// The tail admission itself has no retry; in a lock-order debug image
  /// `pause` shapes only contention inside validation's first-edge gate after
  /// a successful try.
  @_semantics("tarwin.context.any")
  public borrowing func tryLock(node: Int, pause: () -> Void = {}) -> KernelMcsTryAcquireResult {
    guard valid(node) else { return .invalid }
    guard let serial = claim(node) else { return .contextBusy }
    arm(node)
    let mine = encoded(node)
    guard tail.compareExchange(
      expected: 0, desired: mine, ordering: .acquiringAndReleasing
    ).exchanged else {
      retire(node, ticket: serial)
      return .contended
    }
    #if TARWIN_LOCK_ORDER
      LockOrderDebug.hold(lockClass, pause: pause)
    #endif
    return .acquired(KernelMcsTicket(node: node, serial: serial))
  }

  /// Release the exact live ticket without a caller-shaped relaxation hint.
  /// This is the small-section default; contended machine hot spots should use
  /// `unlock(_:pause:)` so the successor-link wait carries the architecture's
  /// spin hint as well.
  @_semantics("tarwin.context.any")
  public borrowing func unlock(_ ticket: KernelMcsTicket) -> KernelMcsReleaseResult {
    unlock(ticket, pause: {})
  }

  /// Release the exact live ticket. One atomic lifecycle transition first
  /// selects the releasing copy, so copied tickets raced by incorrect caller
  /// use cannot perform two handoffs: one observes `.released` and the others
  /// observe `.stale`. If a successor had already linked its node, ownership
  /// transfers by clearing that successor's waiting word; otherwise the tail
  /// compare-exchange retires the lock as empty. The node is not reusable
  /// until this operation returns, even though ownership may already have
  /// moved to the successor inside the first half of release.
  ///
  /// `pause` shapes only the bounded window in which a successor has claimed
  /// the tail but has not yet published its link. It is never invoked when the
  /// lock retires empty or a successor link is already visible, and it follows
  /// the same bounded non-sleeping contract as acquisition's pause.
  @_semantics("tarwin.context.any")
  public borrowing func unlock(
    _ ticket: KernelMcsTicket, pause: () -> Void
  ) -> KernelMcsReleaseResult {
    let node = ticket.node
    guard valid(node) else { return .invalid }
    // Enter the exclusive releasing state before touching queue ownership.
    // This one compare-exchange is the exactly-once release edge: a copied or
    // stale ticket that races the live release observes a different lifecycle
    // word and cannot perform a second handoff. Atomicity alone selects the
    // releaser, so the compare-exchange is relaxed; the ownership-release
    // ordering is supplied below by the tail retirement compare-exchange or
    // successor waiting-word store as appropriate.
    guard nodes[node].state.compareExchange(
      expected: ticket.serial,
      desired: ticket.serial &+ 2,
      ordering: .relaxed
    ).exchanged else { return .stale }

    let mine = encoded(node)
    var successor = nodes[node].next.load(ordering: .acquiring)
    if successor == 0 {
      if tail.compareExchange(
        expected: mine, desired: 0, ordering: .acquiringAndReleasing
      ).exchanged {
        retire(node, ticket: ticket.serial)
        #if TARWIN_LOCK_ORDER
          LockOrderDebug.release(lockClass)
        #endif
        return .released
      }
      // A successor has exchanged the tail but has not yet published its
      // link. That gap is bounded by one independent store in the successor;
      // wait here rather than falsely retiring the lock while it owns a
      // queue position.
      while successor == 0 {
        pause()
        successor = nodes[node].next.load(ordering: .acquiring)
      }
    }

    let successorNode = Int(successor &- 1)
    nodes[successorNode].waiting.store(0, ordering: .releasing)
    retire(node, ticket: ticket.serial)
    #if TARWIN_LOCK_ORDER
      LockOrderDebug.release(lockClass)
    #endif
    return .released
  }

  /// Run `body` inside one blocking-form acquisition and release that exact
  /// ownership even when the body throws. The ticket remains inside the
  /// operation, so caller code cannot copy it, release it early or retain it
  /// after the critical section. `pause` shapes both acquisition waiting and
  /// the successor-link publication window of the matching release.
  @_semantics("tarwin.context.any")
  public borrowing func withLock<R: ~Copyable>(
    node: Int, pause: () -> Void = {}, _ body: () throws -> R
  ) rethrows -> KernelMcsScopedLockResult<R> {
    switch lock(node: node, pause: pause) {
    case .acquired(let ticket):
      defer {
        guard unlock(ticket, pause: pause) == .released else {
          preconditionFailure("scoped MCS ticket changed ownership inside its critical section")
        }
      }
      return .completed(try body())
    case .contextBusy:
      return .contextBusy
    case .invalid:
      return .invalid
    }
  }

  /// Run `body` inside one successful nonblocking acquisition and release
  /// that exact ownership even when the body throws. `.contended`,
  /// `.contextBusy` and `.invalid` run neither the body nor a release and
  /// preserve exactly the non-scoped admission distinctions.
  @_semantics("tarwin.context.any")
  public borrowing func withTryLock<R: ~Copyable>(
    node: Int, pause: () -> Void = {}, _ body: () throws -> R
  ) rethrows -> KernelMcsScopedTryLockResult<R> {
    switch tryLock(node: node, pause: pause) {
    case .acquired(let ticket):
      defer {
        guard unlock(ticket, pause: pause) == .released else {
          preconditionFailure("scoped MCS ticket changed ownership inside its critical section")
        }
      }
      return .completed(try body())
    case .contended:
      return .contended
    case .contextBusy:
      return .contextBusy
    case .invalid:
      return .invalid
    }
  }

  /// Interrupt-safe acquisition. The architecture mask is taken before any
  /// queue operation, so an interrupt on the same CPU cannot enter this lock
  /// unmasked and spin behind the interrupted owner. If admission fails before
  /// ownership exists, the matching restore runs inside this operation and no
  /// interrupt token escapes.
  @_semantics("tarwin.context.any")
  public borrowing func lockInterrupts(
    node: Int,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> KernelMcsInterruptAcquireResult {
    lockInterrupts(node: node, mask: mask, pause: {}, restore: restore)
  }

  /// Interrupt-safe acquisition with the architecture relaxation hint inside
  /// the masked local-node waiting loop. The pause runs with interrupts masked
  /// and must therefore be exactly the architecture's non-sleeping hint, never
  /// a yield or callback that can re-enable interrupts or enter another lock.
  @_semantics("tarwin.context.any")
  public borrowing func lockInterrupts(
    node: Int,
    mask: () -> UInt64,
    pause: () -> Void,
    restore: (UInt64) -> Void
  ) -> KernelMcsInterruptAcquireResult {
    let token = mask()
    switch lock(node: node, pause: pause) {
    case .acquired(let ticket):
      return .acquired(KernelMcsInterruptTicket(ticket: ticket, token: token))
    case .contextBusy:
      restore(token)
      return .contextBusy
    case .invalid:
      restore(token)
      return .invalid
    }
  }

  /// Interrupt-safe nonblocking acquisition. The mask covers the tail
  /// compare-exchange and the caller's subsequent critical section when the
  /// attempt succeeds. Contention or invalid admission restores the exact
  /// token before returning. `pause` has the same debug-validation-only
  /// meaning as in `tryLock` and runs inside the exact mask lifetime.
  @_semantics("tarwin.context.any")
  public borrowing func tryLockInterrupts(
    node: Int,
    pause: () -> Void = {},
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> KernelMcsInterruptTryAcquireResult {
    let token = mask()
    switch tryLock(node: node, pause: pause) {
    case .acquired(let ticket):
      return .acquired(KernelMcsInterruptTicket(ticket: ticket, token: token))
    case .contended:
      restore(token)
      return .contended
    case .contextBusy:
      restore(token)
      return .contextBusy
    case .invalid:
      restore(token)
      return .invalid
    }
  }

  /// Release interrupt-carrying ownership. The lock edge completes first and
  /// the exact architecture token is restored afterwards, even if the ticket
  /// is stale or invalid: the mask/restore pair belongs to the caller's
  /// interrupt state and must not be leaked by misuse evidence.
  @_semantics("tarwin.context.any")
  public borrowing func unlockInterrupts(
    _ interruptTicket: KernelMcsInterruptTicket,
    restore: (UInt64) -> Void
  ) -> KernelMcsReleaseResult {
    unlockInterrupts(interruptTicket, pause: {}, restore: restore)
  }

  /// Interrupt-carrying release with the architecture relaxation hint in the
  /// successor-link publication window. The hint runs with interrupts masked
  /// and follows the same non-sleeping contract as shaped acquisition; the
  /// exact interrupt token is still restored only after the ownership edge.
  @_semantics("tarwin.context.any")
  public borrowing func unlockInterrupts(
    _ interruptTicket: KernelMcsInterruptTicket,
    pause: () -> Void,
    restore: (UInt64) -> Void
  ) -> KernelMcsReleaseResult {
    let result = unlock(interruptTicket.ticket, pause: pause)
    restore(interruptTicket.token)
    return result
  }

  /// Run `body` inside one interrupt-masked blocking-form acquisition. Mask
  /// admission, the complete body, the ownership-release edge and exact token
  /// restoration form one scoped interval even when the body throws. Failed
  /// admission restores through the underlying interrupt acquisition and the
  /// body does not run.
  @_semantics("tarwin.context.any")
  public borrowing func withLockInterrupts<R: ~Copyable>(
    node: Int,
    mask: () -> UInt64,
    pause: () -> Void = {},
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> KernelMcsScopedLockResult<R> {
    switch lockInterrupts(node: node, mask: mask, pause: pause, restore: restore) {
    case .acquired(let interruptTicket):
      defer {
        guard unlockInterrupts(interruptTicket, pause: pause, restore: restore) == .released
        else {
          preconditionFailure("scoped MCS interrupt ticket changed ownership inside its critical section")
        }
      }
      return .completed(try body())
    case .contextBusy:
      return .contextBusy
    case .invalid:
      return .invalid
    }
  }

  /// Run `body` inside one successful interrupt-masked nonblocking
  /// acquisition. A successful scope keeps the tail claim, body, ownership
  /// release and exact token restoration inside one architecture-masked
  /// interval; contention, overlapping node use and invalid input restore
  /// before returning and run no body.
  @_semantics("tarwin.context.any")
  public borrowing func withTryLockInterrupts<R: ~Copyable>(
    node: Int,
    mask: () -> UInt64,
    pause: () -> Void = {},
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> KernelMcsScopedTryLockResult<R> {
    switch tryLockInterrupts(node: node, pause: pause, mask: mask, restore: restore) {
    case .acquired(let interruptTicket):
      defer {
        guard unlockInterrupts(interruptTicket, pause: pause, restore: restore) == .released
        else {
          preconditionFailure("scoped MCS interrupt ticket changed ownership inside its critical section")
        }
      }
      return .completed(try body())
    case .contended:
      return .contended
    case .contextBusy:
      return .contextBusy
    case .invalid:
      return .invalid
    }
  }

  /// Diagnostic tail word for tests and machine debugging. It is one atomic
  /// load, not synchronized with any node link, so callers must not use it as
  /// an admission predicate. Zero means the tail looked empty; nonzero is one
  /// plus a node index.
  @_semantics("tarwin.context.any")
  var diagnosticTail: UInt64 {
    tail.load(ordering: .relaxed)
  }

  /// Diagnostic successor link for one node, used by tests to prove exact
  /// queue formation before release. It is instantaneous evidence only.
  @_semantics("tarwin.context.any")
  borrowing func diagnosticNext(node: Int) -> UInt64? {
    guard valid(node) else { return nil }
    return nodes[node].next.load(ordering: .relaxed)
  }
}
