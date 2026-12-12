import TarwinSync
import TarwinSyncAdvanced

/// Result of a scoped current-thread semaphore-permit critical section.
/// `.completed` means the bound identity acquired one permit, the body ran
/// once while holding it and exactly one permit was published back before
/// return, including when the body threw. The admission cases preserve the
/// primitive's evidence, while `.unbound` means the calling host thread
/// owned no machine binding and neither primitive state nor the body was
/// touched.
public enum HostedBlockingScopedPermitResult<R: ~Copyable>: ~Copyable {
  case completed(R)
  case timeout
  case cancelled
  case full
  case invalid
  case unbound
}

/// Current-thread blocking forms of the hosted counting semaphore, countdown
/// latch, event and fixed-party barrier.
///
/// Every operation resolves the kernel-thread identity from the machine's
/// own host-thread-lifetime binding at entry, exactly as the sleeping-lock
/// and group forms do. Nil means the calling host thread has no live machine
/// binding; in that case the form answers before touching primitive state.
/// The identity is a snapshot taken once per operation, grant-before-
/// cancellation linearization, exact FIFO transfer and release publication,
/// timeout/cancellation resolution and interrupt mask intervals are the
/// primitive compositions' unchanged, and operations with no thread-identity
/// parameter at all — signal publication, count-down, event set — gain no
/// convenience form because there is no identity for the binding to supply.
extension HostedSemaphore {
  /// Sleeping permit wait through the calling thread's machine binding.
  /// FIFO admission, direct grant transfer and timeout/cancellation
  /// resolution are the primitive composition's unchanged; only the thread
  /// identity is supplied by the binding.
  public func waitCurrentThreadBlocking(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine
  ) -> BlockingAcquireEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return semaphore.waitBlocking(
      thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &boundary)
  }

  /// Interrupt-safe form of `waitCurrentThreadBlocking`. Masking and
  /// restoration wrap exactly the count gate's admission and retraction
  /// edges; the scheduler park itself remains outside the mask.
  public func waitCurrentThreadBlockingInterrupts(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingAcquireEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return semaphore.waitBlockingInterrupts(
      thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &boundary,
      mask: mask, restore: restore)
  }

  /// Run `body` inside one bound blocking permit acquisition. The identity
  /// is resolved once at entry, the primitive's hidden admission ticket
  /// never escapes, and the exact one-count publication is deferred across
  /// normal or throwing return. Refusals preserve exact acquisition
  /// evidence; `.unbound` runs neither admission nor body.
  public func withPermitCurrentThreadBlocking<R: ~Copyable>(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedPermitResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try semaphore.withPermitBlocking(
      thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &boundary, body)
    {
    case .completed(let value): return .completed(value)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Interrupt-safe form of `withPermitCurrentThreadBlocking`. The exact
  /// mask/restore pair remains scoped to primitive gate sections; neither
  /// host parking nor the body is interrupt-masked.
  public func withPermitCurrentThreadBlockingInterrupts<R: ~Copyable>(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedPermitResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try semaphore.withPermitBlockingInterrupts(
      thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &boundary,
      mask: mask, restore: restore, body)
    {
    case .completed(let value): return .completed(value)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }
}

extension HostedLatch {
  /// Sleeping open-edge wait through the calling thread's machine binding.
  /// The permanent opening's exact ticket removal and FIFO release
  /// publication are the primitive composition's unchanged.
  public func waitCurrentThreadBlocking(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine
  ) -> BlockingLatchEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return latch.waitBlocking(
      thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &boundary)
  }

  /// Interrupt-safe form of `waitCurrentThreadBlocking`. The scheduler park
  /// itself remains unmasked thread-context work.
  public func waitCurrentThreadBlockingInterrupts(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingLatchEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return latch.waitBlockingInterrupts(
      thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &boundary,
      mask: mask, restore: restore)
  }
}

extension HostedEvent {
  /// Sleeping signal wait through the calling thread's machine binding.
  /// Auto-reset consumption and manual-reset latching are the primitive
  /// composition's unchanged.
  public func waitCurrentThreadBlocking(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine
  ) -> BlockingEventEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return event.waitBlocking(
      thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &boundary)
  }

  /// Interrupt-safe form of `waitCurrentThreadBlocking`. The scheduler park
  /// itself remains unmasked thread-context work.
  public func waitCurrentThreadBlockingInterrupts(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingEventEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return event.waitBlockingInterrupts(
      thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &boundary,
      mask: mask, restore: restore)
  }
}

extension HostedBarrier {
  /// Arrive-and-block through the calling thread's machine binding.
  /// Generation completion, reset and the exact FIFO release batch are the
  /// primitive composition's unchanged, including release forwarding when
  /// this arrival is itself the completing one.
  public func arriveCurrentThreadBlocking(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine
  ) -> BlockingBarrierEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return barrier.arriveBlocking(
      thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &boundary)
  }

  /// Interrupt-safe form of `arriveCurrentThreadBlocking`. The architecture
  /// mask covers exactly the outer gate's admission and retraction edges;
  /// the scheduler park itself remains unmasked thread-context work.
  public func arriveCurrentThreadBlockingInterrupts(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingBarrierEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return barrier.arriveBlockingInterrupts(
      thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &boundary,
      mask: mask, restore: restore)
  }
}
