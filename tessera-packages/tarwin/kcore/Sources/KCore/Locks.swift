/// A non-sleeping test-and-set spin lock for sections legal in any kernel
/// context. The caller supplies the interrupt/scheduler discipline; this type
/// only provides atomic mutual exclusion and never allocates or blocks.
public struct RawSpinLock: ~Copyable, Sendable {
  private let locked = KernelAtomicUInt32(0)
  @_semantics("tarwin.context.any")
  public init() {}

  @_semantics("tarwin.context.any")
  public borrowing func tryLock() -> Bool {
    locked.compareExchangeAcquire(expected: 0, desired: 1).exchanged
  }

  @_semantics("tarwin.context.any")
  public borrowing func lock(pause: () -> Void) {
    while !tryLock() { pause() }
  }

  @_semantics("tarwin.context.any")
  public borrowing func unlock() {
    let old = locked.exchangeRelease(0)
    precondition(old == 1, "RawSpinLock unlocked by a non-owner")
  }

  @_semantics("tarwin.context.any")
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
  @_semantics("tarwin.context.any")
  public init() {}

  @_semantics("tarwin.context.any")
  public borrowing func tryLock() -> Bool {
    let current = owner.loadAcquire()
    return next.compareExchangeAcquire(expected: current, desired: current &+ 1).exchanged
  }

  @_semantics("tarwin.context.any")
  public borrowing func lock(pause: () -> Void) {
    let ticket = next.wrappingAddAcquire(1).oldValue
    while owner.loadAcquire() != ticket { pause() }
  }

  /// Acquire the FIFO ticket while spinning with interrupts already masked,
  /// using the architecture object's machine relaxation hint. This form keeps
  /// the borrowed architecture value out of a closure so noncopyable masks
  /// retain exact ownership while the wait remains the same atomic ticket
  /// discipline as `lock(pause:)`.
  @_semantics("tarwin.context.any")
  public borrowing func lockWhileInterruptsMasked<Mask: KernelInterruptMask>(
    mask: borrowing Mask
  ) {
    let ticket = next.wrappingAddAcquire(1).oldValue
    while owner.loadAcquire() != ticket { mask.pauseWhileInterruptsMasked() }
  }

  @_semantics("tarwin.context.any")
  public borrowing func unlock() {
    _ = owner.wrappingAddRelease(1)
  }

  @_semantics("tarwin.context.any")
  public borrowing func withCritical<R: ~Copyable>(pause: () -> Void, _ body: () -> R) -> R {
    lock(pause: pause)
    defer { unlock() }
    return body()
  }
}
