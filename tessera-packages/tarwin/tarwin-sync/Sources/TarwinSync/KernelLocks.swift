import Synchronization

/// Normative diagnostic identifiers emitted by synchronization debug checks.
public enum TarwinSyncDiagnostic {
  // StaticString keeps the identifier in read-only image data: kernel text
  // must not allocate a Swift String merely to describe a debug panic.
  public static let lockOrderCycle: StaticString = "TARWIN-P0004"
}

/// A spinlock for short non-sleeping critical sections. The interrupt-masking
/// entry is explicit: the caller supplies the privileged mask operation and the
/// token consumed by its matching restore operation.
///
/// A waiter only reads the flag until it sees the lock free, and writes it
/// once, to take it. Waiting CPUs therefore keep the line shared instead of
/// pulling it exclusive on every turn of the loop, so the holder's release
/// and the cost of a handover do not grow with the number of CPUs spinning.
///
/// A lock made with a class takes part in the debug image's lock-order
/// validation (`LockOrderDebug`); in any other image the class is dropped
/// and the lock is the flag alone.
public struct KernelSpinLock: ~Copyable, Sendable {
  private let locked = Atomic<Bool>(false)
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

  @_semantics("tarwin.context.any")
  public borrowing func lock() {
    #if TARWIN_LOCK_ORDER
      LockOrderDebug.acquire(lockClass)
    #endif
    while true {
      if locked.compareExchange(expected: false, desired: true, ordering: .acquiring).exchanged {
        return
      }
      while locked.load(ordering: .relaxed) {}
    }
  }

  @_semantics("tarwin.context.any")
  public borrowing func tryLock() -> Bool {
    guard locked.compareExchange(expected: false, desired: true, ordering: .acquiring).exchanged
    else { return false }
    #if TARWIN_LOCK_ORDER
      LockOrderDebug.hold(lockClass)
    #endif
    return true
  }

  @_semantics("tarwin.context.any")
  public borrowing func unlock() {
    locked.store(false, ordering: .releasing)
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
