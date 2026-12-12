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
/// completion publication, unpark publication, batch publication and close —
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
