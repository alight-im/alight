/// Architecture-supplied interrupt masking for spin-lock variants. The token
/// is the architecture's complete prior mask state, never a boolean invented
/// by the lock. Implementations must therefore support nesting: masking an
/// already masked CPU returns the already-masked state, and restoring that
/// token leaves interrupts masked until the outermost token is restored.
///
/// The architecture object is normally zero-sized and reads/writes the current
/// CPU's privileged mask registers. Keeping it
/// explicit prevents kcore from
/// hard-coding one ISA while still making the ordering contract visible in
/// generic code.
public protocol KernelInterruptMask {
  associatedtype Token

  /// Mask ordinary maskable interrupts on the current CPU and return the
  /// previous architectural mask state. This operation never sleeps.
  @_semantics("tarwin.context.any")
  borrowing func maskInterrupts() -> Token

  /// Restore a token returned by `maskInterrupts` on this same CPU. Passing
  /// any other value is a caller bug because it can drop an outer nested mask.
  @_semantics("tarwin.context.any")
  borrowing func restoreInterrupts(_ token: Token)

  /// Relax the processor briefly while spinning with interrupts masked. The
  /// implementation is the architecture's pause/yield hint and must never
  /// sleep, re-enable interrupts or inspect mutable scheduler state. The
  /// default empty implementation is architecturally correct but provides no
  /// pipeline-contention relief; ports should override it with the machine hint.
  @_semantics("tarwin.context.any")
  borrowing func pauseWhileInterruptsMasked()
}

extension KernelInterruptMask {
  @_semantics("tarwin.context.any")
  public borrowing func pauseWhileInterruptsMasked() {}
}

/// A test-and-set spin lock whose critical section runs with maskable
/// interrupts disabled. Interrupt masking happens before the first atomic
/// acquisition attempt; restoration happens after the lock's release edge, so
/// the critical section and the unlock publication are both inside the masked
/// region. The caller owns the returned token and must pass exactly that token
/// to `unlock` on the same CPU.
public struct InterruptMaskingSpinLock<Mask: KernelInterruptMask>: ~Copyable {
  private let mask: Mask
  private let primitive = RawSpinLock()

  @_semantics("tarwin.context.any")
  public init(mask: Mask) {
    self.mask = mask
  }

  /// Try to enter with interrupts masked. Nil means the lock was already
  /// owned; in that case the temporary mask has already been undone and no
  /// token ownership is transferred to the caller.
  @_semantics("tarwin.context.any")
  public borrowing func tryLock() -> Mask.Token? {
    let token = mask.maskInterrupts()
    guard primitive.tryLock() else {
      mask.restoreInterrupts(token)
      return nil
    }
    return token
  }

  /// Acquire the lock and return the interrupt token that must accompany the
  /// matching unlock. The pause operation runs with interrupts masked and must
  /// be the architecture's bounded relaxation primitive, never a sleep.
  @_semantics("tarwin.context.any")
  public borrowing func lock(pause: () -> Void) -> Mask.Token {
    let token = mask.maskInterrupts()
    primitive.lock(pause: pause)
    return token
  }

  /// Release the lock and then restore the exact prior interrupt state.
  @_semantics("tarwin.context.any")
  public borrowing func unlock(_ token: Mask.Token) {
    primitive.unlock()
    mask.restoreInterrupts(token)
  }

  @_semantics("tarwin.context.any")
  public borrowing func withCritical<R: ~Copyable>(pause: () -> Void, _ body: () -> R) -> R {
    let token = lock(pause: pause)
    defer { unlock(token) }
    return body()
  }
}

/// A FIFO ticket spin lock with the same interrupt-masking contract. This is
/// the fairness-preserving variant for contended per-CPU or global short
/// critical sections in debug and release kernels alike.
public struct InterruptMaskingTicketSpinLock<Mask: KernelInterruptMask>: ~Copyable {
  private let mask: Mask
  private let primitive = TicketSpinLock()

  @_semantics("tarwin.context.any")
  public init(mask: Mask) {
    self.mask = mask
  }

  @_semantics("tarwin.context.any")
  public borrowing func tryLock() -> Mask.Token? {
    let token = mask.maskInterrupts()
    guard primitive.tryLock() else {
      mask.restoreInterrupts(token)
      return nil
    }
    return token
  }

  @_semantics("tarwin.context.any")
  public borrowing func lock(pause: () -> Void) -> Mask.Token {
    let token = mask.maskInterrupts()
    primitive.lock(pause: pause)
    return token
  }

  @_semantics("tarwin.context.any")
  public borrowing func unlock(_ token: Mask.Token) {
    primitive.unlock()
    mask.restoreInterrupts(token)
  }

  @_semantics("tarwin.context.any")
  public borrowing func withCritical<R: ~Copyable>(pause: () -> Void, _ body: () -> R) -> R {
    let token = lock(pause: pause)
    defer { unlock(token) }
    return body()
  }
}
