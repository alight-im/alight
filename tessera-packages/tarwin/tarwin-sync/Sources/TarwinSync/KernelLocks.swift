import Synchronization

/// Normative diagnostic identifiers emitted by synchronization debug checks.
public enum TarwinSyncDiagnostic {
  // StaticString keeps the identifier in read-only image data: kernel text
  // must not allocate a Swift String merely to describe a debug panic.
  public static let lockOrderCycle: StaticString = "TARWIN-P0004"
}

/// The FIFO ticket mechanism beneath the package's spin gates. It carries no
/// lock-order class of its own: every user records the class appropriate to
/// that gate before waiting, then uses these exact ticket operations.
struct TicketSpin: ~Copyable, Sendable {
  private let nextTicket = Atomic<UInt64>(0)
  private let ownerTicket = Atomic<UInt64>(0)

  @_semantics("tarwin.context.any")
  init() {}

  // A relaxed claim is sufficient: the ticket order is created by the atomic
  // compare-exchange itself, while the acquire edge for entering the critical
  // section is the later owner-ticket load. Wrapping is exact because ticket
  // and owner use the same modular number space.
  @_semantics("tarwin.context.any")
  private borrowing func claimTicket(pause: () -> Void = {}) -> UInt64 {
    while true {
      let ticket = nextTicket.load(ordering: .relaxed)
      if nextTicket.compareExchange(
        expected: ticket, desired: ticket &+ 1, ordering: .relaxed
      ).exchanged {
        return ticket
      }
      // Losing the admission compare-exchange is contention even though this
      // caller does not yet own a ticket. The pause cannot change FIFO order:
      // ticket order still comes solely from the successful compare-exchange.
      pause()
    }
  }

  // Internal so tests can deterministically prove that waiters have claimed
  // their tickets before measuring the observable handoff order. Both loads
  // are only diagnostic evidence; they do not form a synchronized pair.
  @_semantics("tarwin.context.any")
  var ticketSnapshot: (owner: UInt64, next: UInt64) {
    (ownerTicket.load(ordering: .relaxed), nextTicket.load(ordering: .relaxed))
  }

  @_semantics("tarwin.context.any")
  borrowing func lock() {
    lock(pause: {})
  }

  /// FIFO acquisition with the caller's architecture relaxation hint in
  /// contended waiting. `pause` runs after a lost ticket-admission
  /// compare-exchange or after this caller owns a ticket and observes that an
  /// earlier ticket owns the lock. Admission itself is pause-free when the
  /// first admission compare-exchange succeeds; that success says nothing
  /// about whether an earlier owner already holds the lock. The hint must be
  /// bounded, non-sleeping and must not release interrupts or enter another
  /// synchronization primitive.
  @_semantics("tarwin.context.any")
  borrowing func lock(pause: () -> Void) {
    let ticket = claimTicket(pause: pause)
    while ownerTicket.load(ordering: .acquiring) != ticket { pause() }
  }

  /// Try-locking is valid only when the ticket queue is empty. Claiming the
  /// next ticket and finding an earlier owner cannot be undone without
  /// breaking FIFO order, so this instead compare-exchanges `nextTicket` from
  /// exactly the owner ticket. If a concurrent waiter claims first the
  /// compare-exchange fails; if this claim succeeds there was no earlier
  /// outstanding ticket whose release could pass it.
  @_semantics("tarwin.context.any")
  borrowing func tryLock() -> Bool {
    let owner = ownerTicket.load(ordering: .acquiring)
    return nextTicket.compareExchange(
      expected: owner, desired: owner &+ 1, ordering: .acquiring
    ).exchanged
  }

  @_semantics("tarwin.context.any")
  borrowing func unlock() {
    // Only the owner stores this word, so a load/store pair is exact; there
    // is no competing owner-ticket writer to require a compare-exchange.
    let owner = ownerTicket.load(ordering: .relaxed)
    ownerTicket.store(owner &+ 1, ordering: .releasing)
  }
}

/// Result of a scoped nonblocking ticket-spinlock critical section.
/// `.completed` means the empty queue was claimed atomically, the body ran
/// exactly once and exactly that ownership was released before the result
/// returned, including when the body threw. `.contended` means the queue was
/// not empty at the admission edge; no ticket was consumed and the body did
/// not run.
public enum KernelSpinScopedTryLockResult<R: ~Copyable>: ~Copyable {
  case completed(R)
  case contended
}

/// A spinlock for short non-sleeping critical sections. The interrupt-masking
/// entry is explicit: the caller supplies the privileged mask operation and the
/// token consumed by its matching restore operation.
///
/// Acquisition is FIFO. Each caller claims the next ticket once, then only
/// reads the owner ticket until its turn arrives. Waiting CPUs therefore keep
/// the owner line shared instead of pulling it exclusive on every turn of the
/// loop, while a stream of contenders cannot starve a waiter behind later
/// arrivals. Ticket numbers wrap exactly; duplicate live tickets would require
/// 2^64 simultaneous waiters, far beyond Tarwin's machine limit.
///
/// A lock made with a class takes part in the debug image's lock-order
/// validation (`LockOrderDebug`); in any other image the class is dropped
/// and the lock is the ticket words alone.
public struct KernelSpinLock: ~Copyable, Sendable {
  private let tickets = TicketSpin()
  #if TARWIN_LOCK_ORDER
    private let lockClass: UInt16
  #endif

  @_semantics("tarwin.context.any")
  public init() {
    #if TARWIN_LOCK_ORDER
      lockClass = 0
    #endif
  }

  @_semantics("tarwin.context.any")
  public init(class lockClass: LockClass) {
    #if TARWIN_LOCK_ORDER
      self.lockClass = lockClass.raw
    #endif
  }

  // Internal so tests can deterministically prove that waiters have claimed
  // their tickets before measuring the observable handoff order. Both loads
  // are only diagnostic evidence; they do not form a synchronized pair.
  @_semantics("tarwin.context.any")
  var ticketSnapshot: (owner: UInt64, next: UInt64) { tickets.ticketSnapshot }

  @_semantics("tarwin.context.any")
  public borrowing func lock() {
    #if TARWIN_LOCK_ORDER
      LockOrderDebug.acquire(lockClass)
    #endif
    tickets.lock()
  }

  /// FIFO acquisition with the caller's architecture relaxation hint in
  /// contended waiting. Admission itself is pause-free when the first ticket
  /// admission compare-exchange succeeds, and the hint never changes FIFO
  /// order: admission order still comes only from the successful
  /// compare-exchange, while the hint shapes both a lost admission retry and
  /// waiting for earlier tickets. Use the architecture's bounded spin hint
  /// (`pause`, `yield` or the exact machine no-op where none exists).
  @_semantics("tarwin.context.any")
  public borrowing func lock(pause: () -> Void) {
    #if TARWIN_LOCK_ORDER
      LockOrderDebug.acquire(lockClass, pause: pause)
    #endif
    tickets.lock(pause: pause)
  }

  /// Try-locking is valid only when the ticket queue is empty; the shared
  /// ticket mechanism refuses rather than consuming a ticket behind a waiter.
  /// The ticket admission itself has no retry; in a lock-order debug image
  /// `pause` shapes only contention inside validation's first-edge gate after
  /// a successful try.
  @_semantics("tarwin.context.any")
  public borrowing func tryLock(pause: () -> Void = {}) -> Bool {
    guard tickets.tryLock() else { return false }
    #if TARWIN_LOCK_ORDER
      LockOrderDebug.hold(lockClass, pause: pause)
    #endif
    return true
  }

  @_semantics("tarwin.context.any")
  public borrowing func unlock() {
    tickets.unlock()
    #if TARWIN_LOCK_ORDER
      LockOrderDebug.release(lockClass)
    #endif
  }

  @_semantics("tarwin.context.any")
  public borrowing func lockInterrupts(mask: () -> UInt64) -> SpinInterruptTicket {
    lockInterrupts(mask: mask, pause: {})
  }

  /// Interrupt-masking FIFO acquisition with the architecture relaxation
  /// hint inside the masked contention loops. The mask is taken before the
  /// ticket claim, so a same-CPU interrupt cannot enter between mask and
  /// claim; the pause runs with interrupts masked and therefore must be
  /// exactly the architecture's non-sleeping hint, never a yield that
  /// re-enables them.
  @_semantics("tarwin.context.any")
  public borrowing func lockInterrupts(
    mask: () -> UInt64, pause: () -> Void
  ) -> SpinInterruptTicket {
    let token = mask()
    lock(pause: pause)
    return SpinInterruptTicket(token: token)
  }

  /// Interrupt-safe nonblocking acquisition. Success returns the exact mask
  /// token that must accompany `unlockInterrupts`. Contention restores that
  /// token before returning nil, consumes no ticket and cannot overtake a
  /// queued waiter. `pause` has the same debug-validation-only meaning as in
  /// `tryLock` and runs inside the exact mask lifetime.
  @_semantics("tarwin.context.any")
  public borrowing func tryLockInterrupts(
    pause: () -> Void = {},
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> SpinInterruptTicket? {
    let token = mask()
    guard tryLock(pause: pause) else {
      restore(token)
      return nil
    }
    return SpinInterruptTicket(token: token)
  }

  @_semantics("tarwin.context.any")
  public borrowing func unlockInterrupts(_ ticket: SpinInterruptTicket, restore: (UInt64) -> Void) {
    unlock()
    restore(ticket.token)
  }

  @_semantics("tarwin.context.any")
  public borrowing func withLock<R: ~Copyable>(_ body: () throws -> R) rethrows -> R {
    lock()
    defer { unlock() }
    return try body()
  }

  /// Scoped FIFO acquisition using the caller's architecture relaxation
  /// hint for any waiting it performs.
  @_semantics("tarwin.context.any")
  public borrowing func withLock<R: ~Copyable>(
    pause: () -> Void, _ body: () throws -> R
  ) rethrows -> R {
    lock(pause: pause)
    defer { unlock() }
    return try body()
  }

  /// Run `body` inside one successful nonblocking acquisition and release
  /// exactly that ownership even when the body throws. Contention consumes no
  /// ticket and runs no body. The ticket never escapes the scope, so caller
  /// code cannot retain it or forget the release edge; as with `withLock`,
  /// the critical-section contract requires that the body not release or
  /// transfer the ownership itself.
  @_semantics("tarwin.context.any")
  public borrowing func withTryLock<R: ~Copyable>(
    pause: () -> Void = {}, _ body: () throws -> R
  ) rethrows -> KernelSpinScopedTryLockResult<R> {
    guard tryLock(pause: pause) else { return .contended }
    defer { unlock() }
    return .completed(try body())
  }

  /// Run `body` inside one successful interrupt-masked nonblocking
  /// acquisition. Contention restores the exact architecture token inside
  /// the admission operation and runs no body. Success keeps the ticket
  /// claim, complete body, ownership release and exact token restoration in
  /// one scoped interval even when the body throws.
  @_semantics("tarwin.context.any")
  public borrowing func withTryLockInterrupts<R: ~Copyable>(
    pause: () -> Void = {},
    mask: () -> UInt64, restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> KernelSpinScopedTryLockResult<R> {
    guard let ticket = tryLockInterrupts(pause: pause, mask: mask, restore: restore) else {
      return .contended
    }
    defer { unlockInterrupts(ticket, restore: restore) }
    return .completed(try body())
  }

  /// Scoped interrupt-safe acquisition. The body, release edge and exact
  /// token restoration remain inside the architecture-masked section.
  @_semantics("tarwin.context.any")
  public borrowing func withLockInterrupts<R: ~Copyable>(
    mask: () -> UInt64, restore: (UInt64) -> Void, _ body: () throws -> R
  ) rethrows -> R {
    let ticket = lockInterrupts(mask: mask)
    defer { unlockInterrupts(ticket, restore: restore) }
    return try body()
  }

  /// Scoped interrupt-safe acquisition with the architecture relaxation
  /// hint in the masked FIFO waiting loop.
  @_semantics("tarwin.context.any")
  public borrowing func withLockInterrupts<R: ~Copyable>(
    mask: () -> UInt64, pause: () -> Void, restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> R {
    let ticket = lockInterrupts(mask: mask, pause: pause)
    defer { unlockInterrupts(ticket, restore: restore) }
    return try body()
  }
}

public struct SpinInterruptTicket: Equatable, Sendable {
  public let token: UInt64
}
