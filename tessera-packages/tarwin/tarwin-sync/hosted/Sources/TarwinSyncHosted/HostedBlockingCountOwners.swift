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

/// Result of a scoped current-thread semaphore-permit consumption section.
/// `.acquired` means the bound identity consumed exactly one permit and the
/// body ran once without that unit being published back. The admission cases
/// preserve the primitive's evidence, while `.unbound` means the calling
/// host thread owned no machine binding and neither primitive state nor the
/// body was touched.
public enum HostedBlockingScopedSemaphoreWaitResult<R: ~Copyable>: ~Copyable {
  case acquired(R)
  case timeout
  case cancelled
  case full
  case invalid
  case unbound
}

/// Result of a scoped current-thread reusable-barrier arrival section.
/// `.released`, `.timeout`, `.cancelled` and `.full` preserve the advanced
/// composition's exact evidence together with the body result. `.invalid`
/// is upfront zero-thread evidence from the primitive composition and runs
/// no body; `.unbound` means the calling host thread owned no machine
/// binding and neither primitive state nor the body was touched.
public enum HostedBlockingScopedBarrierArrivalResult<R: ~Copyable>: ~Copyable {
  case released(R)
  case timeout(R)
  case cancelled(R)
  case full(R)
  case invalid
  case unbound
}

/// Result of a scoped current-thread countdown-latch observation section.
/// `.open` pairs the body result with exact permanent-open evidence; the
/// other advanced cases preserve admission evidence and run no body.
/// `.unbound` means the calling host thread owned no machine binding and
/// neither primitive state nor the body was touched.
public enum HostedBlockingScopedLatchWaitResult<R: ~Copyable>: ~Copyable {
  case open(R)
  case timeout
  case cancelled
  case full
  case invalid
  case unbound
}

/// Result of a scoped current-thread kernel-event observation section.
/// `.signaled` pairs the body result with exact signal evidence; the other
/// advanced cases preserve admission evidence and run no body. `.unbound`
/// means the calling host thread owned no machine binding and neither
/// primitive state nor the body was touched.
public enum HostedBlockingScopedEventWaitResult<R: ~Copyable>: ~Copyable {
  case signaled(R)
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

  /// Complete one blocking permit-consumption wait through the calling
  /// thread's machine binding and run `body` once only after exact
  /// acquisition. The identity is resolved once at entry; timeout,
  /// cancellation, capacity and invalid evidence run no body, while
  /// `.unbound` touches neither the semaphore nor the body. The acquired unit
  /// is deliberately not published back: this is the consumption form for
  /// producer-supplied work or resource units.
  public func withWaitCurrentThreadBlocking<R: ~Copyable>(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedSemaphoreWaitResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try semaphore.withWaitBlocking(
      thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &boundary, body)
    {
    case .acquired(let value): return .acquired(value)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Interrupt-safe form of `withWaitCurrentThreadBlocking`. The exact
  /// mask/restore pair remains scoped to primitive count-gate sections;
  /// neither host parking nor the body is interrupt-masked.
  public func withWaitCurrentThreadBlockingInterrupts<R: ~Copyable>(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedSemaphoreWaitResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try semaphore.withWaitBlockingInterrupts(
      thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &boundary,
      mask: mask, restore: restore, body)
    {
    case .acquired(let value): return .acquired(value)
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

  /// Complete one blocking latch wait through the calling thread's machine
  /// binding and run `body` once only after exact permanent-open evidence.
  /// The identity is resolved once at entry; timeout, cancellation,
  /// capacity and invalid evidence run no body, while `.unbound` touches
  /// neither the latch nor the body.
  public func withWaitCurrentThreadBlocking<R: ~Copyable>(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedLatchWaitResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try latch.withWaitBlocking(
      thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &boundary, body)
    {
    case .open(let value): return .open(value)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Interrupt-safe form of `withWaitCurrentThreadBlocking`. Primitive
  /// admission and cancellation remain masked; the host park and caller
  /// body remain outside the architecture mask.
  public func withWaitCurrentThreadBlockingInterrupts<R: ~Copyable>(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedLatchWaitResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try latch.withWaitBlockingInterrupts(
      thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &boundary,
      mask: mask, restore: restore, body)
    {
    case .open(let value): return .open(value)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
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

  /// Complete one blocking event wait through the calling thread's machine
  /// binding and run `body` once only after exact signal evidence. The
  /// identity is resolved once at entry; timeout, cancellation, capacity
  /// and invalid evidence run no body, while `.unbound` touches neither the
  /// event nor the body.
  public func withWaitCurrentThreadBlocking<R: ~Copyable>(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedEventWaitResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try event.withWaitBlocking(
      thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &boundary, body)
    {
    case .signaled(let value): return .signaled(value)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Interrupt-safe form of `withWaitCurrentThreadBlocking`. Primitive
  /// admission and cancellation remain masked; the host park and caller
  /// body remain outside the architecture mask.
  public func withWaitCurrentThreadBlockingInterrupts<R: ~Copyable>(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedEventWaitResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try event.withWaitBlockingInterrupts(
      thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &boundary,
      mask: mask, restore: restore, body)
    {
    case .signaled(let value): return .signaled(value)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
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

  /// Run `body` as the work represented by the calling thread's barrier
  /// party, then arrive and resolve the generation wait through the advanced
  /// scoped composition. The bound identity is resolved once at entry;
  /// `.unbound` performs no state access and runs no body. Normal completion
  /// preserves whether the party was released or its arrival was retracted
  /// by timeout or cancellation, paired with the body result.
  public func withArrivalCurrentThreadBlocking<R: ~Copyable>(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedBarrierArrivalResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try barrier.withArrivalBlocking(
      thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &boundary, body)
    {
    case .released(let value): return .released(value)
    case .timeout(let value): return .timeout(value)
    case .cancelled(let value): return .cancelled(value)
    case .full(let value): return .full(value)
    case .invalid: return .invalid
    }
  }

  /// Interrupt-safe form of `withArrivalCurrentThreadBlocking`. Primitive
  /// arrival and retraction edges keep their exact mask/restore pairing;
  /// host parking and the body remain outside the architecture mask.
  public func withArrivalCurrentThreadBlockingInterrupts<R: ~Copyable>(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedBarrierArrivalResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try barrier.withArrivalBlockingInterrupts(
      thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &boundary,
      mask: mask, restore: restore, body)
    {
    case .released(let value): return .released(value)
    case .timeout(let value): return .timeout(value)
    case .cancelled(let value): return .cancelled(value)
    case .full(let value): return .full(value)
    case .invalid: return .invalid
    }
  }
}
