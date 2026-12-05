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
  private borrowing func claimTicket() -> UInt64 {
    while true {
      let ticket = nextTicket.load(ordering: .relaxed)
      if nextTicket.compareExchange(
        expected: ticket, desired: ticket &+ 1, ordering: .relaxed
      ).exchanged {
        return ticket
      }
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
    let ticket = claimTicket()
    while ownerTicket.load(ordering: .acquiring) != ticket {}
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

  /// Try-locking is valid only when the ticket queue is empty; the shared
  /// ticket mechanism refuses rather than consuming a ticket behind a waiter.
  @_semantics("tarwin.context.any")
  public borrowing func tryLock() -> Bool {
    guard tickets.tryLock() else { return false }
    #if TARWIN_LOCK_ORDER
      LockOrderDebug.hold(lockClass)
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
    let token = mask()
    lock()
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
}

public struct SpinInterruptTicket: Equatable, Sendable {
  public let token: UInt64
}
