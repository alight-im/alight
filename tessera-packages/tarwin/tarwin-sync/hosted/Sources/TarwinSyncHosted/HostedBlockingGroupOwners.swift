import TarwinSync
import TarwinSyncAdvanced

/// Result of a scoped current-thread mutex/condition predicate section.
/// `.completed` means the bound identity acquired the mutex, established the
/// predicate while owned, ran the body once while still owned and released
/// the exact ownership before the result or error escaped. The acquisition,
/// condition and reacquisition cases preserve the primitive
/// composition's exact evidence; `.unbound` means the calling host thread
/// owned no machine binding and neither primitive state, predicate nor body
/// was touched.
public enum HostedBlockingScopedConditionResult<R: ~Copyable>: ~Copyable {
  case completed(R, satisfaction: BlockingScopedConditionSatisfaction)
  case acquireTimeout
  case acquireCancelled
  case acquireFull
  case invalid
  case conditionTimeout
  case conditionCancelled
  case conditionFull
  case reacquireFailed(ConditionWaitOutcome, BlockingAcquireEnd)
  case unbound
}

/// Result of a scoped current-thread condition signal or broadcast
/// publication section. `.woken` pairs the body result with the exact FIFO
/// count the deferred publication released; zero is the complete empty
/// publication, not an error. `.invalid` is the advanced composition's
/// upfront non-owner refusal and runs no body. `.unbound` means the calling
/// host thread owned no machine binding and neither primitive state nor the
/// body was touched.
public enum HostedBlockingScopedConditionSignalResult<R: ~Copyable>: ~Copyable {
  case woken(R, count: UInt32)
  case invalid
  case unbound
}

/// Result of a scoped current-thread dynamic-phase arrival section.
/// `.released`, `.timeout`, `.cancelled`, `.alreadyArrived`, `.full` and
/// `.invalidRegistration` preserve the advanced composition's exact evidence
/// together with the body result. `.invalid` is upfront zero-thread or
/// dead-registration refusal from the primitive composition and runs no
/// body; `.unbound` means the calling host thread owned no machine binding
/// and neither primitive state nor the body was touched.
public enum HostedBlockingScopedPhaserArrivalResult<R: ~Copyable>: ~Copyable {
  case released(R)
  case timeout(R)
  case cancelled(R)
  case alreadyArrived(R)
  case full(R)
  case invalidRegistration(R)
  case invalid
  case unbound
}

/// Result of a scoped current-thread work-group drain observation section.
/// `.inactive` pairs the body result with exact zero-transition evidence;
/// the other advanced cases preserve admission evidence and run no body.
/// `.unbound` means the calling host thread owned no machine binding and
/// neither primitive state nor the body was touched.
public enum HostedBlockingScopedWorkGroupWaitResult<R: ~Copyable>: ~Copyable {
  case inactive(R)
  case timeout
  case cancelled
  case full
  case invalid
  case unbound
}

/// Current-thread blocking forms of the hosted exactly-once cell, condition
/// variable, phase barrier and work group.
///
/// Every operation resolves the kernel-thread identity from the machine's
/// own host-thread-lifetime binding at entry, exactly as the sleeping-lock
/// forms do, so the exact identity a park, a wake match or a cancellation
/// carries can never disagree with the binding the calling execution context
/// actually owns. Nil means the calling host thread has no live machine
/// binding; in that case the form answers before touching primitive state.
///
/// The identity is a snapshot taken once per operation: a concurrent unbind
/// cannot redirect an admission already in flight, and the machine's own
/// table-presence rule already refuses unbinding while the thread it names
/// is present in a parking table. Direct primitive use with explicit thread
/// identifiers remains possible beside these forms, exactly as direct
/// primitive use remains beside every other hosted binding convenience.
extension HostedOnce {
  /// Begin initialization through the calling thread's machine binding,
  /// sleeping behind the current executor when needed. Completion and
  /// execution handoff remain the primitive's grant edges; only the thread
  /// identity is supplied by the binding.
  public func beginCurrentThreadBlocking(
    context: UInt64,
    precedence: UInt32,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine
  ) -> BlockingOnceEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return once.beginBlocking(
      thread: thread, context: context, precedence: precedence,
      pause: pause, deadline: deadline, machine: &boundary)
  }

  /// Interrupt-safe form of `beginCurrentThreadBlocking`. Masking and
  /// restoration wrap exactly the once state-gate critical sections of
  /// admission and post-park cancellation resolution; the scheduler park
  /// itself remains outside the mask.
  public func beginCurrentThreadBlockingInterrupts(
    context: UInt64,
    precedence: UInt32,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingOnceEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return once.beginBlockingInterrupts(
      thread: thread, context: context, precedence: precedence,
      pause: pause, deadline: deadline, machine: &boundary,
      mask: mask, restore: restore)
  }

  /// Publish completion through the calling thread's machine binding,
  /// routing every frozen wake to the machine. The executor identity check
  /// remains the primitive's; the binding supplies the exact identity the
  /// executor was admitted under.
  public func finishCurrentThreadBlocking(
    pause: () -> Void = {},
    machine: HostedBlockingMachine
  ) -> OnceFinishResult? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return once.finishBlocking(thread: thread, pause: pause, machine: &boundary)
  }

  /// Interrupt-safe form of `finishCurrentThreadBlocking`.
  public func finishCurrentThreadBlockingInterrupts(
    pause: () -> Void = {},
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> OnceFinishResult? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return once.finishBlockingInterrupts(
      thread: thread, pause: pause, machine: &boundary,
      mask: mask, restore: restore)
  }

  /// Abandon a retryable attempt through the calling thread's machine
  /// binding. If this hands execution to a waiter, the machine publishes the
  /// returned wake evidence for that exact thread, unchanged from the
  /// primitive composition.
  public func abandonCurrentThreadBlocking(
    pause: () -> Void = {},
    machine: HostedBlockingMachine
  ) -> OnceAbandonResult? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return once.abandonBlocking(thread: thread, pause: pause, machine: &boundary)
  }

  /// Interrupt-safe form of `abandonCurrentThreadBlocking`.
  public func abandonCurrentThreadBlockingInterrupts(
    pause: () -> Void = {},
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> OnceAbandonResult? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return once.abandonBlockingInterrupts(
      thread: thread, pause: pause, machine: &boundary,
      mask: mask, restore: restore)
  }

  /// Execute one scoped initialization attempt through the calling thread's
  /// machine binding. The primitive composition preserves immediate executor,
  /// inherited executor, completion observer, timeout, cancellation,
  /// capacity and identity evidence exactly; nil is answered before touching
  /// once state when this host thread owns no binding. A normal body return
  /// publishes permanent completion before `.executed` escapes, while a throw
  /// first publishes retryable abandonment and then rethrows unchanged.
  public func executeCurrentThreadBlocking(
    context: UInt64,
    precedence: UInt32,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    _ body: () throws -> Void
  ) rethrows -> BlockingOnceExecutionResult? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return try once.executeBlocking(
      thread: thread, context: context, precedence: precedence,
      pause: pause, deadline: deadline, machine: &boundary, body)
  }

  /// Interrupt-safe form of `executeCurrentThreadBlocking`. The once state
  /// mutations are masked exactly as in the primitive composition; the host
  /// park and arbitrary initialization body remain outside the architecture
  /// mask. Nil binding evidence is still produced before any state access.
  public func executeCurrentThreadBlockingInterrupts(
    context: UInt64,
    precedence: UInt32,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> Void
  ) rethrows -> BlockingOnceExecutionResult? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return try once.executeBlockingInterrupts(
      thread: thread, context: context, precedence: precedence,
      pause: pause, deadline: deadline, machine: &boundary,
      mask: mask, restore: restore, body)
  }

  /// Execute one scoped initialization attempt through the calling thread's
  /// machine binding only when executor admission is immediately available.
  /// The primitive composition preserves complete, running and invalid
  /// evidence exactly, manufactures no waiter behind a running executor and
  /// never parks this caller. Nil is answered before touching once state
  /// when this host thread owns no binding. A normal body return publishes
  /// permanent completion through the machine before `.executed` escapes,
  /// while a throw first publishes retryable abandonment through the same
  /// machine and then rethrows unchanged.
  public func tryExecuteCurrentThreadBlocking(
    context: UInt64,
    precedence: UInt32,
    pause: () -> Void = {},
    machine: HostedBlockingMachine,
    _ body: () throws -> Void
  ) rethrows -> BlockingOnceTryExecutionResult? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return try once.tryExecuteBlocking(
      thread: thread, context: context, precedence: precedence,
      pause: pause, machine: &boundary, body)
  }

  /// Interrupt-safe form of `tryExecuteCurrentThreadBlocking`. Admission,
  /// completion and abandonment remain independent masked primitive edges;
  /// there is no park and the arbitrary initialization body is unmasked. Nil
  /// binding evidence is still produced before any state access.
  public func tryExecuteCurrentThreadBlockingInterrupts(
    context: UInt64,
    precedence: UInt32,
    pause: () -> Void = {},
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> Void
  ) rethrows -> BlockingOnceTryExecutionResult? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return try once.tryExecuteBlockingInterrupts(
      thread: thread, context: context, precedence: precedence,
      pause: pause, machine: &boundary,
      mask: mask, restore: restore, body)
  }
}

extension HostedCondition {
  /// Queue-before-release condition wait through the calling thread's
  /// machine binding. Mutex custody transfer, exact-ticket parking,
  /// timeout/cancellation resolution and reacquisition are the primitive
  /// composition's unchanged; only the thread identity is supplied by the
  /// binding. The caller must enter with `mutex` owned by the calling
  /// thread, exactly as in the primitive contract.
  public func waitCurrentThreadBlocking(
    mutex: HostedMutex,
    context: UInt64,
    precedence: UInt32,
    ownerRunning: Bool,
    pause: () -> Void = {},
    queuePause: () -> Void = {},
    deadline: UInt64 = .max,
    reacquireDeadline: UInt64 = .max,
    machine: HostedBlockingMachine
  ) -> ConditionWaitEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return condition.waitBlocking(
      mutex: mutex.mutex, thread: thread, context: context,
      precedence: precedence, ownerRunning: ownerRunning,
      pause: pause, queuePause: queuePause,
      deadline: deadline, reacquireDeadline: reacquireDeadline,
      machine: &boundary)
  }

  /// Interrupt-safe form of `waitCurrentThreadBlocking`. Queue admission,
  /// cancellation and mutex gate operations are individually masked; the
  /// scheduler park and every adaptive spin remain outside the architecture
  /// mask, exactly as in the primitive composition.
  public func waitCurrentThreadBlockingInterrupts(
    mutex: HostedMutex,
    context: UInt64,
    precedence: UInt32,
    ownerRunning: Bool,
    pause: () -> Void = {},
    queuePause: () -> Void = {},
    deadline: UInt64 = .max,
    reacquireDeadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> ConditionWaitEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return condition.waitBlockingInterrupts(
      mutex: mutex.mutex, thread: thread, context: context,
      precedence: precedence, ownerRunning: ownerRunning,
      pause: pause, queuePause: queuePause,
      deadline: deadline, reacquireDeadline: reacquireDeadline,
      machine: &boundary, mask: mask, restore: restore)
  }

  /// Blocking predicate wait through the calling thread's machine binding.
  /// The predicate is evaluated only while the caller owns the mutex, and a
  /// signalled wakeup that does not establish it waits again, exactly as in
  /// the primitive composition.
  public func waitCurrentThreadBlockingUntil(
    mutex: HostedMutex,
    context: UInt64,
    precedence: UInt32,
    ownerRunning: Bool,
    pause: () -> Void = {},
    queuePause: () -> Void = {},
    deadline: UInt64 = .max,
    reacquireDeadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    until predicate: () -> Bool
  ) -> ConditionWaitEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return condition.waitBlockingUntil(
      mutex: mutex.mutex, thread: thread, context: context,
      precedence: precedence, ownerRunning: ownerRunning,
      pause: pause, queuePause: queuePause,
      deadline: deadline, reacquireDeadline: reacquireDeadline,
      machine: &boundary, until: predicate)
  }

  /// Interrupt-safe form of `waitCurrentThreadBlockingUntil`. Predicate
  /// evaluation stays outside every architecture mask because it is user
  /// condition code, not primitive gate surgery.
  public func waitCurrentThreadBlockingUntilInterrupts(
    mutex: HostedMutex,
    context: UInt64,
    precedence: UInt32,
    ownerRunning: Bool,
    pause: () -> Void = {},
    queuePause: () -> Void = {},
    deadline: UInt64 = .max,
    reacquireDeadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    until predicate: () -> Bool
  ) -> ConditionWaitEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return condition.waitBlockingUntilInterrupts(
      mutex: mutex.mutex, thread: thread, context: context,
      precedence: precedence, ownerRunning: ownerRunning,
      pause: pause, queuePause: queuePause,
      deadline: deadline, reacquireDeadline: reacquireDeadline,
      machine: &boundary, mask: mask, restore: restore, until: predicate)
  }

  /// Acquire the associated mutex as the calling thread's bound identity,
  /// wait until `predicate` holds, run `body` inside that ownership and
  /// release it across normal or throwing return. The primitive composition's
  /// hidden initial acquisition, queue-before-release wait, reacquisition and
  /// deferred release are unchanged; the binding supplies only the exact
  /// thread identity. `.unbound` runs neither primitive state access,
  /// predicate nor body.
  public func withMutexCurrentThreadBlockingUntil<R: ~Copyable>(
    mutex: HostedMutex,
    context: UInt64,
    precedence: UInt32,
    ownerRunning: Bool,
    pause: () -> Void = {},
    queuePause: () -> Void = {},
    acquireDeadline: UInt64 = .max,
    deadline: UInt64 = .max,
    reacquireDeadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    until predicate: () -> Bool,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedConditionResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try condition.withMutexBlockingUntil(
      mutex: mutex.mutex, thread: thread, context: context,
      precedence: precedence, ownerRunning: ownerRunning,
      pause: pause, queuePause: queuePause,
      acquireDeadline: acquireDeadline, deadline: deadline,
      reacquireDeadline: reacquireDeadline,
      machine: &boundary, until: predicate, body)
    {
    case .completed(let value, satisfaction: let satisfaction):
      return .completed(value, satisfaction: satisfaction)
    case .acquireTimeout:
      return .acquireTimeout
    case .acquireCancelled:
      return .acquireCancelled
    case .acquireFull:
      return .acquireFull
    case .invalid:
      return .invalid
    case .conditionTimeout:
      return .conditionTimeout
    case .conditionCancelled:
      return .conditionCancelled
    case .conditionFull:
      return .conditionFull
    case .reacquireFailed(let outcome, let acquisition):
      return .reacquireFailed(outcome, acquisition)
    }
  }

  /// Interrupt-safe form of `withMutexCurrentThreadBlockingUntil`. Primitive
  /// state edges keep the exact mask/restore pairing of the advanced scoped
  /// composition; host parking, predicate evaluation and the body are outside
  /// every architecture mask.
  public func withMutexCurrentThreadBlockingUntilInterrupts<R: ~Copyable>(
    mutex: HostedMutex,
    context: UInt64,
    precedence: UInt32,
    ownerRunning: Bool,
    pause: () -> Void = {},
    queuePause: () -> Void = {},
    acquireDeadline: UInt64 = .max,
    deadline: UInt64 = .max,
    reacquireDeadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    until predicate: () -> Bool,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedConditionResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try condition.withMutexBlockingUntilInterrupts(
      mutex: mutex.mutex, thread: thread, context: context,
      precedence: precedence, ownerRunning: ownerRunning,
      pause: pause, queuePause: queuePause,
      acquireDeadline: acquireDeadline, deadline: deadline,
      reacquireDeadline: reacquireDeadline,
      machine: &boundary, mask: mask, restore: restore,
      until: predicate, body)
    {
    case .completed(let value, satisfaction: let satisfaction):
      return .completed(value, satisfaction: satisfaction)
    case .acquireTimeout:
      return .acquireTimeout
    case .acquireCancelled:
      return .acquireCancelled
    case .acquireFull:
      return .acquireFull
    case .invalid:
      return .invalid
    case .conditionTimeout:
      return .conditionTimeout
    case .conditionCancelled:
      return .conditionCancelled
    case .conditionFull:
      return .conditionFull
    case .reacquireFailed(let outcome, let acquisition):
      return .reacquireFailed(outcome, acquisition)
    }
  }

  /// Mutex-validated signal through the calling thread's machine binding.
  /// The ownership validation and exact FIFO wake are the primitive's; the
  /// binding supplies the identity the validation is checked against.
  public func signalCurrentThreadBlocking(
    pause: () -> Void = {},
    mutex: HostedMutex,
    machine: HostedBlockingMachine
  ) -> ConditionSignalResult? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return condition.signalBlocking(
      pause: pause, mutex: mutex.mutex, thread: thread, machine: &boundary)
  }

  /// Interrupt-safe form of `signalCurrentThreadBlocking`.
  public func signalCurrentThreadBlockingInterrupts(
    pause: () -> Void = {},
    mutex: HostedMutex,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> ConditionSignalResult? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return condition.signalBlockingInterrupts(
      pause: pause, mutex: mutex.mutex, thread: thread, machine: &boundary,
      mask: mask, restore: restore)
  }

  /// Mutex-validated broadcast through the calling thread's machine
  /// binding, waking every currently queued waiter in FIFO order.
  public func broadcastCurrentThreadBlocking(
    pause: () -> Void = {},
    mutex: HostedMutex,
    machine: HostedBlockingMachine
  ) -> ConditionSignalResult? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return condition.broadcastBlocking(
      pause: pause, mutex: mutex.mutex, thread: thread, machine: &boundary)
  }

  /// Interrupt-safe form of `broadcastCurrentThreadBlocking`.
  public func broadcastCurrentThreadBlockingInterrupts(
    pause: () -> Void = {},
    mutex: HostedMutex,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> ConditionSignalResult? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return condition.broadcastBlockingInterrupts(
      pause: pause, mutex: mutex.mutex, thread: thread, machine: &boundary,
      mask: mask, restore: restore)
  }

  /// Run `body` as the producing work whose completion signals the oldest
  /// condition waiter, then perform exactly that publication through the
  /// advanced scoped composition before the result or error escapes. The
  /// bound identity is resolved once at entry and is the identity whose
  /// mutex ownership the publication validates. `.unbound` performs no
  /// primitive-state access and runs no body; `.invalid` is the advanced
  /// composition's upfront proof that the bound identity does not own the
  /// mutex. The caller must retain that ownership continuously across the
  /// body, exactly as in the advanced scope.
  public func withSignalCurrentThreadBlocking<R: ~Copyable>(
    pause: () -> Void = {},
    mutex: HostedMutex,
    machine: HostedBlockingMachine,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedConditionSignalResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try condition.withSignalBlocking(
      pause: pause, mutex: mutex.mutex, thread: thread,
      machine: &boundary, body)
    {
    case .woken(let value, count: let count):
      return .woken(value, count: count)
    case .invalid:
      return .invalid
    }
  }

  /// Interrupt-safe form of `withSignalCurrentThreadBlocking`. The exact
  /// mask/restore pairing is the advanced composition's: only the deferred
  /// queue-gated publication is masked, never the arbitrary producing body.
  public func withSignalCurrentThreadBlockingInterrupts<R: ~Copyable>(
    pause: () -> Void = {},
    mutex: HostedMutex,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedConditionSignalResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try condition.withSignalBlockingInterrupts(
      pause: pause, mutex: mutex.mutex, thread: thread,
      machine: &boundary, mask: mask, restore: restore, body)
    {
    case .woken(let value, count: let count):
      return .woken(value, count: count)
    case .invalid:
      return .invalid
    }
  }

  /// Run `body` as the producing work whose completion broadcasts to every
  /// currently queued condition waiter in FIFO order, then perform exactly
  /// that publication before the result or error escapes. Binding refusal,
  /// ownership refusal, empty-generation zero evidence and the continuous
  /// mutex-ownership contract are exactly those of
  /// `withSignalCurrentThreadBlocking`.
  public func withBroadcastCurrentThreadBlocking<R: ~Copyable>(
    pause: () -> Void = {},
    mutex: HostedMutex,
    machine: HostedBlockingMachine,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedConditionSignalResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try condition.withBroadcastBlocking(
      pause: pause, mutex: mutex.mutex, thread: thread,
      machine: &boundary, body)
    {
    case .woken(let value, count: let count):
      return .woken(value, count: count)
    case .invalid:
      return .invalid
    }
  }

  /// Interrupt-safe form of `withBroadcastCurrentThreadBlocking`. The exact
  /// mask/restore pairing is the advanced composition's: only the deferred
  /// queue-gated generation drain is masked, never the arbitrary producing
  /// body.
  public func withBroadcastCurrentThreadBlockingInterrupts<R: ~Copyable>(
    pause: () -> Void = {},
    mutex: HostedMutex,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedConditionSignalResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try condition.withBroadcastBlockingInterrupts(
      pause: pause, mutex: mutex.mutex, thread: thread,
      machine: &boundary, mask: mask, restore: restore, body)
    {
    case .woken(let value, count: let count):
      return .woken(value, count: count)
    case .invalid:
      return .invalid
    }
  }
}

extension HostedPhaser {
  /// Arrive-and-block through the calling thread's machine binding. Phase
  /// completion, exact FIFO release publication and timeout/cancellation
  /// resolution are the primitive composition's unchanged; only the thread
  /// identity is supplied by the binding.
  public func arriveCurrentThreadBlocking(
    _ registration: PhaserRegistration,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine
  ) -> BlockingPhaserEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return phaser.arriveBlocking(
      registration, thread: thread, context: context,
      pause: pause, deadline: deadline, machine: &boundary)
  }

  /// Interrupt-safe form of `arriveCurrentThreadBlocking`. Masking and
  /// restoration wrap only generation-gate critical sections; the scheduler
  /// park itself remains unmasked thread-context work.
  public func arriveCurrentThreadBlockingInterrupts(
    _ registration: PhaserRegistration,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingPhaserEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return phaser.arriveBlockingInterrupts(
      registration, thread: thread, context: context,
      pause: pause, deadline: deadline, machine: &boundary,
      mask: mask, restore: restore)
  }

  /// Run `body` as the phase work of the calling thread's registered party,
  /// then arrive and resolve the generation wait through the advanced scoped
  /// composition. The bound identity is resolved once at entry; `.unbound`
  /// performs no state access and runs no body. Normal completion preserves
  /// whether the party was released, its arrival was retracted by timeout or
  /// cancellation, the arrival was a never-counted duplicate, or retirement
  /// won the race against the arrival edge — each paired with the body
  /// result. `.invalid` is the advanced composition's upfront zero-thread or
  /// dead-registration refusal and runs no body.
  public func withArrivalCurrentThreadBlocking<R: ~Copyable>(
    _ registration: PhaserRegistration,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedPhaserArrivalResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try phaser.withArrivalBlocking(
      registration, thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &boundary, body)
    {
    case .released(let value): return .released(value)
    case .timeout(let value): return .timeout(value)
    case .cancelled(let value): return .cancelled(value)
    case .alreadyArrived(let value): return .alreadyArrived(value)
    case .full(let value): return .full(value)
    case .invalidRegistration(let value): return .invalidRegistration(value)
    case .invalid: return .invalid
    }
  }

  /// Interrupt-safe form of `withArrivalCurrentThreadBlocking`. Entry
  /// validation, primitive arrival and retraction edges keep their exact
  /// mask/restore pairing; host parking and the body remain outside the
  /// architecture mask.
  public func withArrivalCurrentThreadBlockingInterrupts<R: ~Copyable>(
    _ registration: PhaserRegistration,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedPhaserArrivalResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try phaser.withArrivalBlockingInterrupts(
      registration, thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &boundary,
      mask: mask, restore: restore, body)
    {
    case .released(let value): return .released(value)
    case .timeout(let value): return .timeout(value)
    case .cancelled(let value): return .cancelled(value)
    case .alreadyArrived(let value): return .alreadyArrived(value)
    case .full(let value): return .full(value)
    case .invalidRegistration(let value): return .invalidRegistration(value)
    case .invalid: return .invalid
    }
  }
}

extension HostedWorkGroup {
  /// Wait for the drain edge through the calling thread's machine binding.
  /// The zero transition's exact ticket removal, FIFO release publication
  /// and timeout/cancellation resolution are the primitive composition's
  /// unchanged; only the thread identity is supplied by the binding.
  public func waitCurrentThreadBlocking(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine
  ) -> BlockingWorkGroupEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return group.waitBlocking(
      thread: thread, context: context,
      pause: pause, deadline: deadline, machine: &boundary)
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
  ) -> BlockingWorkGroupEnd? {
    guard let thread = machine.currentBoundThread() else { return nil }
    var boundary = machine
    return group.waitBlockingInterrupts(
      thread: thread, context: context,
      pause: pause, deadline: deadline, machine: &boundary,
      mask: mask, restore: restore)
  }

  /// Complete one blocking drain wait through the calling thread's machine
  /// binding and run `body` once only after exact zero-transition evidence.
  /// The identity is resolved once at entry; timeout, cancellation,
  /// capacity and invalid evidence run no body, while `.unbound` touches
  /// neither the work group nor the body.
  public func withWaitCurrentThreadBlocking<R: ~Copyable>(
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: HostedBlockingMachine,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedWorkGroupWaitResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try group.withWaitBlocking(
      thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &boundary, body)
    {
    case .inactive(let value): return .inactive(value)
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
  ) rethrows -> HostedBlockingScopedWorkGroupWaitResult<R> {
    guard let thread = machine.currentBoundThread() else { return .unbound }
    var boundary = machine
    switch try group.withWaitBlockingInterrupts(
      thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &boundary,
      mask: mask, restore: restore, body)
    {
    case .inactive(let value): return .inactive(value)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .full: return .full
    case .invalid: return .invalid
    }
  }
}
