/// A non-sleeping test-and-set spin lock for sections legal in any kernel
/// context. The caller supplies the interrupt/scheduler discipline; this type
/// only provides atomic mutual exclusion and never allocates or blocks.
public struct RawSpinLock: ~Copyable, Sendable {
  private let locked = KernelAtomicUInt32(0)
  public init() {}

  public borrowing func tryLock() -> Bool {
    locked.compareExchangeAcquire(expected: 0, desired: 1).exchanged
  }

  public borrowing func lock(pause: () -> Void) {
    while !tryLock() { pause() }
  }

  public borrowing func unlock() {
    let old = locked.exchangeRelease(0)
    precondition(old == 1, "RawSpinLock unlocked by a non-owner")
  }

  public borrowing func withCritical<R: ~Copyable>(pause: () -> Void, _ body: () -> R) -> R {
    lock(pause: pause)
    defer { unlock() }
    return body()
  }
}

/// A FIFO ticket spin lock. Ticket wrap is deliberate: equality, not numeric
/// order, is the ownership test, and unlocked slots cannot be claimed twice.
public struct TicketSpinLock: ~Copyable, Sendable {
  private let next = KernelAtomicUInt32(0)
  private let owner = KernelAtomicUInt32(0)
  public init() {}

  public borrowing func tryLock() -> Bool {
    let current = owner.loadAcquire()
    return next.compareExchangeAcquire(expected: current, desired: current &+ 1).exchanged
  }

  public borrowing func lock(pause: () -> Void) {
    let ticket = next.wrappingAddAcquire(1).oldValue
    while owner.loadAcquire() != ticket { pause() }
  }

  public borrowing func unlock() {
    _ = owner.wrappingAddRelease(1)
  }

  public borrowing func withCritical<R: ~Copyable>(pause: () -> Void, _ body: () -> R) -> R {
    lock(pause: pause)
    defer { unlock() }
    return body()
  }
}
