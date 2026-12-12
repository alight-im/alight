import TarwinSync
import TarwinSyncAdvanced

/// Current-thread blocking forms of the hosted wait queue, completion, edge
/// wait queue, thread parker and bounded word queue.
///
/// Every operation resolves the kernel-thread identity from the machine's
/// own host-thread-lifetime binding at entry, exactly as the other hosted
/// blocking forms do. Nil means the calling host thread has no live machine
/// binding; in that case the form answers before touching primitive state.
/// The identity is a snapshot taken once per operation; admission, exact
/// ticket parking, wake consumption, timeout/cancellation resolution and
/// interrupt mask intervals are the primitive compositions' unchanged, and
/// operations with no thread-identity parameter at all — queue wake,
/// completion publication, unpark publication, batch transfer and close —
/// gain no convenience form because there is no identity for the binding to
/// supply.
extension HostedWaitQueue {
  /// Sleeping wait admission through the calling thread's machine binding.
  /// The composition's exact two-sided race rule, ticket parking and
  /// cancellation linearization are unchanged; only the thread identity is
  /// supplied by the binding.
  public func prepareCurrentThreadBlocking(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine
  ) -> BlockingWaitEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return queue.prepareBlocking(
      pause: pause, thread: thread, context: context,
      deadline: deadline, machine: &boundary)
  }

  /// Interrupt-safe form of `prepareCurrentThreadBlocking`. The scheduler
  /// park itself remains unmasked thread-context work.
  public func prepareCurrentThreadBlockingInterrupts(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingWaitEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return queue.prepareBlockingInterrupts(
      pause: pause, thread: thread, context: context,
      deadline: deadline, machine: &boundary,
      mask: mask, restore: restore)
  }

  /// Sleeping wait admission with an exclusion predicate through the
  /// calling thread's machine binding. The predicate is sampled atomically
  /// with queue insertion, exactly as in the primitive composition.
  public func prepareUnlessCurrentThreadBlocking(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    exclude: () -> Bool
  ) -> BlockingWaitEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return queue.prepareUnlessBlocking(
      pause: pause, thread: thread, context: context,
      deadline: deadline, machine: &boundary, exclude: exclude)
  }

  /// Interrupt-safe form of `prepareUnlessCurrentThreadBlocking`.
  public func prepareUnlessCurrentThreadBlockingInterrupts(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    exclude: () -> Bool
  ) -> BlockingWaitEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return queue.prepareUnlessBlockingInterrupts(
      pause: pause, thread: thread, context: context,
      deadline: deadline, machine: &boundary,
      mask: mask, restore: restore, exclude: exclude)
  }
}

extension HostedCompletion {
  /// Sleeping completion wait through the calling thread's machine binding.
  /// Permanent completion's exact ticket removal is the primitive
  /// composition's unchanged: a timeout or cancellation that loses the queue
  /// race is `.complete`.
  public func waitCurrentThreadBlocking(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine
  ) -> BlockingCompletionEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return completion.waitBlocking(
      pause: pause, thread: thread, context: context,
      deadline: deadline, machine: &boundary)
  }

  /// Interrupt-safe form of `waitCurrentThreadBlocking`. The actual park
  /// remains a thread-context operation as in every blocking adapter.
  public func waitCurrentThreadBlockingInterrupts(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingCompletionEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return completion.waitBlockingInterrupts(
      pause: pause, thread: thread, context: context,
      deadline: deadline, machine: &boundary,
      mask: mask, restore: restore)
  }
}

extension HostedEdgeWaitQueue {
  /// Two-phase edge admission followed by scheduler parking through the
  /// calling thread's machine binding. A satisfying sample never parks;
  /// once queued, wake, timeout and cancellation are resolved by the queue
  /// gate and a winning wake is consumed before return, exactly as in the
  /// primitive composition.
  public func prepareCurrentThreadBlocking(
    context: UInt64,
    selector: UInt64 = 0,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    sample: () -> UInt64?
  ) -> BlockingEdgeWaitEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return queue.prepareBlocking(
      pause: pause, thread: thread, context: context, selector: selector,
      deadline: deadline, machine: &boundary, sample: sample)
  }

  /// Interrupt-safe form of `prepareCurrentThreadBlocking`. The scheduler
  /// park remains outside the architecture-masked primitive sections.
  public func prepareCurrentThreadBlockingInterrupts(
    context: UInt64,
    selector: UInt64 = 0,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    sample: () -> UInt64?
  ) -> BlockingEdgeWaitEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return queue.prepareBlockingInterrupts(
      pause: pause, thread: thread, context: context, selector: selector,
      deadline: deadline, machine: &boundary,
      mask: mask, restore: restore, sample: sample)
  }

  /// Timed two-phase edge admission followed by scheduler parking through
  /// the calling thread's machine binding. The primitive owns the pre-commit
  /// clock edge; after commit the machine owns the monotonic deadline,
  /// exactly as in the primitive composition.
  public func prepareTimedCurrentThreadBlocking(
    context: UInt64,
    selector: UInt64 = 0,
    pause: () -> Void = {},
    deadline: UInt64,
    machine: HostedBlockingMachine,
    now: () -> UInt64,
    sample: () -> UInt64?
  ) -> BlockingEdgeWaitEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return queue.prepareTimedBlocking(
      pause: pause, thread: thread, context: context, selector: selector,
      deadline: deadline, machine: &boundary, now: now, sample: sample)
  }

  /// Interrupt-safe form of `prepareTimedCurrentThreadBlocking`. Timed
  /// admission and cancellation are masked primitive edges; the scheduler
  /// park remains unmasked thread-context work.
  public func prepareTimedCurrentThreadBlockingInterrupts(
    context: UInt64,
    selector: UInt64 = 0,
    pause: () -> Void = {},
    deadline: UInt64,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    now: () -> UInt64,
    sample: () -> UInt64?
  ) -> BlockingEdgeWaitEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return queue.prepareTimedBlockingInterrupts(
      pause: pause, thread: thread, context: context, selector: selector,
      deadline: deadline, machine: &boundary,
      mask: mask, restore: restore, now: now, sample: sample)
  }
}

extension HostedThreadParker {
  /// Park through the calling thread's machine binding unless a coalesced
  /// unpark token is already present. Token publication, FIFO wake selection
  /// and the frozen publication generation are the primitive composition's
  /// unchanged.
  public func parkCurrentThreadBlocking(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine
  ) -> BlockingThreadParkEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return parker.parkBlocking(
      pause: pause, thread: thread, context: context,
      deadline: deadline, machine: &boundary)
  }

  /// Interrupt-safe form of `parkCurrentThreadBlocking`. The scheduler park
  /// itself remains outside the architecture mask.
  public func parkCurrentThreadBlockingInterrupts(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingThreadParkEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return parker.parkBlockingInterrupts(
      pause: pause, thread: thread, context: context,
      deadline: deadline, machine: &boundary,
      mask: mask, restore: restore)
  }

  /// Timed parking through the calling thread's machine binding. The
  /// primitive owns the pre-commit clock edge and token samples; after
  /// commit the machine owns the monotonic deadline, exactly as in the
  /// primitive composition.
  public func parkTimedCurrentThreadBlocking(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64,
    machine: HostedBlockingMachine,
    now: () -> UInt64
  ) -> BlockingThreadParkEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return parker.parkTimedBlocking(
      pause: pause, thread: thread, context: context, deadline: deadline,
      machine: &boundary, now: now)
  }

  /// Interrupt-safe form of `parkTimedCurrentThreadBlocking`. Timed
  /// admission and terminal resolution are masked primitive edges; the
  /// scheduler park itself remains outside the architecture mask.
  public func parkTimedCurrentThreadBlockingInterrupts(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    now: () -> UInt64
  ) -> BlockingThreadParkEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return parker.parkTimedBlockingInterrupts(
      pause: pause, thread: thread, context: context, deadline: deadline,
      machine: &boundary, mask: mask, restore: restore, now: now)
  }

  /// Complete one blocking park through the calling thread's machine binding
  /// and run `body` once only after exact unpark notification. Token
  /// consumption — and owner-side edge consumption for a queued wake — is
  /// already complete when the body starts. Timeout, cancellation, capacity
  /// and invalid evidence run no body; `.unbound` touches neither the parker
  /// nor the body.
  public func withParkCurrentThreadBlocking<R: ~Copyable>(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedThreadParkResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try parker.withParkBlocking(
      pause: pause, thread: thread, context: context,
      deadline: deadline, machine: &boundary, body)
    {
    case .notified(let value): return .notified(value)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Interrupt-safe form of `withParkCurrentThreadBlocking`. Primitive
  /// admission, owner-side consumption and terminal resolution remain
  /// masked; the host park and caller body remain outside the architecture
  /// mask.
  public func withParkCurrentThreadBlockingInterrupts<R: ~Copyable>(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedThreadParkResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try parker.withParkBlockingInterrupts(
      pause: pause, thread: thread, context: context,
      deadline: deadline, machine: &boundary,
      mask: mask, restore: restore, body)
    {
    case .notified(let value): return .notified(value)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Complete one timed blocking park through the calling thread's machine
  /// binding and run `body` once only after exact unpark notification. The
  /// primitive retains the pre-commit clock edge and the machine retains the
  /// post-commit deadline; `.unbound` touches neither the parker nor the
  /// body.
  public func withTimedParkCurrentThreadBlocking<R: ~Copyable>(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64,
    machine: HostedBlockingMachine,
    now: () -> UInt64,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedThreadParkResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try parker.withTimedParkBlocking(
      pause: pause, thread: thread, context: context, deadline: deadline,
      machine: &boundary, now: now, body)
    {
    case .notified(let value): return .notified(value)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Interrupt-safe form of `withTimedParkCurrentThreadBlocking`. Timed
  /// admission, owner-side consumption and terminal resolution remain inside
  /// the primitive's masked edges; the host park and caller body are
  /// unmasked.
  public func withTimedParkCurrentThreadBlockingInterrupts<R: ~Copyable>(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    now: () -> UInt64,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedThreadParkResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try parker.withTimedParkBlockingInterrupts(
      pause: pause, thread: thread, context: context, deadline: deadline,
      machine: &boundary, mask: mask, restore: restore, now: now, body)
    {
    case .notified(let value): return .notified(value)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }
}

extension HostedBoundedWordQueue {
  /// Publish one word, parking through the calling thread's machine binding
  /// when the bounded value storage is full. Exact transfer-batch semantics,
  /// wake consumption and timeout/cancellation resolution are the primitive
  /// composition's unchanged.
  public func enqueueCurrentThreadBlocking(
    _ value: UInt64,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine
  ) -> BlockingWordEnqueueEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return queue.enqueueBlocking(
      pause: pause, value, thread: thread, context: context,
      deadline: deadline, machine: &boundary)
  }

  /// Interrupt-safe form of `enqueueCurrentThreadBlocking`. The machine
  /// park remains outside the architecture mask.
  public func enqueueCurrentThreadBlockingInterrupts(
    _ value: UInt64,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingWordEnqueueEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return queue.enqueueBlockingInterrupts(
      pause: pause, value, thread: thread, context: context,
      deadline: deadline, machine: &boundary,
      mask: mask, restore: restore)
  }

  /// Consume one word, parking through the calling thread's machine binding
  /// when no value exists. The returned word is the frozen wake snapshot
  /// even when a timeout or cancellation answer loses to the transfer edge,
  /// exactly as in the primitive composition.
  public func dequeueCurrentThreadBlocking(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine
  ) -> BlockingWordDequeueEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return queue.dequeueBlocking(
      pause: pause, thread: thread, context: context,
      deadline: deadline, machine: &boundary)
  }

  /// Interrupt-safe form of `dequeueCurrentThreadBlocking`. The machine
  /// park remains outside the architecture mask.
  public func dequeueCurrentThreadBlockingInterrupts(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingWordDequeueEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return queue.dequeueBlockingInterrupts(
      pause: pause, thread: thread, context: context,
      deadline: deadline, machine: &boundary,
      mask: mask, restore: restore)
  }
}

/// Result of a scoped current-thread bounded-word-queue publication
/// section. `.enqueued`, `.timeout`, `.cancelled`, `.full` and `.closed`
/// preserve the advanced composition's exact evidence together with the
/// body result. `.invalid` is upfront zero-thread evidence from the
/// primitive composition and runs no body; `.unbound` means the calling
/// host thread owned no machine binding and neither primitive state nor
/// the body was touched.
public enum HostedBlockingScopedWordPublicationResult<R: ~Copyable>: ~Copyable {
  case enqueued(R)
  case timeout(R)
  case cancelled(R)
  case full(R)
  case closed(R)
  case invalid
  case unbound
}

/// Result of a scoped current-thread bounded-word-queue consumption
/// section. `.value` pairs the body result with the exact consumed word;
/// the admission cases preserve the advanced composition's evidence and run
/// no body. `.unbound` means the calling host thread owned no machine
/// binding and neither primitive state nor the body was touched.
public enum HostedBlockingScopedWordConsumptionResult<R: ~Copyable>: ~Copyable {
  case value(R, word: UInt64)
  case timeout
  case cancelled
  case full
  case closed
  case invalid
  case unbound
}

extension HostedBoundedWordQueue {
  /// Run `body` as the work whose completion publishes `word` through the
  /// calling thread's machine binding. The identity is resolved once at
  /// entry; publication, parking, direct transfer and timeout/cancellation
  /// resolution are the advanced scoped composition's unchanged. `.unbound`
  /// runs neither body nor publication.
  public func withPublicationCurrentThreadBlocking<R: ~Copyable>(
    word: UInt64,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedWordPublicationResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try queue.withPublicationBlocking(
      word: word, thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &boundary, body)
    {
    case .enqueued(let value): return .enqueued(value)
    case .timeout(let value): return .timeout(value)
    case .cancelled(let value): return .cancelled(value)
    case .full(let value): return .full(value)
    case .closed(let value): return .closed(value)
    case .invalid: return .invalid
    }
  }

  /// Interrupt-safe form of `withPublicationCurrentThreadBlocking`. The
  /// mask/restore pair remains scoped to primitive accounting-gate
  /// sections; neither the scheduler park nor the caller body is masked.
  public func withPublicationCurrentThreadBlockingInterrupts<R: ~Copyable>(
    word: UInt64,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedWordPublicationResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try queue.withPublicationBlockingInterrupts(
      word: word, thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &boundary,
      mask: mask, restore: restore, body)
    {
    case .enqueued(let value): return .enqueued(value)
    case .timeout(let value): return .timeout(value)
    case .cancelled(let value): return .cancelled(value)
    case .full(let value): return .full(value)
    case .closed(let value): return .closed(value)
    case .invalid: return .invalid
    }
  }

  /// Consume exactly one word through the calling thread's machine binding
  /// and run `body` once with it. The identity is resolved once at entry;
  /// exactly-once consumption, frozen wake evidence and timeout/cancellation
  /// resolution are the advanced scoped composition's unchanged. `.unbound`
  /// runs neither consumption nor body.
  public func withConsumptionCurrentThreadBlocking<R: ~Copyable>(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    _ body: (UInt64) throws -> R
  ) rethrows -> HostedBlockingScopedWordConsumptionResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try queue.withConsumptionBlocking(
      thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &boundary, body)
    {
    case .value(let value, let word): return .value(value, word: word)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .closed: return .closed
    case .invalid: return .invalid
    }
  }

  /// Interrupt-safe form of `withConsumptionCurrentThreadBlocking`. The
  /// mask/restore pair remains scoped to primitive accounting-gate
  /// sections; neither the scheduler park nor the caller body is masked.
  public func withConsumptionCurrentThreadBlockingInterrupts<R: ~Copyable>(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: (UInt64) throws -> R
  ) rethrows -> HostedBlockingScopedWordConsumptionResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try queue.withConsumptionBlockingInterrupts(
      thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &boundary,
      mask: mask, restore: restore, body)
    {
    case .value(let value, let word): return .value(value, word: word)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .closed: return .closed
    case .invalid: return .invalid
    }
  }
}

/// Result of a scoped current-thread wait-queue observation section.
/// `.woken` pairs the body result with the exact completed wake; the other
/// advanced cases preserve admission evidence and run no body. `.unbound`
/// means the calling host thread owned no machine binding and neither
/// primitive state nor the body was touched.
public enum HostedBlockingScopedWaitResult<R: ~Copyable>: ~Copyable {
  case woken(R)
  case excluded
  case timeout
  case cancelled
  case full
  case invalid
  case unbound
}

/// Result of a scoped current-thread edge-wait observation section.
/// `.satisfied` pairs the body result with the frozen publication snapshot
/// whose exactly-once owner consumption completed before the body ran. The
/// other advanced cases preserve admission or machine-contract evidence and
/// run no body. `.unbound` means the calling host thread owned no machine
/// binding and neither primitive state nor the body was touched.
public enum HostedBlockingScopedEdgeWaitResult<R: ~Copyable>: ~Copyable {
  case satisfied(R, snapshot: UInt64)
  case timeout
  case cancelled
  case full
  case invalid
  case unbound
}

/// Result of a scoped current-thread permanent-completion observation
/// section. `.complete` pairs the body result with exact completion
/// evidence; the other advanced cases preserve admission evidence and run
/// no body. `.unbound` means the calling host thread owned no machine
/// binding and neither primitive state nor the body was touched.
public enum HostedBlockingScopedCompletionWaitResult<R: ~Copyable>: ~Copyable {
  case complete(R)
  case timeout
  case cancelled
  case full
  case invalid
  case unbound
}

/// Result of a scoped current-thread thread-park observation section.
/// `.notified` pairs the body result with exact unpark evidence whose token
/// and owner-side edge consumption completed before the body ran. The other
/// advanced cases preserve admission or machine-contract evidence and run no
/// body. `.unbound` means the calling host thread owned no machine binding
/// and neither primitive state nor the body was touched.
public enum HostedBlockingScopedThreadParkResult<R: ~Copyable>: ~Copyable {
  case notified(R)
  case timeout
  case cancelled
  case full
  case invalid
  case unbound
}

extension HostedCompletion {
  /// Complete one blocking completion wait through the calling thread's
  /// machine binding and run `body` once only after exact completion
  /// evidence. The identity is resolved once at entry; timeout,
  /// cancellation, capacity and invalid evidence run no body, while
  /// `.unbound` touches neither the completion nor the body.
  public func withWaitCurrentThreadBlocking<R: ~Copyable>(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedCompletionWaitResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try completion.withWaitBlocking(
      pause: pause, thread: thread, context: context,
      deadline: deadline, machine: &boundary, body)
    {
    case .complete(let value): return .complete(value)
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
  ) rethrows -> HostedBlockingScopedCompletionWaitResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try completion.withWaitBlockingInterrupts(
      pause: pause, thread: thread, context: context,
      deadline: deadline, machine: &boundary,
      mask: mask, restore: restore, body)
    {
    case .complete(let value): return .complete(value)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }
}

extension HostedWaitQueue {
  /// Complete one blocking wait through the calling thread's machine
  /// binding and run `body` once only after the exact wake edge wins. The
  /// identity is resolved once at entry; timeout, cancellation, capacity
  /// and invalid evidence run no body, while `.unbound` touches neither the
  /// queue nor the body.
  public func withWaitCurrentThreadBlocking<R: ~Copyable>(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedWaitResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try queue.withWaitBlocking(
      pause: pause, thread: thread, context: context,
      deadline: deadline, machine: &boundary, body)
    {
    case .woken(let value): return .woken(value)
    case .excluded: return .excluded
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
  ) rethrows -> HostedBlockingScopedWaitResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try queue.withWaitBlockingInterrupts(
      pause: pause, thread: thread, context: context,
      deadline: deadline, machine: &boundary,
      mask: mask, restore: restore, body)
    {
    case .woken(let value): return .woken(value)
    case .excluded: return .excluded
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Complete one blocking wait through the calling thread's machine
  /// binding with the exclusion predicate sampled atomically beside queue
  /// insertion, then run `body` once only after the exact wake edge wins.
  /// `.excluded`, timeout, cancellation, capacity and invalid evidence run
  /// no body; `.unbound` touches neither the queue nor the body.
  public func withWaitUnlessCurrentThreadBlocking<R: ~Copyable>(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    exclude: () -> Bool,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedWaitResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try queue.withWaitUnlessBlocking(
      pause: pause, thread: thread, context: context,
      deadline: deadline, machine: &boundary, exclude: exclude, body)
    {
    case .woken(let value): return .woken(value)
    case .excluded: return .excluded
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Interrupt-safe form of `withWaitUnlessCurrentThreadBlocking`. The
  /// predicate remains inside the primitive's masked insertion edge, while
  /// the host park and caller body remain outside the architecture mask.
  public func withWaitUnlessCurrentThreadBlockingInterrupts<R: ~Copyable>(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    exclude: () -> Bool,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedWaitResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try queue.withWaitUnlessBlockingInterrupts(
      pause: pause, thread: thread, context: context,
      deadline: deadline, machine: &boundary,
      mask: mask, restore: restore, exclude: exclude, body)
    {
    case .woken(let value): return .woken(value)
    case .excluded: return .excluded
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }
}

extension HostedEdgeWaitQueue {
  /// Complete one edge wait through the calling thread's machine binding
  /// and run `body` once with the frozen snapshot only after exact
  /// satisfaction and owner-side consumption. `.unbound` touches neither
  /// the queue nor the body; every advanced refusal runs no body.
  public func withWaitCurrentThreadBlocking<R: ~Copyable>(
    context: UInt64,
    selector: UInt64 = 0,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    sample: () -> UInt64?,
    _ body: (UInt64) throws -> R
  ) rethrows -> HostedBlockingScopedEdgeWaitResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try queue.withWaitBlocking(
      pause: pause, thread: thread, context: context, selector: selector,
      deadline: deadline, machine: &boundary, sample: sample, body)
    {
    case .satisfied(let value, let snapshot):
      return .satisfied(value, snapshot: snapshot)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Interrupt-safe form of `withWaitCurrentThreadBlocking`. Primitive
  /// admission, wake consumption and cancellation remain masked; the host
  /// park and caller body remain outside the architecture mask.
  public func withWaitCurrentThreadBlockingInterrupts<R: ~Copyable>(
    context: UInt64,
    selector: UInt64 = 0,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    sample: () -> UInt64?,
    _ body: (UInt64) throws -> R
  ) rethrows -> HostedBlockingScopedEdgeWaitResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try queue.withWaitBlockingInterrupts(
      pause: pause, thread: thread, context: context, selector: selector,
      deadline: deadline, machine: &boundary,
      mask: mask, restore: restore, sample: sample, body)
    {
    case .satisfied(let value, let snapshot):
      return .satisfied(value, snapshot: snapshot)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Complete one timed edge wait through the calling thread's machine
  /// binding and run `body` once with the frozen snapshot only after exact
  /// satisfaction and owner-side consumption. The primitive retains the
  /// pre-commit clock edge and the machine retains the post-commit deadline;
  /// `.unbound` touches neither the queue nor the body.
  public func withTimedWaitCurrentThreadBlocking<R: ~Copyable>(
    context: UInt64,
    selector: UInt64 = 0,
    pause: () -> Void = {},
    deadline: UInt64,
    machine: HostedBlockingMachine,
    now: () -> UInt64,
    sample: () -> UInt64?,
    _ body: (UInt64) throws -> R
  ) rethrows -> HostedBlockingScopedEdgeWaitResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try queue.withTimedWaitBlocking(
      pause: pause, thread: thread, context: context, selector: selector,
      deadline: deadline, machine: &boundary,
      now: now, sample: sample, body)
    {
    case .satisfied(let value, let snapshot):
      return .satisfied(value, snapshot: snapshot)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  /// Interrupt-safe form of `withTimedWaitCurrentThreadBlocking`. Timed
  /// admission, owner-side consumption and cancellation remain inside the
  /// primitive's masked edges; the host park and caller body are unmasked.
  public func withTimedWaitCurrentThreadBlockingInterrupts<R: ~Copyable>(
    context: UInt64,
    selector: UInt64 = 0,
    pause: () -> Void = {},
    deadline: UInt64,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    now: () -> UInt64,
    sample: () -> UInt64?,
    _ body: (UInt64) throws -> R
  ) rethrows -> HostedBlockingScopedEdgeWaitResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try queue.withTimedWaitBlockingInterrupts(
      pause: pause, thread: thread, context: context, selector: selector,
      deadline: deadline, machine: &boundary,
      mask: mask, restore: restore, now: now, sample: sample, body)
    {
    case .satisfied(let value, let snapshot):
      return .satisfied(value, snapshot: snapshot)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }
}
