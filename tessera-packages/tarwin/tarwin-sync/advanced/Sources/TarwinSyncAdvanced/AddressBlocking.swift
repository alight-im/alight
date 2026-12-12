import TarwinSync

/// Completion of a blocking physical-address wait.
public enum BlockingAddressWaitEnd: Equatable, Sendable {
  /// The address wake edge won. This includes the race in which timeout or
  /// cancellation resumed the caller after the queue had already published
  /// the exact ticket as ready.
  case woken
  /// The monotonic deadline won, or had already expired while admission held
  /// the bucket gate, and no waiter remained committed.
  case timeout
  /// Scheduler cancellation won and removed the exact ticket.
  case cancelled
  /// The pinned word did not equal the expected value, the sleeper slot was
  /// already occupied, or the slot's serial evidence was exhausted.
  case badState
  /// The pinned-word load faulted during the atomic admission edge.
  case fault
  /// The address, width, expected value, owner evidence or slot was invalid.
  case invalid
}

/// Completion of a blocking synchronous-object wait.
public enum BlockingObjectWaitEnd: Equatable, Sendable {
  /// The object signal edge won. The word is either the level sample that
  /// made admission return without parking or the frozen publication word of
  /// the exact wake, never a later racier object sample.
  case signaled(UInt32)
  case timeout
  case cancelled
  case badState
  case fault
  case invalid
  /// Defensive corruption evidence: the primitive proved the object wake won
  /// but no frozen signal snapshot remained for the exact ticket. Correct
  /// `AddressQueue` state makes this unreachable; it is distinct rather than
  /// silently substituting a later object sample.
  case missingWakeEvidence
}

/// Result of a scoped physical-address wake publication section. The body is
/// the work whose completion publishes one FIFO wake of up to `count`
/// waiters on the exact key; it runs exactly once whenever the key is valid.
/// On normal return the body result is paired with the exact count of
/// woken waiters whose ready edges reached the scheduler machine before the
/// result escaped. `.invalid` is upfront refusal: a key the publication edge
/// itself would reject is known before the body starts, so no body runs and
/// no queue state is mutated. When the body throws, the same publication
/// still runs before the error escapes, but no result exists to carry its
/// evidence.
public enum BlockingScopedAddressWakeResult<R: ~Copyable>: ~Copyable {
  case woken(R, count: UInt32)
  case invalid
}

/// Result of a scoped synchronous-object signal publication section. The
/// body is the work whose completion publishes the object's new signal word;
/// it runs exactly once whenever the key is valid. On normal return the body
/// result is paired with the exact count of level-matched waiters whose
/// frozen publication words and ready edges reached the scheduler machine
/// before the result escaped. `.invalid` is upfront key refusal that runs no
/// body, exactly as in the address-wake form. When the body throws, the same
/// signal publication still runs before the error escapes.
public enum BlockingScopedObjectSignalResult<R: ~Copyable>: ~Copyable {
  case signaled(R, woken: UInt32)
  case invalid
}

/// Result of a scoped physical-address requeue publication section. The body
/// is the work whose completion republishes sleepers from one exact address
/// key to another; it runs exactly once whenever the static source/target key
/// shape is valid. `.requeued` pairs the body result with the exact FIFO wake
/// and move counts whose ready and move edges reached the scheduler machine
/// before the result escaped. `.incompatibleTarget` also carries the body
/// result because the body already ran, but records atomic refusal: the exact
/// FIFO move selection contained a 64-bit waiter and the target was not valid
/// for a 64-bit wait, so no waiter was woken or moved. `.invalid` is upfront
/// refusal of the static key shape and runs no body.
public enum BlockingScopedAddressRequeueResult<R: ~Copyable>: ~Copyable {
  case requeued(R, woken: UInt32, moved: UInt32)
  case incompatibleTarget(R)
  case invalid
}

/// Result of a scoped physical-address wait observation section. `.woken`
/// means the exact address wake edge won, all exact-ticket resolution was
/// complete and the body ran once. Every other case preserves the blocking
/// wait's admission, timeout, cancellation or machine evidence and means no
/// body ran. A throwing body escapes without compensating queue mutation:
/// the wake was already exactly once and synthetic requeueing would reorder
/// unrelated FIFO demand.
public enum BlockingScopedAddressWaitResult<R: ~Copyable>: ~Copyable {
  case woken(R)
  case timeout
  case cancelled
  case badState
  case fault
  case invalid
}

/// Result of a scoped synchronous-object wait observation section.
/// `.signaled` means the exact object signal edge won, all exact-ticket
/// resolution was complete and the body ran once with the frozen publication
/// word returned beside its value. Every other case preserves the blocking
/// object wait's exact evidence and means no body ran; in particular
/// `.missingWakeEvidence` remains corruption evidence rather than permission
/// to consume a later racy sample. A throwing body escapes without synthetic
/// republication because the satisfying publication was already exactly once.
public enum BlockingScopedObjectWaitResult<R: ~Copyable>: ~Copyable {
  case signaled(R, signals: UInt32)
  case timeout
  case cancelled
  case badState
  case fault
  case invalid
  case missingWakeEvidence
}

/// Completion of a blocking private sleep admission.
public enum BlockingSleepEnd: Equatable, Sendable {
  /// The timer removed the exact sleeper. This is the ordinary completion of
  /// `Thread.sleep`-style admission.
  case timeout
  /// Scheduler cancellation removed the exact sleeper.
  case cancelled
  /// The scheduler machine reported a wake for a private sleep ticket. A
  /// correct composition has no address that can produce such a wake, so this
  /// is evidence of machine contract violation rather than normal early exit.
  case woken
  case badState
  case fault
  case invalid
}

/// Result of a scoped private-sleep observation section. `.elapsed` means
/// the monotonic deadline was the exact completion edge — either the parked
/// ticket's timeout retraction or the already-expired admission edge — and
/// the body then ran once. Cancellation, machine wake evidence, bad fixed
/// state, fault and invalid input run no body. A throwing body escapes
/// without fabricating another sleeper: the elapsed ticket was already
/// retracted exactly once, and synthetic reinsertion would reorder unrelated
/// private-sleep demand in the fixed slot.
public enum BlockingScopedSleepResult<R: ~Copyable>: ~Copyable {
  case elapsed(R)
  case cancelled
  case woken
  case badState
  case fault
  case invalid
}

/// Scheduler boundary for blocking `AddressQueue` composition.
///
/// `publishAddressChange` observes the exact change callback while the queue
/// holds its bucket gate. It must therefore be bounded, non-sleeping,
/// non-faulting and non-allocating fixed work and must not re-enter the queue.
/// The `.block` edge is where the machine associates the ticket with the
/// calling thread's scheduler slot; `.ready(.woken)` is the exact grant edge,
/// `.ready(.timeout/.cancelled)` is the primitive's removal edge, and `.move`
/// is the requeue donation edge. Implementations may record all of them, but
/// must not remove a parked admission merely because a wake was published:
/// timeout ordering remains the machine's responsibility until `parkAddress`
/// resolves.
///
/// `parkAddress` is called after admission without a queue gate held. It has
/// the same exact-ticket contract as the other blocking machines: `.woken`
/// must mean this ticket's ready edge was matched, while `.timeout` and
/// `.cancelled` leave primitive removal to the adapter. `finishAddressPark`
/// runs after the adapter has resolved that primitive race and consumes any
/// scheduler-side evidence that lost. It never removes or mutates the
/// primitive ticket itself.
public protocol AddressBlockingMachine: ~Copyable {
  @_semantics("tarwin.context.any")
  mutating func publishAddressChange(_ change: AddressChange)
  @_semantics("tarwin.context.any")
  mutating func parkAddress(_ ticket: SleepTicket, deadline: UInt64) -> BlockingParkEnd
  @_semantics("tarwin.context.any")
  mutating func finishAddressPark(_ ticket: SleepTicket)
}

extension AddressQueue {
  @_semantics("tarwin.context.any")
  private borrowing func resolveAddressPark<M: AddressBlockingMachine>(
    _ ticket: SleepTicket,
    outcome: BlockingParkEnd,
    machine: inout M,
    pause: () -> Void
  ) -> Bool {
    switch outcome {
    case .woken:
      machine.finishAddressPark(ticket)
      return true
    case .timeout:
      let removed = finish(pause: pause, ticket, reason: .timeout) { change in
        machine.publishAddressChange(change)
      }
      machine.finishAddressPark(ticket)
      return !removed
    case .cancelled:
      let removed = finish(pause: pause, ticket, reason: .cancelled) { change in
        machine.publishAddressChange(change)
      }
      machine.finishAddressPark(ticket)
      return !removed
    }
  }

  @_semantics("tarwin.context.any")
  private borrowing func resolveAddressParkInterrupts<M: AddressBlockingMachine>(
    _ ticket: SleepTicket,
    outcome: BlockingParkEnd,
    machine: inout M,
    pause: () -> Void,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> Bool {
    switch outcome {
    case .woken:
      machine.finishAddressPark(ticket)
      return true
    case .timeout:
      let removed = finishInterrupts(
        pause: pause, ticket, reason: .timeout, mask: mask, restore: restore
      ) { change in
        machine.publishAddressChange(change)
      }
      machine.finishAddressPark(ticket)
      return !removed
    case .cancelled:
      let removed = finishInterrupts(
        pause: pause, ticket, reason: .cancelled, mask: mask, restore: restore
      ) { change in
        machine.publishAddressChange(change)
      }
      machine.finishAddressPark(ticket)
      return !removed
    }
  }

  /// Complete sleeping composition of physical-address wait admission. The
  /// pinned-word load and clock sample remain inside the queue's atomic
  /// admission edge; only the thread park itself is delegated to `machine`.
  /// A timeout or cancellation that loses to wake publication answers
  /// `.woken`, because ready removal had already won in the queue's order.
  @_semantics("tarwin.context.any")
  public borrowing func waitBlocking<M: AddressBlockingMachine>(
    pause: () -> Void = {},
    slot: Int,
    key: WaitAddress,
    width: UInt32,
    expected: UInt64,
    deadline: UInt64 = .max,
    owner: UInt64 = 0,
    machine: inout M,
    load: () -> UInt64?,
    now: () -> UInt64
  ) -> BlockingAddressWaitEnd {
    let admission = arm(
      pause: pause, slot: slot, key: key, width: width, expected: expected,
      deadline: deadline, owner: owner, load: load, now: now
    ) { change in
      machine.publishAddressChange(change)
    }
    switch admission {
    case .invalidArgument: return .invalid
    case .badState: return .badState
    case .timeout: return .timeout
    case .fault: return .fault
    case .blocked(let ticket):
      let outcome = machine.parkAddress(ticket, deadline: deadline)
      return resolveAddressPark(ticket, outcome: outcome, machine: &machine, pause: pause)
        ? .woken
        : outcome == .timeout ? .timeout : .cancelled
    }
  }

  /// Interrupt-safe form of `waitBlocking`. The mask covers admission and the
  /// post-park timeout/cancellation resolution, never the thread park itself.
  @_semantics("tarwin.context.any")
  public borrowing func waitBlockingInterrupts<M: AddressBlockingMachine>(
    pause: () -> Void = {},
    slot: Int,
    key: WaitAddress,
    width: UInt32,
    expected: UInt64,
    deadline: UInt64 = .max,
    owner: UInt64 = 0,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    load: () -> UInt64?,
    now: () -> UInt64
  ) -> BlockingAddressWaitEnd {
    let admission = armInterrupts(
      pause: pause, slot: slot, key: key, width: width, expected: expected,
      deadline: deadline, owner: owner, mask: mask, restore: restore,
      load: load, now: now
    ) { change in
      machine.publishAddressChange(change)
    }
    switch admission {
    case .invalidArgument: return .invalid
    case .badState: return .badState
    case .timeout: return .timeout
    case .fault: return .fault
    case .blocked(let ticket):
      let outcome = machine.parkAddress(ticket, deadline: deadline)
      return resolveAddressParkInterrupts(
        ticket, outcome: outcome, machine: &machine, pause: pause,
        mask: mask, restore: restore)
        ? .woken
        : outcome == .timeout ? .timeout : .cancelled
    }
  }

  /// Complete sleeping composition of a level-triggered synchronous-object
  /// wait. Immediate level satisfaction returns its exact sample. A parked
  /// wait that wins or loses its cancellation race to the object publication
  /// returns the frozen publication word through `objectWakeSnapshot`, never
  /// a later signal sample.
  @_semantics("tarwin.context.any")
  public borrowing func objectWaitBlocking<M: AddressBlockingMachine>(
    pause: () -> Void = {},
    slot: Int,
    key: WaitAddress,
    objectMask: UInt32,
    deadline: UInt64 = .max,
    machine: inout M,
    load: () -> UInt64?,
    now: () -> UInt64
  ) -> BlockingObjectWaitEnd {
    let admission = armObject(
      pause: pause, slot: slot, key: key, objectMask: objectMask,
      deadline: deadline, load: load, now: now
    ) { change in
      machine.publishAddressChange(change)
    }
    switch admission {
    case .ready(let signals): return .signaled(signals)
    case .invalidArgument: return .invalid
    case .badState: return .badState
    case .timeout: return .timeout
    case .fault: return .fault
    case .blocked(let ticket):
      let outcome = machine.parkAddress(ticket, deadline: deadline)
      let woken = resolveAddressPark(
        ticket, outcome: outcome, machine: &machine, pause: pause)
      if woken {
        guard let signals = objectWakeSnapshot(ticket) else { return .missingWakeEvidence }
        return .signaled(signals)
      }
      return outcome == .timeout ? .timeout : .cancelled
    }
  }

  /// Interrupt-safe form of `objectWaitBlocking`.
  @_semantics("tarwin.context.any")
  public borrowing func objectWaitBlockingInterrupts<M: AddressBlockingMachine>(
    pause: () -> Void = {},
    slot: Int,
    key: WaitAddress,
    objectMask: UInt32,
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    load: () -> UInt64?,
    now: () -> UInt64
  ) -> BlockingObjectWaitEnd {
    let admission = armObjectInterrupts(
      pause: pause, slot: slot, key: key, objectMask: objectMask,
      deadline: deadline, mask: mask, restore: restore, load: load, now: now
    ) { change in
      machine.publishAddressChange(change)
    }
    switch admission {
    case .ready(let signals): return .signaled(signals)
    case .invalidArgument: return .invalid
    case .badState: return .badState
    case .timeout: return .timeout
    case .fault: return .fault
    case .blocked(let ticket):
      let outcome = machine.parkAddress(ticket, deadline: deadline)
      let woken = resolveAddressParkInterrupts(
        ticket, outcome: outcome, machine: &machine, pause: pause,
        mask: mask, restore: restore)
      if woken {
        guard let signals = objectWakeSnapshot(ticket) else { return .missingWakeEvidence }
        return .signaled(signals)
      }
      return outcome == .timeout ? .timeout : .cancelled
    }
  }

  /// Complete one physical-address wait and run `body` once only when its
  /// exact wake edge wins. Admission uses the same atomic pinned-word sample
  /// as `waitBlocking`; timeout, cancellation, mismatched or occupied fixed
  /// storage, load faults and invalid input run no body. The body runs after
  /// the primitive and scheduler race is fully resolved, never while a bucket
  /// gate is held. A throwing body escapes without synthetic requeueing: the
  /// wake grant was consumed exactly once and manufacturing another waiter
  /// would reorder independent demand.
  @_semantics("tarwin.context.any")
  public borrowing func withWaitBlocking<M: AddressBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    slot: Int,
    key: WaitAddress,
    width: UInt32,
    expected: UInt64,
    deadline: UInt64 = .max,
    owner: UInt64 = 0,
    machine: inout M,
    load: () -> UInt64?,
    now: () -> UInt64,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedAddressWaitResult<R> {
    switch waitBlocking(
      pause: pause, slot: slot, key: key, width: width, expected: expected,
      deadline: deadline, owner: owner, machine: &machine, load: load, now: now)
    {
    case .woken:
      return .woken(try body())
    case .timeout:
      return .timeout
    case .cancelled:
      return .cancelled
    case .badState:
      return .badState
    case .fault:
      return .fault
    case .invalid:
      return .invalid
    }
  }

  /// Interrupt-safe form of `withWaitBlocking`. Primitive admission and
  /// timeout or cancellation resolution keep their exact mask/restore
  /// pairing; the scheduler park and the caller body are never
  /// architecture-masked.
  @_semantics("tarwin.context.any")
  public borrowing func withWaitBlockingInterrupts<M: AddressBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    slot: Int,
    key: WaitAddress,
    width: UInt32,
    expected: UInt64,
    deadline: UInt64 = .max,
    owner: UInt64 = 0,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    load: () -> UInt64?,
    now: () -> UInt64,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedAddressWaitResult<R> {
    switch waitBlockingInterrupts(
      pause: pause, slot: slot, key: key, width: width, expected: expected,
      deadline: deadline, owner: owner, machine: &machine,
      mask: mask, restore: restore, load: load, now: now)
    {
    case .woken:
      return .woken(try body())
    case .timeout:
      return .timeout
    case .cancelled:
      return .cancelled
    case .badState:
      return .badState
    case .fault:
      return .fault
    case .invalid:
      return .invalid
    }
  }

  /// Complete one synchronous-object wait and run `body` once with the frozen
  /// publication word only when its exact signal edge wins. The body runs
  /// after ticket resolution, so it cannot erase or resample the satisfying
  /// object state. Timeout, cancellation, admission failure, invalid input
  /// and missing frozen evidence run no body. A throwing body escapes without
  /// compensating republication: the signal publication already satisfied
  /// this wait exactly once, and republishing its word would duplicate the
  /// edge for unrelated waiters.
  @_semantics("tarwin.context.any")
  public borrowing func withObjectWaitBlocking<M: AddressBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    slot: Int,
    key: WaitAddress,
    objectMask: UInt32,
    deadline: UInt64 = .max,
    machine: inout M,
    load: () -> UInt64?,
    now: () -> UInt64,
    _ body: (UInt32) throws -> R
  ) rethrows -> BlockingScopedObjectWaitResult<R> {
    switch objectWaitBlocking(
      pause: pause, slot: slot, key: key, objectMask: objectMask,
      deadline: deadline, machine: &machine, load: load, now: now)
    {
    case .signaled(let signals):
      return .signaled(try body(signals), signals: signals)
    case .timeout:
      return .timeout
    case .cancelled:
      return .cancelled
    case .badState:
      return .badState
    case .fault:
      return .fault
    case .invalid:
      return .invalid
    case .missingWakeEvidence:
      return .missingWakeEvidence
    }
  }

  /// Interrupt-safe form of `withObjectWaitBlocking`. Admission, frozen-word
  /// publication resolution and timeout or cancellation retraction remain in
  /// the primitive's masked edges; the scheduler park and the caller body are
  /// never architecture-masked.
  @_semantics("tarwin.context.any")
  public borrowing func withObjectWaitBlockingInterrupts<M: AddressBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    slot: Int,
    key: WaitAddress,
    objectMask: UInt32,
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    load: () -> UInt64?,
    now: () -> UInt64,
    _ body: (UInt32) throws -> R
  ) rethrows -> BlockingScopedObjectWaitResult<R> {
    switch objectWaitBlockingInterrupts(
      pause: pause, slot: slot, key: key, objectMask: objectMask,
      deadline: deadline, machine: &machine,
      mask: mask, restore: restore, load: load, now: now)
    {
    case .signaled(let signals):
      return .signaled(try body(signals), signals: signals)
    case .timeout:
      return .timeout
    case .cancelled:
      return .cancelled
    case .badState:
      return .badState
    case .fault:
      return .fault
    case .invalid:
      return .invalid
    case .missingWakeEvidence:
      return .missingWakeEvidence
    }
  }

  /// Complete private sleep composition. No address publication can satisfy
  /// the sleeper's private odd-offset key; the machine's timeout or
  /// cancellation edge resumes the thread, after which the queue's exact
  /// finish operation removes the ticket. A wake answer is therefore machine
  /// contract evidence rather than normal sleep completion.
  @_semantics("tarwin.context.any")
  public borrowing func sleepBlocking<M: AddressBlockingMachine>(
    pause: () -> Void = {},
    slot: Int,
    deadline: UInt64,
    machine: inout M,
    now: () -> UInt64
  ) -> BlockingSleepEnd {
    let admission = armSleep(pause: pause, slot: slot, deadline: deadline, now: now) { change in
      machine.publishAddressChange(change)
    }
    switch admission {
    case .invalidArgument: return .invalid
    case .badState: return .badState
    case .timeout: return .timeout
    case .fault: return .fault
    case .blocked(let ticket):
      let outcome = machine.parkAddress(ticket, deadline: deadline)
      let woken = resolveAddressPark(ticket, outcome: outcome, machine: &machine, pause: pause)
      if woken { return .woken }
      return outcome == .timeout ? .timeout : .cancelled
    }
  }

  /// Interrupt-safe form of `sleepBlocking`.
  @_semantics("tarwin.context.any")
  public borrowing func sleepBlockingInterrupts<M: AddressBlockingMachine>(
    pause: () -> Void = {},
    slot: Int,
    deadline: UInt64,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    now: () -> UInt64
  ) -> BlockingSleepEnd {
    let admission = armSleepInterrupts(
      pause: pause, slot: slot, deadline: deadline,
      mask: mask, restore: restore, now: now
    ) { change in
      machine.publishAddressChange(change)
    }
    switch admission {
    case .invalidArgument: return .invalid
    case .badState: return .badState
    case .timeout: return .timeout
    case .fault: return .fault
    case .blocked(let ticket):
      let outcome = machine.parkAddress(ticket, deadline: deadline)
      let woken = resolveAddressParkInterrupts(
        ticket, outcome: outcome, machine: &machine, pause: pause,
        mask: mask, restore: restore)
      if woken { return .woken }
      return outcome == .timeout ? .timeout : .cancelled
    }
  }

  /// Complete one private sleep and run `body` once only when its monotonic
  /// deadline is the exact completion edge. Cancellation, machine wake
  /// evidence, bad fixed state, admission fault and invalid input run no
  /// body. The body runs after primitive and scheduler race resolution, so a
  /// timeout that lost to impossible machine wake evidence is not mistaken
  /// for elapsed time. A throwing body escapes without synthetic
  /// reinsertion: a completed sleep ticket was already retracted exactly
  /// once, while a refusal either never committed or was retracted by its
  /// own terminal edge.
  @_semantics("tarwin.context.any")
  public borrowing func withSleepBlocking<M: AddressBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    slot: Int,
    deadline: UInt64,
    machine: inout M,
    now: () -> UInt64,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedSleepResult<R> {
    switch sleepBlocking(
      pause: pause, slot: slot, deadline: deadline, machine: &machine, now: now)
    {
    case .timeout:
      return .elapsed(try body())
    case .cancelled:
      return .cancelled
    case .woken:
      return .woken
    case .badState:
      return .badState
    case .fault:
      return .fault
    case .invalid:
      return .invalid
    }
  }

  /// Interrupt-safe form of `withSleepBlocking`. Primitive admission and
  /// timeout or cancellation resolution keep their exact mask/restore
  /// pairing; the scheduler park and the caller body are never
  /// architecture-masked.
  @_semantics("tarwin.context.any")
  public borrowing func withSleepBlockingInterrupts<M: AddressBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    slot: Int,
    deadline: UInt64,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    now: () -> UInt64,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedSleepResult<R> {
    switch sleepBlockingInterrupts(
      pause: pause, slot: slot, deadline: deadline, machine: &machine,
      mask: mask, restore: restore, now: now)
    {
    case .timeout:
      return .elapsed(try body())
    case .cancelled:
      return .cancelled
    case .woken:
      return .woken
    case .badState:
      return .badState
    case .fault:
      return .fault
    case .invalid:
      return .invalid
    }
  }

  /// Publish a physical-address wake and forward its exact ready edges to the
  /// blocking machine inside the same bucket critical section.
  @_semantics("tarwin.context.any")
  public borrowing func wakeBlocking<M: AddressBlockingMachine>(
    pause: () -> Void = {},
    _ key: WaitAddress,
    count: UInt32,
    machine: inout M
  ) -> UInt32? {
    wake(pause: pause, key, count: count) { change in
      machine.publishAddressChange(change)
    }
  }

  /// Interrupt-safe form of `wakeBlocking`.
  @_semantics("tarwin.context.any")
  public borrowing func wakeBlockingInterrupts<M: AddressBlockingMachine>(
    pause: () -> Void = {},
    _ key: WaitAddress,
    count: UInt32,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> UInt32? {
    wakeInterrupts(pause: pause, key, count: count, mask: mask, restore: restore) { change in
      machine.publishAddressChange(change)
    }
  }

  /// Publish synchronous-object signals and forward every exact level-triggered
  /// wake edge to the machine while the frozen signal words are installed.
  @_semantics("tarwin.context.any")
  public borrowing func wakeObjectBlocking<M: AddressBlockingMachine>(
    pause: () -> Void = {},
    _ key: WaitAddress,
    signals: UInt32,
    machine: inout M
  ) -> UInt32? {
    wakeObject(pause: pause, key, signals: signals) { change in
      machine.publishAddressChange(change)
    }
  }

  /// Interrupt-safe form of `wakeObjectBlocking`.
  @_semantics("tarwin.context.any")
  public borrowing func wakeObjectBlockingInterrupts<M: AddressBlockingMachine>(
    pause: () -> Void = {},
    _ key: WaitAddress,
    signals: UInt32,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> UInt32? {
    wakeObjectInterrupts(
      pause: pause, key, signals: signals, mask: mask, restore: restore
    ) { change in
      machine.publishAddressChange(change)
    }
  }

  /// Run `body` as the work whose completion publishes one physical-address
  /// wake of up to `count` waiters on `key` and perform that publication
  /// before returning, including when the body throws. The body runs outside
  /// every bucket gate. A key the publication edge itself would reject is
  /// exact upfront refusal: validity does not depend on the body, so no body
  /// runs and no queue state is mutated. On normal return the body result is
  /// paired with the exact woken count; every ready edge reaches the same
  /// scheduler machine inside the publication's bucket critical section,
  /// before the result escapes. A zero count is the primitive's complete
  /// empty publication: the body still runs once and the result count is
  /// zero.
  @_semantics("tarwin.context.any")
  public borrowing func withWakeBlocking<M: AddressBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    _ key: WaitAddress,
    count: UInt32,
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedAddressWakeResult<R> {
    guard validWakeKey(key) else { return .invalid }
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = wakeBlocking(pause: pause, key, count: count, machine: &machine)
      }
    }
    let value = try body()
    bodySucceeded = true

    // Upfront validation is exact: the publication edge asks the same
    // question of the same immutable queue geometry, so a nil answer here
    // would contradict the admission proof.
    guard let woken = wakeBlocking(pause: pause, key, count: count, machine: &machine)
    else {
      preconditionFailure("scoped address wake contradicted proven key validity")
    }
    return .woken(value, count: woken)
  }

  /// Interrupt-safe form of `withWakeBlocking`. The mask/restore pair wraps
  /// only the publication's bucket critical section and its bounded in-gate
  /// ready forwarding; the arbitrary caller body is never architecture-masked.
  @_semantics("tarwin.context.any")
  public borrowing func withWakeBlockingInterrupts<M: AddressBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    _ key: WaitAddress,
    count: UInt32,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedAddressWakeResult<R> {
    guard validWakeKey(key) else { return .invalid }
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = wakeBlockingInterrupts(
          pause: pause, key, count: count, machine: &machine,
          mask: mask, restore: restore)
      }
    }
    let value = try body()
    bodySucceeded = true

    guard
      let woken = wakeBlockingInterrupts(
        pause: pause, key, count: count, machine: &machine,
        mask: mask, restore: restore)
    else {
      preconditionFailure("scoped address wake contradicted proven key validity")
    }
    return .woken(value, count: woken)
  }

  /// Run `body` as the work whose completion publishes the object signal
  /// word `signals` on `key` and perform that publication before returning,
  /// including when the body throws. The body runs outside every bucket gate.
  /// Key validation is exact upfront refusal, as in `withWakeBlocking`. On
  /// normal return the body result is paired with the exact count of
  /// level-matched waiters released; every released ticket's frozen
  /// publication word is installed inside the same bucket critical section
  /// whose ready edges reach the scheduler machine before the result
  /// escapes. Unrelated signal bits never release level-triggered waiters,
  /// so a zero woken count is exact evidence rather than lost publication.
  @_semantics("tarwin.context.any")
  public borrowing func withObjectSignalBlocking<M: AddressBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    _ key: WaitAddress,
    signals: UInt32,
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedObjectSignalResult<R> {
    guard validWakeKey(key) else { return .invalid }
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = wakeObjectBlocking(pause: pause, key, signals: signals, machine: &machine)
      }
    }
    let value = try body()
    bodySucceeded = true

    guard let woken = wakeObjectBlocking(pause: pause, key, signals: signals, machine: &machine)
    else {
      preconditionFailure("scoped object signal contradicted proven key validity")
    }
    return .signaled(value, woken: woken)
  }

  /// Interrupt-safe form of `withObjectSignalBlocking`. The complete signal
  /// word is frozen into each matching ticket inside the same masked bucket
  /// critical section as the FIFO release; the arbitrary caller body is
  /// never architecture-masked.
  @_semantics("tarwin.context.any")
  public borrowing func withObjectSignalBlockingInterrupts<M: AddressBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    _ key: WaitAddress,
    signals: UInt32,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedObjectSignalResult<R> {
    guard validWakeKey(key) else { return .invalid }
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = wakeObjectBlockingInterrupts(
          pause: pause, key, signals: signals, machine: &machine,
          mask: mask, restore: restore)
      }
    }
    let value = try body()
    bodySucceeded = true

    guard
      let woken = wakeObjectBlockingInterrupts(
        pause: pause, key, signals: signals, machine: &machine,
        mask: mask, restore: restore)
    else {
      preconditionFailure("scoped object signal contradicted proven key validity")
    }
    return .signaled(value, woken: woken)
  }

  /// Execute a requeue while forwarding every exact wake and move edge to the
  /// machine. The machine's `.move` observation is the scheduler donation
  /// handoff edge; moved waiters remain parked on the same exact tickets.
  @_semantics("tarwin.context.any")
  public borrowing func requeueBlocking<M: AddressBlockingMachine>(
    pause: () -> Void = {},
    from: WaitAddress,
    wake: UInt32,
    to: WaitAddress,
    move: UInt32,
    machine: inout M,
    newOwner: () -> UInt64 = { 0 }
  ) -> (woken: UInt32, moved: UInt32)? {
    requeue(
      pause: pause, from: from, wake: wake, to: to, move: move,
      newOwner: newOwner
    ) { change in
      machine.publishAddressChange(change)
    }
  }

  /// Interrupt-safe form of `requeueBlocking`.
  @_semantics("tarwin.context.any")
  public borrowing func requeueBlockingInterrupts<M: AddressBlockingMachine>(
    pause: () -> Void = {},
    from: WaitAddress,
    wake: UInt32,
    to: WaitAddress,
    move: UInt32,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    newOwner: () -> UInt64 = { 0 }
  ) -> (woken: UInt32, moved: UInt32)? {
    requeueInterrupts(
      pause: pause, from: from, wake: wake, to: to, move: move,
      mask: mask, restore: restore, newOwner: newOwner
    ) { change in
      machine.publishAddressChange(change)
    }
  }

  /// Run `body` as the work whose completion executes one requeue publication
  /// and perform that requeue before returning, including when the body
  /// throws. The body runs outside every bucket gate. Static key validity —
  /// both keys valid at the width `Sync.requeue` itself carries and the keys
  /// distinct — is exact upfront refusal, so `.invalid` runs no body and
  /// mutates no queue state.
  ///
  /// Width compatibility is deliberately resolved at the publication edge,
  /// not speculatively before the body: it depends on the exact live FIFO
  /// selection, which unrelated queue admission may change while the body
  /// runs. When that edge proves the selection incompatible it is atomic,
  /// because the primitive validates it while both bucket gates are held
  /// before the first wake. `.incompatibleTarget` therefore carries the body
  /// result as accurate work-performed/refusal evidence rather than treating
  /// a race-dependent publication refusal as a scoped-contract violation. On
  /// success every ready and move edge reaches the same scheduler machine
  /// inside the ordered bucket critical section before the result escapes;
  /// moved sleepers keep their exact tickets and target-owner transfer
  /// evidence.
  @_semantics("tarwin.context.any")
  public borrowing func withRequeueBlocking<M: AddressBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    from: WaitAddress,
    wake: UInt32,
    to: WaitAddress,
    move: UInt32,
    machine: inout M,
    newOwner: () -> UInt64 = { 0 },
    _ body: () throws -> R
  ) rethrows -> BlockingScopedAddressRequeueResult<R> {
    guard validRequeueKeys(from: from, to: to) else { return .invalid }
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = requeueBlocking(
          pause: pause, from: from, wake: wake, to: to, move: move,
          machine: &machine, newOwner: newOwner)
      }
    }
    let value = try body()
    bodySucceeded = true

    guard
      let counts = requeueBlocking(
        pause: pause, from: from, wake: wake, to: to, move: move,
        machine: &machine, newOwner: newOwner)
    else {
      return .incompatibleTarget(value)
    }
    return .requeued(value, woken: counts.woken, moved: counts.moved)
  }

  /// Interrupt-safe form of `withRequeueBlocking`. One mask/restore pair
  /// covers ordered acquisition of the source and target bucket gates, the
  /// exact FIFO width validation, every wake/move publication and bounded
  /// in-gate scheduler forwarding. The arbitrary caller body is never
  /// architecture-masked.
  @_semantics("tarwin.context.any")
  public borrowing func withRequeueBlockingInterrupts<M: AddressBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    from: WaitAddress,
    wake: UInt32,
    to: WaitAddress,
    move: UInt32,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    newOwner: () -> UInt64 = { 0 },
    _ body: () throws -> R
  ) rethrows -> BlockingScopedAddressRequeueResult<R> {
    guard validRequeueKeys(from: from, to: to) else { return .invalid }
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = requeueBlockingInterrupts(
          pause: pause, from: from, wake: wake, to: to, move: move,
          machine: &machine, mask: mask, restore: restore, newOwner: newOwner)
      }
    }
    let value = try body()
    bodySucceeded = true

    guard
      let counts = requeueBlockingInterrupts(
        pause: pause, from: from, wake: wake, to: to, move: move,
        machine: &machine, mask: mask, restore: restore, newOwner: newOwner)
    else {
      return .incompatibleTarget(value)
    }
    return .requeued(value, woken: counts.woken, moved: counts.moved)
  }
}
