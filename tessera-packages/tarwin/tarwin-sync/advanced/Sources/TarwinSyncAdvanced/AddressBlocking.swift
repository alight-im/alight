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
}
