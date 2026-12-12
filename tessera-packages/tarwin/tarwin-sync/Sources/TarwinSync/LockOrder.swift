import Synchronization

/// One cell of the lock-class order matrix. Nonzero once "outer may be held
/// while nested is taken" has been validated and recorded.
public struct LockOrderEdge: ~Copyable {
  fileprivate let known = Atomic<UInt8>(0)
  @_semantics("tarwin.context.any")
  public init() {}
}

public enum LockOrderEntry: Equatable, Sendable {
  case entered
  /// Taking `acquiring` while `held` is the innermost held class would close a
  /// cycle: an earlier acquisition order already put `acquiring` before
  /// `held`. Nothing was recorded. Both values feed the panic record.
  case cycle(held: Int, acquiring: Int)
  /// The context already holds as many classes as its stack was sized for.
  case depthExceeded
  /// Context or class outside the configured range.
  case invalid
}

/// Debug lock-order validation (Tarwin §15.1). Edges are outer lock class ->
/// nested lock class. Validation is atomic with use of the acquisition: a
/// cycle is not recorded and the caller panics before entering the critical
/// section. Releasing through
/// `leave` may remove a class from wherever it is held because release order
/// cannot itself deadlock; `exit` remains the strict innermost-release form
/// for compositions that want that discipline. Taking a class that the
/// context already holds is self-deadlock evidence and is refused like any
/// other cycle. Successful try-lock `hold` entries record the same nesting
/// edges, because every held class constrains later blocking acquisitions.
///
/// A context is whatever can hold locks on its own: a thread, or a CPU's
/// interrupt level. The code running in a context enters and exits for it, so
/// its held stack needs no lock. The one exception is a sleeping lock's
/// ungranted acquisition: the lock's queue gate proves the waiter was not
/// handed ownership and cannot be running, and cancellation removes that
/// entry before the waiter can be made runnable again.
///
/// An acquisition whose order is already recorded reads one matrix cell and
/// writes the context's private stack; it takes no lock and its cost does not
/// depend on how many classes, contexts or unrelated recorded edges exist.
/// Only the first time a pair of classes nests does the validator take its
/// gate and search the graph, and there are at most `classCount * classCount`
/// such first times in the life of an image. Entry points accept a bounded
/// non-sleeping relaxation hint for that gate alone; the warm recorded-edge
/// path takes no gate and never invokes it. Interrupt entry points mask only
/// that cold insertion gate, so validation shared by a thread and an interrupt
/// level on one CPU cannot spin behind its interrupted victim.
public struct LockOrderValidator: ~Copyable, @unchecked Sendable {
  private let gate = KernelSpinLock()
  private let edges: PinnedSlab<LockOrderEdge>
  // First half: breadth-first queue. Second half: visited marks. Gate-held.
  private let search: PinnedSlab<UInt16>
  private let depths: PinnedSlab<UInt16>
  private let stacks: PinnedSlab<UInt16>
  public let classCount: Int
  public let contextCount: Int
  public let depthLimit: Int

  /// All storage is the caller's and must outlive the validator. `edges`
  /// holds `classCount * classCount` freshly initialized cells, `search`
  /// `2 * classCount` words, `depths` one word per context and `stacks`
  /// `depthLimit` words per context.
  // Invariant: The caller's promise, taken once (see the type's comment):
  // the storage is initialized, pinned and reached only through this value
  // for as long as it exists.
  @_semantics("tarwin.context.any")
  public init?(
    edges: UnsafeMutableBufferPointer<LockOrderEdge>,
    search: UnsafeMutableBufferPointer<UInt16>,
    depths: UnsafeMutableBufferPointer<UInt16>,
    stacks: UnsafeMutableBufferPointer<UInt16>,
    classCount: Int,
    contextCount: Int,
    depthLimit: Int
  ) {
    let words = Int(UInt16.max)
    guard (1...words).contains(classCount), contextCount >= 1,
      (1...words).contains(depthLimit),
      let edges = unsafe PinnedSlab(edges), let search = unsafe PinnedSlab(search),
      let depths = unsafe PinnedSlab(depths), let stacks = unsafe PinnedSlab(stacks),
      edges.count == classCount * classCount,
      search.count == 2 * classCount,
      depths.count == contextCount,
      contextCount <= Int.max / depthLimit,
      stacks.count == contextCount * depthLimit
    else { return nil }
    for i in depths.indices { depths[i] = 0 }
    self.edges = edges
    self.search = search
    self.depths = depths
    self.stacks = stacks
    self.classCount = classCount
    self.contextCount = contextCount
    self.depthLimit = depthLimit
  }

  @_semantics("tarwin.context.any")
  private func known(_ outer: Int, _ nested: Int) -> Bool {
    edges[outer &* classCount &+ nested].known.load(ordering: .acquiring) != 0
  }

  // Gate held. Breadth-first over recorded edges; the queue and marks are the
  // caller's storage, so validation never allocates inside a lock path.
  @_semantics("tarwin.context.any")
  private func reaches(_ from: Int, _ to: Int) -> Bool {
    if from == to { return true }
    for i in classCount..<(2 &* classCount) { search[i] = 0 }
    var head = 0
    var tail = 1
    search[0] = UInt16(truncatingIfNeeded: from)
    search[classCount &+ from] = 1
    while head < tail {
      let current = Int(search[head])
      head &+= 1
      let row = current &* classCount
      for next in 0..<classCount
      where edges[row &+ next].known.load(ordering: .relaxed) != 0
        && search[classCount &+ next] == 0
      {
        if next == to { return true }
        search[classCount &+ next] = 1
        search[tail] = UInt16(truncatingIfNeeded: next)
        tail &+= 1
      }
    }
    return false
  }

  /// Enter one class in `context`. `pause` shapes only lost retries of the
  /// short gate that serializes a first class-pair graph insertion; the warm
  /// recorded-edge path takes no gate and never invokes it, and the hint does
  /// not represent lock waiting or alter validation order.
  @_semantics("tarwin.context.any")
  public borrowing func enter(
    context: Int, class lockClass: Int, pause: () -> Void = {}
  ) -> LockOrderEntry {
    guard context >= 0, context < contextCount, lockClass >= 0, lockClass < classCount else {
      return .invalid
    }
    let depth = Int(depths[context])
    guard depth < depthLimit else { return .depthExceeded }
    let base = context &* depthLimit
    if depth != 0 {
      let outer = Int(stacks[base &+ depth &- 1])
      if !known(outer, lockClass) {
        gate.lock(pause: pause)
        // Another context may have recorded the same edge meanwhile; the
        // search then finds no path back and the store is idempotent.
        if reaches(lockClass, outer) {
          gate.unlock()
          return .cycle(held: outer, acquiring: lockClass)
        }
        edges[outer &* classCount &+ lockClass].known.store(1, ordering: .releasing)
        gate.unlock()
      }
    }
    stacks[base &+ depth] = UInt16(truncatingIfNeeded: lockClass)
    depths[context] = UInt16(truncatingIfNeeded: depth &+ 1)
    return .entered
  }

  /// Interrupt-safe form of `enter`. Validation semantics, exact cycle
  /// evidence and the private held-stack mutation are unchanged. The caller's
  /// architecture mask is taken only when a class pair is not yet recorded
  /// and the first-edge insertion gate is therefore needed; the warm
  /// recorded-edge path still takes neither the gate nor the mask. The exact
  /// token is restored after every gate release, including a cycle refusal.
  ///
  /// Masking begins before ticket admission, and gate contention invokes the
  /// bounded non-sleeping hint inside that mask. Without that ordering a thread
  /// interrupted inside first-edge insertion could leave its interrupt spinning
  /// on the gate the interrupted victim already holds, the same-CPU deadlock
  /// shape closed by the other gate-protected synchronization primitives.
  @_semantics("tarwin.context.any")
  public borrowing func enterInterrupts(
    context: Int, class lockClass: Int, pause: () -> Void = {},
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> LockOrderEntry {
    guard context >= 0, context < contextCount, lockClass >= 0, lockClass < classCount else {
      return .invalid
    }
    let depth = Int(depths[context])
    guard depth < depthLimit else { return .depthExceeded }
    let base = context &* depthLimit
    if depth != 0 {
      let outer = Int(stacks[base &+ depth &- 1])
      if !known(outer, lockClass) {
        let ticket = gate.lockInterrupts(mask: mask, pause: pause)
        // Another context may have recorded the same edge meanwhile; the
        // search then finds no path back and the store is idempotent.
        if reaches(lockClass, outer) {
          gate.unlockInterrupts(ticket, restore: restore)
          return .cycle(held: outer, acquiring: lockClass)
        }
        edges[outer &* classCount &+ lockClass].known.store(1, ordering: .releasing)
        gate.unlockInterrupts(ticket, restore: restore)
      }
    }
    stacks[base &+ depth] = UInt16(truncatingIfNeeded: lockClass)
    depths[context] = UInt16(truncatingIfNeeded: depth &+ 1)
    return .entered
  }

  /// False when `lockClass` is not the context's innermost held class.
  @_semantics("tarwin.context.any")
  public borrowing func exit(context: Int, class lockClass: Int) -> Bool {
    guard context >= 0, context < contextCount, lockClass >= 0, lockClass < classCount else {
      return false
    }
    let depth = Int(depths[context])
    guard depth != 0, Int(stacks[context &* depthLimit &+ depth &- 1]) == lockClass else {
      return false
    }
    depths[context] = UInt16(truncatingIfNeeded: depth &- 1)
    return true
  }

  /// The context holds `lockClass` without having waited for it (a try-lock
  /// that succeeded). Success is still real nesting order: it is validated
  /// and recorded exactly like `enter`, because every held class constrains
  /// later blocking acquisitions even though the successful try itself did
  /// not wait. The caller performs this after the atomic try succeeds and
  /// before entering the critical section, so a violation cannot already be
  /// a deadlock.
  @_semantics("tarwin.context.any")
  public borrowing func hold(
    context: Int, class lockClass: Int, pause: () -> Void = {}
  ) -> LockOrderEntry {
    enter(context: context, class: lockClass, pause: pause)
  }

  /// Interrupt-safe form of `hold`. Successful ownership still participates
  /// in validation exactly once; masking is confined to a cold first-edge
  /// insertion gate just as in `enterInterrupts`.
  @_semantics("tarwin.context.any")
  public borrowing func holdInterrupts(
    context: Int, class lockClass: Int, pause: () -> Void = {},
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> LockOrderEntry {
    enterInterrupts(
      context: context, class: lockClass, pause: pause, mask: mask, restore: restore)
  }

  /// Hold a class inside another instance of the same class when the
  /// composition proves instance order outside the class matrix. This is
  /// module-internal because it intentionally records no edge; public lock
  /// try acquisition must use `hold` so successful ownership participates in
  /// order validation. False when the context or class is out of range or the
  /// stack is full.
  @_semantics("tarwin.context.any")
  borrowing func holdUnordered(context: Int, class lockClass: Int) -> Bool {
    guard context >= 0, context < contextCount, lockClass >= 0, lockClass < classCount else {
      return false
    }
    let depth = Int(depths[context])
    guard depth < depthLimit else { return false }
    stacks[context &* depthLimit &+ depth] = UInt16(truncatingIfNeeded: lockClass)
    depths[context] = UInt16(truncatingIfNeeded: depth &+ 1)
    return true
  }

  /// Release `lockClass` wherever it is in the context's held classes (the
  /// innermost one of that class): locks may be released in any order
  /// without risk of deadlock. False when the context does not hold it.
  @_semantics("tarwin.context.any")
  public borrowing func leave(context: Int, class lockClass: Int) -> Bool {
    guard context >= 0, context < contextCount, lockClass >= 0, lockClass < classCount else {
      return false
    }
    let depth = Int(depths[context])
    let base = context &* depthLimit
    var at = depth &- 1
    while at >= 0, Int(stacks[base &+ at]) != lockClass { at &-= 1 }
    guard at >= 0 else { return false }
    while at < depth &- 1 {
      stacks[base &+ at] = stacks[base &+ at &+ 1]
      at &+= 1
    }
    depths[context] = UInt16(truncatingIfNeeded: depth &- 1)
    return true
  }

  /// Number of classes the context holds. Called from that context.
  @_semantics("tarwin.context.any")
  public borrowing func heldDepth(context: Int) -> Int? {
    guard context >= 0, context < contextCount else { return nil }
    return Int(depths[context])
  }

  /// Whether `nested` has been taken directly inside `outer` by any context.
  @_semantics("tarwin.context.any")
  public borrowing func hasEdge(outer: Int, nested: Int) -> Bool {
    guard outer >= 0, outer < classCount, nested >= 0, nested < classCount else { return false }
    return known(outer, nested)
  }

  /// Debug-image acquisition entry. Lock-order violation is a kernel bug, so
  /// the image panics rather than entering a cycle-forming critical section.
  /// `report` receives the held and acquiring classes of a cycle so the
  /// composition can write the `TARWIN-P0004` panic record before the trap.
  @_semantics("tarwin.context.any")
  public borrowing func enterOrPanic(
    context: Int, class lockClass: Int, pause: () -> Void = {},
    report: (_ held: Int, _ acquiring: Int) -> Void = { _, _ in }
  ) {
    switch enter(context: context, class: lockClass, pause: pause) {
    case .entered: return
    case .cycle(let held, let acquiring): report(held, acquiring)
    case .depthExceeded, .invalid: break
    }
    // Interpolating the diagnostic here would instantiate the allocating
    // String runtime in a no-allocation kernel image. The panic report can
    // recover the trap site; the normative identifier is
    // `TarwinSyncDiagnostic.lockOrderCycle`.
    preconditionFailure()
  }

  /// Interrupt-safe debug-image acquisition entry. The report and trap keep
  /// their positions after the exact mask token has been restored, so a
  /// fatal cycle report never runs with interrupts masked by validation.
  @_semantics("tarwin.context.any")
  public borrowing func enterOrPanicInterrupts(
    context: Int, class lockClass: Int, pause: () -> Void = {},
    mask: () -> UInt64, restore: (UInt64) -> Void,
    report: (_ held: Int, _ acquiring: Int) -> Void = { _, _ in }
  ) {
    switch enterInterrupts(
      context: context, class: lockClass, pause: pause, mask: mask, restore: restore)
    {
    case .entered: return
    case .cycle(let held, let acquiring): report(held, acquiring)
    case .depthExceeded, .invalid: break
    }
    preconditionFailure()
  }
}
