import TarwinSync
import TarwinSyncAdvanced

/// Result of a scoped current-thread sleeping-lock critical section.
/// `.completed` means the bound identity acquired the primitive, the body ran
/// once and that exact ownership was released before return. The admission
/// cases preserve the primitive's evidence, while `.unbound` means the
/// calling host thread owned no machine binding and neither primitive state
/// nor the body was touched.
public enum HostedBlockingScopedLockResult<R: ~Copyable>: ~Copyable {
  case completed(R)
  case timeout
  case cancelled
  case full
  case invalid
  case unbound
}

/// Result of a scoped current-thread read-to-write ownership-transition
/// critical section. `.completed` means the bound identity acquired shared
/// ownership, converted it to exclusive ownership, ran the body once as
/// writer and released the write ownership before return. The `read` cases
/// are exact shared-admission evidence with no ownership ever existing; the
/// `upgrade` cases are exact conversion evidence with the intermediate read
/// ownership already released before return. `.unbound` means the calling
/// host thread owned no machine binding and neither primitive state nor the
/// body was touched.
public enum HostedBlockingScopedUpgradeResult<R: ~Copyable>: ~Copyable {
  case completed(R)
  case readTimeout
  case readCancelled
  case readFull
  case invalid
  case upgradeTimeout
  case upgradeCancelled
  case upgradeFull
  case upgradeContended
  case unbound
}

/// Result of a scoped current-thread nonblocking mutex critical section.
/// `.completed` means the bound identity won the try edge, the body ran once
/// and that exact ownership was released before return, including across a
/// throwing body. `.contended` and `.invalid` are the primitive's exact try
/// admission evidence and run no body; `.unbound` means the calling host
/// thread owned no machine binding and neither primitive state nor the body
/// was touched.
public enum HostedBlockingScopedMutexTryLockResult<R: ~Copyable>: ~Copyable {
  case completed(R)
  case contended
  case invalid
  case unbound
}

/// Result of a scoped current-thread nonblocking reader-writer critical
/// section. `.completed` means the bound identity won the shared or exclusive
/// try edge, the body ran once and that exact ownership was released before
/// return, including across a throwing body. The other admission cases are
/// the primitive's exact try evidence — writer-preference or active-ownership
/// contention, fixed shared-owner storage exhaustion, malformed input — and
/// run no body; `.unbound` means the calling host thread owned no machine
/// binding and neither primitive state nor the body was touched.
public enum HostedBlockingScopedRwTryLockResult<R: ~Copyable>: ~Copyable {
  case completed(R)
  case contended
  case full
  case invalid
  case unbound
}

/// Result of a scoped current-thread nonblocking write-to-read ownership
/// transition. `.completed` means the bound identity won exclusive try
/// admission, continuous ownership was atomically downgraded before the body,
/// the body ran once as reader and exactly that shared ownership was released
/// before return. `.contended` and `.invalid` are exact exclusive try
/// evidence and run no body; fixed reader storage cannot be exhausted by
/// exclusive admission. `.unbound` means the calling host thread owned no
/// machine binding and neither primitive state nor the body was touched.
public enum HostedBlockingScopedRwTryDowngradeResult<R: ~Copyable>: ~Copyable {
  case completed(R)
  case contended
  case invalid
  case unbound
}

/// Result of a scoped current-thread nonblocking read-to-write ownership
/// transition. `.completed` means the bound identity won shared try admission,
/// converted that continuous ownership to exclusive ownership without queueing,
/// ran the body once as writer and released before return. The `read` cases
/// are exact shared try-admission evidence with no ownership ever existing;
/// `.upgradeContended` means conversion refused and the intermediate read
/// ownership was already released before return. `.unbound` means the calling
/// host thread owned no machine binding and neither primitive state nor the
/// body was touched.
public enum HostedBlockingScopedRwTryUpgradeResult<R: ~Copyable>: ~Copyable {
  case completed(R)
  case readContended
  case readFull
  case invalid
  case upgradeContended
  case unbound
}

/// Current-thread blocking forms of the hosted sleeping mutex and
/// reader-writer lock.
///
/// Every operation resolves the kernel-thread identity from the machine's
/// own host-thread-lifetime binding at entry, so the exact identity a park,
/// a wake match or a cancellation will carry can never disagree with the
/// binding the calling execution context actually owns. Nil means the
/// calling host thread has no live machine binding; in that case the form
/// answers before touching primitive state, exactly as the other hosted
/// current-thread conveniences answer unbound use without mutation.
///
/// The identity is a snapshot taken once per operation: a concurrent unbind
/// cannot redirect an admission already in flight, and the machine's own
/// table-presence rule already refuses unbinding while the thread it names
/// is present in a parking table. Direct primitive use with explicit thread
/// identifiers remains possible beside these forms, exactly as direct
/// primitive use remains beside every other hosted binding convenience.
extension HostedMutex {
  /// Sleeping acquisition through the calling thread's machine binding.
  /// The complete blocking edge is the primitive composition's: admission,
  /// donation, exact-ticket parking and timeout/cancellation resolution are
  /// unchanged; only the thread identity is supplied by the binding.
  public func lockCurrentThreadBlocking(
    pause: () -> Void = {},
    context: UInt64,
    precedence: UInt32,
    ownerRunning: Bool,
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine
  ) -> BlockingAcquireEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return mutex.lockBlocking(
      thread: thread, context: context, precedence: precedence,
      ownerRunning: ownerRunning, pause: pause, deadline: deadline,
      machine: &boundary)
  }

  /// Interrupt-safe form of `lockCurrentThreadBlocking`. Masking and
  /// restoration wrap exactly the mutex gate critical sections of admission
  /// and post-park cancellation resolution; the scheduler park itself
  /// remains outside the mask.
  public func lockCurrentThreadBlockingInterrupts(
    pause: () -> Void = {},
    context: UInt64,
    precedence: UInt32,
    ownerRunning: Bool,
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingAcquireEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return mutex.lockBlockingInterrupts(
      thread: thread, context: context, precedence: precedence,
      ownerRunning: ownerRunning, pause: pause, deadline: deadline,
      machine: &boundary, mask: mask, restore: restore)
  }

  /// Release through the calling thread's machine binding, forwarding a
  /// successful handoff wake to the machine. Ownership transfer happens
  /// inside the primitive before the wake, so the awakened thread cannot be
  /// overtaken by a later acquisition.
  public func unlockCurrentThreadBlocking(
    pause: () -> Void = {},
    machine: HostedBlockingMachine
  ) -> MutexUnlockResult? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return mutex.unlockBlocking(thread: thread, pause: pause, machine: &boundary)
  }

  /// Interrupt-safe form of `unlockCurrentThreadBlocking`. The scheduler
  /// wake is delivered after the architecture mask is restored, exactly as
  /// in the primitive composition.
  public func unlockCurrentThreadBlockingInterrupts(
    pause: () -> Void = {},
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> MutexUnlockResult? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return mutex.unlockBlockingInterrupts(
      thread: thread, pause: pause, machine: &boundary,
      mask: mask, restore: restore)
  }

  /// Run `body` inside one bound blocking mutex acquisition. The identity is
  /// resolved once at entry, the primitive's hidden admission ticket never
  /// escapes, and the matching bound release is deferred across normal or
  /// throwing return. Refusals preserve exact acquisition evidence; `.unbound`
  /// runs neither admission nor body.
  public func withLockCurrentThreadBlocking<R: ~Copyable>(
    pause: () -> Void = {},
    context: UInt64,
    precedence: UInt32,
    ownerRunning: Bool,
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedLockResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try mutex.withLockBlocking(
      thread: thread, context: context, precedence: precedence,
      ownerRunning: ownerRunning, pause: pause, deadline: deadline,
      machine: &boundary, body)
    {
    case .completed(let value): return .completed(value)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Interrupt-safe form of `withLockCurrentThreadBlocking`. The exact
  /// mask/restore pair remains scoped to primitive gate sections; neither
  /// host parking nor the body is interrupt-masked.
  public func withLockCurrentThreadBlockingInterrupts<R: ~Copyable>(
    pause: () -> Void = {},
    context: UInt64,
    precedence: UInt32,
    ownerRunning: Bool,
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedLockResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try mutex.withLockBlockingInterrupts(
      thread: thread, context: context, precedence: precedence,
      ownerRunning: ownerRunning, pause: pause, deadline: deadline,
      machine: &boundary, mask: mask, restore: restore, body)
    {
    case .completed(let value): return .completed(value)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Run `body` inside one bound nonblocking mutex try acquisition. The
  /// identity is resolved once at entry, admission never spins, queues or
  /// parks, and refusal preserves the primitive's exact try evidence with no
  /// body. A won ownership is still released through the scheduler-boundary
  /// adapter deferred across normal or throwing return, so a waiter that
  /// queued behind the body receives its handoff before the result or error
  /// escapes. `.unbound` runs neither admission nor body.
  public func withTryLockCurrentThreadBlocking<R: ~Copyable>(
    pause: () -> Void = {},
    context: UInt64,
    precedence: UInt32,
    machine: HostedBlockingMachine,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedMutexTryLockResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try mutex.withTryLockBlocking(
      thread: thread, context: context, precedence: precedence,
      pause: pause, machine: &boundary, body)
    {
    case .completed(let value): return .completed(value)
    case .contended: return .contended
    case .invalid: return .invalid
    }
  }

  /// Interrupt-safe form of `withTryLockCurrentThreadBlocking`. The exact
  /// mask/restore pairs remain scoped to the try admission gate and the
  /// deferred release gate; neither the body nor any scheduler handoff
  /// processing is interrupt-masked.
  public func withTryLockCurrentThreadBlockingInterrupts<R: ~Copyable>(
    pause: () -> Void = {},
    context: UInt64,
    precedence: UInt32,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedMutexTryLockResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try mutex.withTryLockBlockingInterrupts(
      thread: thread, context: context, precedence: precedence,
      pause: pause, machine: &boundary, mask: mask, restore: restore, body)
    {
    case .completed(let value): return .completed(value)
    case .contended: return .contended
    case .invalid: return .invalid
    }
  }
}

extension HostedRwLock {
  /// Shared sleeping acquisition through the calling thread's machine
  /// binding. Writer preference, donation publication and owner activation
  /// remain the primitive's.
  public func readLockCurrentThreadBlocking(
    pause: () -> Void = {},
    context: UInt64,
    precedence: UInt32,
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine
  ) -> BlockingAcquireEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return lock.readLockBlocking(
      thread: thread, context: context, precedence: precedence,
      pause: pause, deadline: deadline, machine: &boundary)
  }

  /// Interrupt-safe form of `readLockCurrentThreadBlocking`.
  public func readLockCurrentThreadBlockingInterrupts(
    pause: () -> Void = {},
    context: UInt64,
    precedence: UInt32,
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingAcquireEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return lock.readLockBlockingInterrupts(
      thread: thread, context: context, precedence: precedence,
      pause: pause, deadline: deadline, machine: &boundary,
      mask: mask, restore: restore)
  }

  /// Exclusive sleeping acquisition through the calling thread's machine
  /// binding, with the primitive's writer preference unchanged.
  public func writeLockCurrentThreadBlocking(
    pause: () -> Void = {},
    context: UInt64,
    precedence: UInt32,
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine
  ) -> BlockingAcquireEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return lock.writeLockBlocking(
      thread: thread, context: context, precedence: precedence,
      pause: pause, deadline: deadline, machine: &boundary)
  }

  /// Interrupt-safe form of `writeLockCurrentThreadBlocking`.
  public func writeLockCurrentThreadBlockingInterrupts(
    pause: () -> Void = {},
    context: UInt64,
    precedence: UInt32,
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingAcquireEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return lock.writeLockBlockingInterrupts(
      thread: thread, context: context, precedence: precedence,
      pause: pause, deadline: deadline, machine: &boundary,
      mask: mask, restore: restore)
  }

  /// Blocking read-to-write conversion through the calling thread's machine
  /// binding. Timeout or cancellation retracts only the conversion and the
  /// caller remains a reader, exactly as in the primitive composition.
  public func upgradeReadCurrentThreadBlocking(
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine
  ) -> BlockingUpgradeEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return lock.upgradeReadBlocking(
      thread: thread, pause: pause, deadline: deadline, machine: &boundary)
  }

  /// Interrupt-safe form of `upgradeReadCurrentThreadBlocking`.
  public func upgradeReadCurrentThreadBlockingInterrupts(
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingUpgradeEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return lock.upgradeReadBlockingInterrupts(
      thread: thread, pause: pause, deadline: deadline, machine: &boundary,
      mask: mask, restore: restore)
  }

  /// Shared release through the calling thread's machine binding,
  /// forwarding every batched writer/reader grant wake to the machine.
  public func unlockReadCurrentThreadBlocking(
    pause: () -> Void = {},
    machine: HostedBlockingMachine
  ) -> RwUnlockResult? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return lock.unlockReadBlocking(thread: thread, pause: pause, machine: &boundary)
  }

  /// Interrupt-safe form of `unlockReadCurrentThreadBlocking`.
  public func unlockReadCurrentThreadBlockingInterrupts(
    pause: () -> Void = {},
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> RwUnlockResult? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return lock.unlockReadBlockingInterrupts(
      thread: thread, pause: pause, machine: &boundary,
      mask: mask, restore: restore)
  }

  /// Exclusive release through the calling thread's machine binding,
  /// forwarding the writer-preferred handoff or atomic reader batch wake.
  public func unlockWriteCurrentThreadBlocking(
    pause: () -> Void = {},
    machine: HostedBlockingMachine
  ) -> RwUnlockResult? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return lock.unlockWriteBlocking(thread: thread, pause: pause, machine: &boundary)
  }

  /// Interrupt-safe form of `unlockWriteCurrentThreadBlocking`.
  public func unlockWriteCurrentThreadBlockingInterrupts(
    pause: () -> Void = {},
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> RwUnlockResult? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return lock.unlockWriteBlockingInterrupts(
      thread: thread, pause: pause, machine: &boundary,
      mask: mask, restore: restore)
  }

  /// Atomic write-to-read conversion through the calling thread's machine
  /// binding. The calling thread never loses ownership in a successful
  /// downgrade; inheritance publications and same-edge reader batch wakes
  /// are forwarded to the machine exactly as in the primitive composition.
  public func downgradeWriteCurrentThreadBlocking(
    pause: () -> Void = {},
    machine: HostedBlockingMachine
  ) -> RwDowngradeResult? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return lock.downgradeWriteBlocking(thread: thread, pause: pause, machine: &boundary)
  }

  /// Interrupt-safe form of `downgradeWriteCurrentThreadBlocking`.
  public func downgradeWriteCurrentThreadBlockingInterrupts(
    pause: () -> Void = {},
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> RwDowngradeResult? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return lock.downgradeWriteBlockingInterrupts(
      thread: thread, pause: pause, machine: &boundary,
      mask: mask, restore: restore)
  }

  /// Run `body` inside one bound blocking shared acquisition. The primitive
  /// release is deferred across normal or throwing return and uses the same
  /// bound identity snapshot as admission, so exact-ticket parking, wake
  /// matching and ownership release cannot diverge.
  public func withReadLockCurrentThreadBlocking<R: ~Copyable>(
    pause: () -> Void = {},
    context: UInt64,
    precedence: UInt32,
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedLockResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try lock.withReadLockBlocking(
      thread: thread, context: context, precedence: precedence,
      pause: pause, deadline: deadline, machine: &boundary, body)
    {
    case .completed(let value): return .completed(value)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Interrupt-safe form of `withReadLockCurrentThreadBlocking`.
  public func withReadLockCurrentThreadBlockingInterrupts<R: ~Copyable>(
    pause: () -> Void = {},
    context: UInt64,
    precedence: UInt32,
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedLockResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try lock.withReadLockBlockingInterrupts(
      thread: thread, context: context, precedence: precedence,
      pause: pause, deadline: deadline, machine: &boundary,
      mask: mask, restore: restore, body)
    {
    case .completed(let value): return .completed(value)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Run `body` inside one bound blocking exclusive acquisition. The body
  /// observes writer ownership exactly once, and the deferred release forwards
  /// the primitive's writer-preferred handoff or reader batch evidence before
  /// normal or throwing return.
  public func withWriteLockCurrentThreadBlocking<R: ~Copyable>(
    pause: () -> Void = {},
    context: UInt64,
    precedence: UInt32,
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedLockResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try lock.withWriteLockBlocking(
      thread: thread, context: context, precedence: precedence,
      pause: pause, deadline: deadline, machine: &boundary, body)
    {
    case .completed(let value): return .completed(value)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Interrupt-safe form of `withWriteLockCurrentThreadBlocking`.
  public func withWriteLockCurrentThreadBlockingInterrupts<R: ~Copyable>(
    pause: () -> Void = {},
    context: UInt64,
    precedence: UInt32,
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedLockResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try lock.withWriteLockBlockingInterrupts(
      thread: thread, context: context, precedence: precedence,
      pause: pause, deadline: deadline, machine: &boundary,
      mask: mask, restore: restore, body)
    {
    case .completed(let value): return .completed(value)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Run `body` as writer inside one bound continuous ownership scope that
  /// begins as a blocking shared acquisition and converts to exclusive
  /// ownership before the body starts. The bound identity snapshot is taken
  /// once at entry and shared by admission, conversion, parking, wake
  /// matching and every release, so no ownership edge can diverge from the
  /// calling thread's binding. Refused conversion releases the intermediate
  /// read ownership before the exact evidence returns; `.unbound` touches
  /// neither primitive state nor the body.
  public func withUpgradedWriteLockCurrentThreadBlocking<R: ~Copyable>(
    pause: () -> Void = {},
    context: UInt64,
    precedence: UInt32,
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedUpgradeResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try lock.withUpgradedWriteLockBlocking(
      thread: thread, context: context, precedence: precedence,
      pause: pause, deadline: deadline, machine: &boundary, body)
    {
    case .completed(let value): return .completed(value)
    case .readTimeout: return .readTimeout
    case .readCancelled: return .readCancelled
    case .readFull: return .readFull
    case .invalid: return .invalid
    case .upgradeTimeout: return .upgradeTimeout
    case .upgradeCancelled: return .upgradeCancelled
    case .upgradeFull: return .upgradeFull
    case .upgradeContended: return .upgradeContended
    }
  }

  /// Interrupt-safe form of `withUpgradedWriteLockCurrentThreadBlocking`.
  /// The exact mask/restore pair remains scoped to primitive gate sections;
  /// neither host parking nor the body is interrupt-masked.
  public func withUpgradedWriteLockCurrentThreadBlockingInterrupts<R: ~Copyable>(
    pause: () -> Void = {},
    context: UInt64,
    precedence: UInt32,
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedUpgradeResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try lock.withUpgradedWriteLockBlockingInterrupts(
      thread: thread, context: context, precedence: precedence,
      pause: pause, deadline: deadline, machine: &boundary,
      mask: mask, restore: restore, body)
    {
    case .completed(let value): return .completed(value)
    case .readTimeout: return .readTimeout
    case .readCancelled: return .readCancelled
    case .readFull: return .readFull
    case .invalid: return .invalid
    case .upgradeTimeout: return .upgradeTimeout
    case .upgradeCancelled: return .upgradeCancelled
    case .upgradeFull: return .upgradeFull
    case .upgradeContended: return .upgradeContended
    }
  }

  /// Run `body` as reader inside one bound continuous ownership scope that
  /// begins as a blocking exclusive acquisition and atomically downgrades to
  /// shared ownership before the body starts. The conversion never loses the
  /// bound identity's ownership, and the deferred shared release runs across
  /// normal or throwing return with the same identity snapshot. Refusals are
  /// the exact exclusive-admission evidence; `.unbound` touches neither
  /// primitive state nor the body.
  public func withDowngradedReadLockCurrentThreadBlocking<R: ~Copyable>(
    pause: () -> Void = {},
    context: UInt64,
    precedence: UInt32,
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedLockResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try lock.withDowngradedReadLockBlocking(
      thread: thread, context: context, precedence: precedence,
      pause: pause, deadline: deadline, machine: &boundary, body)
    {
    case .completed(let value): return .completed(value)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Interrupt-safe form of `withDowngradedReadLockCurrentThreadBlocking`.
  public func withDowngradedReadLockCurrentThreadBlockingInterrupts<R: ~Copyable>(
    pause: () -> Void = {},
    context: UInt64,
    precedence: UInt32,
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedLockResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try lock.withDowngradedReadLockBlockingInterrupts(
      thread: thread, context: context, precedence: precedence,
      pause: pause, deadline: deadline, machine: &boundary,
      mask: mask, restore: restore, body)
    {
    case .completed(let value): return .completed(value)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Run `body` inside one bound nonblocking shared try acquisition. Writer
  /// preference, active ownership, reader-storage exhaustion and malformed
  /// input remain the primitive's exact try evidence and run no body; the
  /// deferred release of a won ownership still publishes every same-edge
  /// grant through the machine before normal or throwing return.
  public func withTryReadLockCurrentThreadBlocking<R: ~Copyable>(
    pause: () -> Void = {},
    context: UInt64,
    precedence: UInt32,
    machine: HostedBlockingMachine,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedRwTryLockResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try lock.withTryReadLockBlocking(
      thread: thread, context: context, precedence: precedence,
      pause: pause, machine: &boundary, body)
    {
    case .completed(let value): return .completed(value)
    case .contended: return .contended
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Interrupt-safe form of `withTryReadLockCurrentThreadBlocking`.
  public func withTryReadLockCurrentThreadBlockingInterrupts<R: ~Copyable>(
    pause: () -> Void = {},
    context: UInt64,
    precedence: UInt32,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedRwTryLockResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try lock.withTryReadLockBlockingInterrupts(
      thread: thread, context: context, precedence: precedence,
      pause: pause, machine: &boundary, mask: mask, restore: restore, body)
    {
    case .completed(let value): return .completed(value)
    case .contended: return .contended
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Run `body` inside one bound nonblocking exclusive try acquisition. Any
  /// active ownership is exact contention evidence that runs no body and
  /// consumes no waiter storage; the deferred release of a won ownership
  /// still forwards the writer-preferred handoff or atomic reader batch
  /// through the machine before normal or throwing return.
  public func withTryWriteLockCurrentThreadBlocking<R: ~Copyable>(
    pause: () -> Void = {},
    context: UInt64,
    precedence: UInt32,
    machine: HostedBlockingMachine,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedRwTryLockResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try lock.withTryWriteLockBlocking(
      thread: thread, context: context, precedence: precedence,
      pause: pause, machine: &boundary, body)
    {
    case .completed(let value): return .completed(value)
    case .contended: return .contended
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Interrupt-safe form of `withTryWriteLockCurrentThreadBlocking`.
  public func withTryWriteLockCurrentThreadBlockingInterrupts<R: ~Copyable>(
    pause: () -> Void = {},
    context: UInt64,
    precedence: UInt32,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedRwTryLockResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try lock.withTryWriteLockBlockingInterrupts(
      thread: thread, context: context, precedence: precedence,
      pause: pause, machine: &boundary, mask: mask, restore: restore, body)
    {
    case .completed(let value): return .completed(value)
    case .contended: return .contended
    case .full: return .full
    case .invalid: return .invalid
    }
  }


  /// Run `body` as writer inside one bound continuous nonblocking ownership
  /// scope that begins as shared try admission and converts to exclusive
  /// ownership before the body starts. The bound identity snapshot is shared
  /// by both admission edges and every release. Conversion contention retires
  /// the intermediate read ownership before exact evidence returns;
  /// `.unbound` touches neither primitive state nor the body.
  public func withTryUpgradedWriteLockCurrentThreadBlocking<R: ~Copyable>(
    pause: () -> Void = {},
    context: UInt64,
    precedence: UInt32,
    machine: HostedBlockingMachine,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedRwTryUpgradeResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try lock.withTryUpgradedWriteLockBlocking(
      thread: thread, context: context, precedence: precedence,
      pause: pause, machine: &boundary, body)
    {
    case .completed(let value): return .completed(value)
    case .readContended: return .readContended
    case .readFull: return .readFull
    case .invalid: return .invalid
    case .upgradeContended: return .upgradeContended
    }
  }

  /// Interrupt-safe form of `withTryUpgradedWriteLockCurrentThreadBlocking`.
  /// Mask intervals remain scoped to the primitive admission, conversion and
  /// release gates; the body remains outside them.
  public func withTryUpgradedWriteLockCurrentThreadBlockingInterrupts<R: ~Copyable>(
    pause: () -> Void = {},
    context: UInt64,
    precedence: UInt32,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedRwTryUpgradeResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try lock.withTryUpgradedWriteLockBlockingInterrupts(
      thread: thread, context: context, precedence: precedence,
      pause: pause, machine: &boundary, mask: mask, restore: restore, body)
    {
    case .completed(let value): return .completed(value)
    case .readContended: return .readContended
    case .readFull: return .readFull
    case .invalid: return .invalid
    case .upgradeContended: return .upgradeContended
    }
  }

  /// Run `body` as reader inside one bound continuous nonblocking ownership
  /// scope that begins as exclusive try admission and atomically downgrades
  /// before the body starts. Admission refusal is exact try evidence that
  /// runs no body; a won ownership is downgraded without an unlocked edge
  /// and its shared release still publishes every same-edge grant before
  /// normal or throwing return.
  public func withTryDowngradedReadLockCurrentThreadBlocking<R: ~Copyable>(
    pause: () -> Void = {},
    context: UInt64,
    precedence: UInt32,
    machine: HostedBlockingMachine,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedRwTryDowngradeResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try lock.withTryDowngradedReadLockBlocking(
      thread: thread, context: context, precedence: precedence,
      pause: pause, machine: &boundary, body)
    {
    case .completed(let value): return .completed(value)
    case .contended: return .contended
    case .invalid: return .invalid
    }
  }

  /// Interrupt-safe form of `withTryDowngradedReadLockCurrentThreadBlocking`.
  public func withTryDowngradedReadLockCurrentThreadBlockingInterrupts<R: ~Copyable>(
    pause: () -> Void = {},
    context: UInt64,
    precedence: UInt32,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedRwTryDowngradeResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try lock.withTryDowngradedReadLockBlockingInterrupts(
      thread: thread, context: context, precedence: precedence,
      pause: pause, machine: &boundary, mask: mask, restore: restore, body)
    {
    case .completed(let value): return .completed(value)
    case .contended: return .contended
    case .invalid: return .invalid
    }
  }

}
