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
public struct KernelSpinLock: ~Copyable, Sendable {
  private let locked = Atomic<Bool>(false)

  @_semantics("tarwin.context.any")
  public init() {}

  @_semantics("tarwin.context.any")
  public borrowing func lock() {
    while true {
      if locked.compareExchange(expected: false, desired: true, ordering: .acquiring).exchanged {
        return
      }
      while locked.load(ordering: .relaxed) {}
    }
  }

  @_semantics("tarwin.context.any")
  public borrowing func tryLock() -> Bool {
    locked.compareExchange(expected: false, desired: true, ordering: .acquiring).exchanged
  }

  @_semantics("tarwin.context.any")
  public borrowing func unlock() {
    locked.store(false, ordering: .releasing)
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
