import Synchronization

/// A non-sleeping test-and-set spin lock for sections legal in any kernel
/// context. The caller supplies the interrupt/scheduler discipline; this type
/// only provides atomic mutual exclusion and never allocates or blocks.
public struct RawSpinLock: ~Copyable, Sendable {
  private let locked = Atomic<UInt32>(0)
  public init() {}

  public borrowing func tryLock() -> Bool {
    locked.compareExchange(expected: 0, desired: 1, ordering: .acquiring).exchanged
  }

  public borrowing func lock(pause: () -> Void) {
    while !tryLock() { pause() }
  }

  public borrowing func unlock() {
    let old = locked.exchange(0, ordering: .releasing)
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
  private let next = Atomic<UInt32>(0)
  private let owner = Atomic<UInt32>(0)
  public init() {}

  public borrowing func tryLock() -> Bool {
    let current = owner.load(ordering: .acquiring)
    return next.compareExchange(
      expected: current, desired: current &+ 1, ordering: .acquiring
    ).exchanged
  }

  public borrowing func lock(pause: () -> Void) {
    let ticket = next.wrappingAdd(1, ordering: .acquiring).oldValue
    while owner.load(ordering: .acquiring) != ticket { pause() }
  }

  public borrowing func unlock() {
    owner.wrappingAdd(1, ordering: .releasing)
  }

  public borrowing func withCritical<R: ~Copyable>(pause: () -> Void, _ body: () -> R) -> R {
    lock(pause: pause)
    defer { unlock() }
    return body()
  }
}
