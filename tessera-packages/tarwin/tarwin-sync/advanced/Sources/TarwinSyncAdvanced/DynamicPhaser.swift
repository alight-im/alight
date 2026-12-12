import TarwinSync

/// Caller-pinned registration and generation state of one dynamic phase
/// barrier. Every word is exact synchronization state protected by the
/// primitive's outer gate, never a racy statistical sample.
public struct KernelPhaserState {
  fileprivate var generation: UInt64 = 0
  fileprivate var registered: UInt64 = 0
  fileprivate var arrived: UInt64 = 0
  fileprivate var partyFreeHead = -1

  @_semantics("tarwin.context.any")
  public init() {}
}

/// Fixed registration record of one dynamic-phase participant. A registration
/// is the capability by which a bounded machine party — a CPU, device subtree,
/// task group or other fixed owner — participates in successive generations.
public struct KernelPhaserParty {
  fileprivate var active = false
  fileprivate var serial: UInt64 = 0
  fileprivate var nextFree = -1
  fileprivate var arrivedGeneration: UInt64 = .max

  @_semantics("tarwin.context.any")
  public init() {}
}

/// Exact capability for one live dynamic-phase registration. The slot is
/// stable diagnostic evidence; the serial is the validity edge. Retirement
/// invalidates every copy and reuse of the fixed slot gives its replacement a
/// new serial.
public struct PhaserRegistration: Equatable, Sendable {
  /// Fixed registration record occupied by this use.
  public let slot: Int
  fileprivate let serial: UInt64

  @_semantics("tarwin.context.any")
  fileprivate init(slot: Int, serial: UInt64) {
    self.slot = slot
    self.serial = serial
  }
}

/// Result of dynamic-phase registration.
public enum PhaserRegisterResult: Equatable, Sendable {
  /// One fixed registration record is now live in the generation that was
  /// collecting arrivals at the registration edge.
  case registered(PhaserRegistration)
  /// Every caller-pinned registration record is live.
  case full
  /// A fixed registration serial reached the end of its exact number space.
  case serialExhausted
}

/// Result of one atomically serialized batch of dynamic-phase registrations.
/// `.registered` means every requested registration was admitted in the same
/// generation edge and its exact capability was published to the operation's
/// bounded callback in fixed-slot allocation order. Every other case is
/// non-destructive: no registration became live and no callback ran.
public enum PhaserRegisterBatchResult: Equatable, Sendable {
  case registered(count: UInt32)
  case full
  case serialExhausted
  /// The batch count was zero.
  case invalid
}

/// Result of removing one registration from phase accounting.
public enum PhaserDeregisterResult: Equatable, Sendable {
  /// The registration was retired. If it had already arrived, that committed
  /// arrival remains part of the current generation's numerator.
  case deregistered
  /// Retirement reduced the denominator enough to complete the named
  /// generation; `releases` queued arrivals released in FIFO order.
  case completed(generation: UInt64, releases: UInt32)
  /// The registration was stale, already retired or malformed.
  case invalid
}

/// Result of one atomically serialized batch of dynamic-phase retirements.
/// `.deregistered` means every input capability was retired without reaching
/// the current generation's denominator. `.completed` means the single
/// post-batch denominator test completed the generation once; intermediate
/// denominator reductions inside the batch are not separate generation edges.
/// `.invalid` is a zero-length input. `.invalidRegistration` names the exact
/// input index of a stale, malformed or duplicate capability; every refusal
/// is non-destructive.
public enum PhaserDeregisterBatchResult: Equatable, Sendable {
  case deregistered(count: Int)
  case completed(generation: UInt64, releases: UInt32)
  case invalid
  case invalidRegistration(index: Int)
}

/// One committed non-final dynamic-phase arrival.
public struct PhaserTicket: Equatable, Sendable {
  /// Fixed waiter slot occupied by this use.
  public let slot: Int
  /// Generation in which this arrival was committed.
  public let generation: UInt64
  /// Exact wait-queue ticket carried inside the module to the scheduler
  /// boundary. It is deliberately not public: cancelling directly against the
  /// embedded queue would bypass generation/count accounting.
  let wait: WaitTicket
  /// Registration capability whose committed arrival this ticket represents.
  /// It is internal for the same reason as `wait`: cancellation must pass
  /// through generation accounting rather than the embedded queue directly.
  let registration: PhaserRegistration

  @_semantics("tarwin.context.any")
  fileprivate init(
    generation: UInt64,
    registration: PhaserRegistration,
    wait: WaitTicket
  ) {
    self.slot = wait.slot
    self.generation = generation
    self.wait = wait
    self.registration = registration
  }
}

/// Result of one nonblocking dynamic-phase arrival.
public enum PhaserArriveResult: Equatable, Sendable {
  /// This arrival completed the named generation and published FIFO release
  /// evidence for `releases` already queued participants.
  case completed(generation: UInt64, releases: UInt32)
  /// The arrival is committed and occupies fixed FIFO storage until its
  /// generation completes or timeout/cancellation retracts it.
  case queued(PhaserTicket)
  /// This exact registration already contributed to the generation; the
  /// duplicate was not counted and no storage changed.
  case alreadyArrived
  /// Fixed waiter storage was exhausted despite the initialized capacity
  /// invariant. This is fail-closed corruption evidence, not dynamic capacity.
  case full
  /// The registration was stale or retired, or the thread identifier was zero.
  case invalid
}

/// Gate-consistent diagnostic snapshot of one dynamic phase barrier.
public struct KernelPhaserSnapshot: Equatable, Sendable {
  public let generation: UInt64
  public let registered: UInt64
  public let arrived: UInt64
  public let queued: Int
  public let capacity: Int

  @_semantics("tarwin.context.any")
  public init(
    generation: UInt64,
    registered: UInt64,
    arrived: UInt64,
    queued: Int,
    capacity: Int
  ) {
    self.generation = generation
    self.registered = registered
    self.arrived = arrived
    self.queued = queued
    self.capacity = capacity
  }
}

/// Completion of a blocking dynamic-phase arrival.
public enum BlockingPhaserEnd: Equatable, Sendable {
  /// The caller's generation completed. This includes the final arrival and
  /// the race in which timeout or cancellation resumed a queued participant
  /// after completion had already released it.
  case released
  /// The deadline won before generation completion and retracted the arrival.
  case timeout
  /// Cancellation won before generation completion and retracted the arrival.
  case cancelled
  /// The registration already contributed to the generation.
  case alreadyArrived
  /// Defensive corruption evidence for impossible waiter-storage exhaustion.
  case full
  /// The registration or thread identifier was not valid for admission.
  case invalid
}

/// Result of a scoped dynamic-phase registration section. `.completed` means
/// one registration was admitted, the body ran exactly once with that exact
/// capability and the registration was retired before the result returned,
/// including when the body threw. Every other case is the exact registration
/// admission evidence and means the body did not run and no registration
/// became live. A registration carries no owner identity, so the retirement
/// edge cannot validate a finisher; the exact-retirement guarantee is instead
/// structural in the scoped composition, which never retires the admitted
/// registration through any other path.
public enum BlockingScopedPhaserRegistrationResult<R: ~Copyable>: ~Copyable {
  case completed(R)
  case full
  case serialExhausted
}

/// Result of a scoped dynamic-phase registration batch section.
/// `.completed` means every capability in the caller-pinned output storage
/// was admitted as one batch, the body ran once with that exact live batch
/// and the complete batch was retired before the result returned, including
/// when the body threw. Every other case is exact batch admission evidence:
/// the body did not run and no registration became live.
public enum BlockingScopedPhaserRegistrationBatchResult<R: ~Copyable>: ~Copyable {
  case completed(R)
  case full
  case serialExhausted
  /// The caller supplied empty output storage or storage too large for the
  /// primitive's exact `UInt32` batch count representation.
  case invalid
}

/// Result of a scoped dynamic-phase deregistration section. The body is the
/// final work of one retiring party; except for upfront refusal it runs
/// exactly once before the retirement edge. On normal return the body value
/// is paired with the exact retirement evidence. `.deregistered` means the
/// registration was retired without completing the generation. `.completed`
/// means the retirement's denominator reduction completed the named
/// generation and every frozen FIFO release was forwarded to the machine.
/// `.invalidRegistration` means entry validation proved the capability live
/// but the retirement edge answered invalid evidence, so a concurrent
/// retirement won the interleaving race; the body result is carried because
/// the work already happened. `.invalid` is upfront refusal — a registration
/// already dead at entry — and runs no body. Retirement is terminal and
/// serials never regress, so a registration dead at entry can never be
/// retired by any later edge; that is why entry validation is exact refusal
/// rather than a statistical sample.
///
/// This is completion assistance rather than registration admission: the
/// section neither admits nor re-admits the registration, and a throwing
/// body still performs exactly one retirement edge before its error escapes
/// so a failing party cannot silently strand the generation's remaining
/// parties behind a denominator it had already represented as ending.
public enum BlockingScopedPhaserDeregistrationResult<R: ~Copyable>: ~Copyable {
  case deregistered(R)
  case completed(R, generation: UInt64, releases: UInt32)
  case invalidRegistration(R)
  case invalid
}

/// Result of a scoped dynamic-phase deregistration batch section.
/// `.deregistered` pairs the body result with the exact count the atomic
/// retirement edge consumed. `.completed` means the single post-batch
/// denominator test completed the named generation once and carries its
/// exact FIFO release count. `.invalidRegistration` names the exact input
/// index of the stale, malformed or duplicate capability the atomic edge
/// refused; the edge is non-destructive, no registration was retired and
/// the body result is carried because the collective work already happened.
/// `.invalid` is upfront refusal of empty input storage — a zero-length
/// batch's invalidity depends on neither the body nor live state — and runs
/// no body.
///
/// Unlike the constant-time single-capability validation of
/// `withDeregistrationBlocking`, per-capability batch validation is input
/// linear exact work the atomic edge performs once. The edge is
/// all-or-nothing and non-destructive, so post-body refusal loses nothing:
/// pre-scanning the batch would double the linear cost without adding
/// exactness, because no entry scan can close the race against a concurrent
/// retirement anyway. A throwing body still performs exactly one atomic
/// retirement edge before its error escapes.
public enum BlockingScopedPhaserDeregistrationBatchResult<R: ~Copyable>: ~Copyable {
  case deregistered(R, count: Int)
  case completed(R, generation: UInt64, releases: UInt32)
  case invalidRegistration(R, index: Int)
  case invalid
}

/// Result of a scoped dynamic-phase arrival section. The body is the phase
/// work of one registered party; except for upfront refusal it runs exactly
/// once before the arrival edge. On normal return the body value is paired
/// with the exact blocking-arrival evidence. `.released` means the
/// generation completed and every required scheduler release was forwarded.
/// `.timeout` and `.cancelled` mean the exact arrival was retracted after
/// the body, so the body result exists but the party no longer counts toward
/// the generation. `.alreadyArrived` means this registration had already
/// committed to the generation: the duplicate was never counted, while the
/// original committed arrival still counts exactly once. `.full` is
/// defensive corruption evidence for the same impossible-storage case as
/// the primitive adapter. `.invalidRegistration` means the capability was
/// live at the section's entry validation but stale at the arrival edge,
/// so retirement interleaved between the two; the body result is carried
/// because the work already happened. `.invalid` is upfront refusal — a
/// zero thread identifier or a registration already dead at entry — and
/// runs no body. Retirement is terminal and serials never regress, so a
/// registration dead at entry can never constitute a party again; that is
/// why entry validation is exact refusal rather than a statistical sample.
///
/// This is completion assistance rather than registration admission: the
/// section neither admits nor retires the registration, and a throwing body
/// still arrives and resolves its wait before the error escapes so a failed
/// participant cannot silently strand the generation's other parties.
public enum BlockingScopedPhaserArrivalResult<R: ~Copyable>: ~Copyable {
  case released(R)
  case timeout(R)
  case cancelled(R)
  case alreadyArrived(R)
  case full(R)
  case invalidRegistration(R)
  case invalid
}

/// Fixed-storage phase barrier with dynamic registration.
///
/// `KernelBarrier` expresses a rendezvous whose party count never changes.
/// Kernel machine composition also needs the generational form in which CPUs,
/// devices, tasks or memory owners enter and leave a repeating rendezvous:
/// hot-plug publication, device-tree preparation, update quiescence and
/// multiprocessor maintenance have bounded owner tables whose membership is
/// exact but not constant. `KernelPhaser` provides that form without
/// allocation.
///
/// Each live registration is expected to arrive at most once in the current
/// generation. Registration joins the generation then collecting arrivals.
/// Deregistration retires the registration from future accounting and, when
/// the reduced denominator has already been reached by committed arrivals,
/// completes that generation immediately. A party that has already arrived may
/// also deregister: its arrival remains counted, which is the exact
/// arrive-and-leave edge. Duplicate arrival in one generation is refused
/// rather than silently inflating the numerator.
///
/// Non-final arrivals occupy intrusive FIFO waiter slots. The arrival that
/// reaches the denominator never queues: it atomically resets the count,
/// advances the generation and publishes release evidence for every queued
/// participant in arrival order. Waiter capacity is proved at initialization
/// to cover one fewer than the maximum registration count, so valid admission
/// cannot dynamically run out of storage; `.full` is corruption evidence.
///
/// Cancellation retracts an arrival only while that exact wait ticket is still
/// queued. Retraction decrements the committed count, so a participant whose
/// timeout wins no longer contributes; when the same live registration remains
/// present its duplicate-arrival mark is retracted too, allowing an explicit
/// retry of the generation. If cancellation fails for a ticket the scheduler
/// knows was live, generation completion had already won and the blocking
/// adapter reports release.
///
/// A phaser has no owner and no priority-inheritance edge. Missing
/// participants are a dynamic set rather than one executable owner, and the
/// completing participant does not own the threads it releases. Scheduler
/// policy for a rendezvous dependency belongs outside this primitive.
///
/// All registration and waiter storage is caller-pinned. Interrupt-safe forms
/// mask exactly the outer generation gate. Because the embedded wait queue is
/// private, that mask covers registration accounting, admission, generation
/// completion, wake publication and cancellation as one serialized edge.
///
/// The caller's bounded architecture `pause` shapes only contention on that
/// short outer gate. It never represents phase waiting, which is exact FIFO
/// admission followed by scheduler parking, never runs on an uncontended gate
/// fast path and cannot change generation or FIFO release order because every
/// mutation still occurs only inside the gate. Interrupt forms run any lost
/// gate retry inside the caller's mask, so the closure remains bounded,
/// non-sleeping, non-faulting and non-allocating fixed work.
public struct KernelPhaser: ~Copyable {
  private let gate = KernelSpinLock(class: .phaserState)
  private let state: AdvancedPinnedCell<KernelPhaserState>
  private let parties: AdvancedPinnedSlab<KernelPhaserParty>
  private let queue: KernelWaitQueue

  /// Create a dynamic phase barrier over caller-pinned state, a nonempty
  /// caller-pinned registration table and one empty fixed-storage wait queue.
  /// Consumption is part of the contract: after adoption the queue is private
  /// to the phaser and cannot be used independently.
  ///
  /// The wait queue must have capacity for `parties.count - 1` simultaneous
  /// waiters, the largest possible non-final arrival population when every
  /// registration record is live. Larger waiter storage is accepted; exact
  /// storage is the intended shape.
  // Invariant: The caller's promise, taken once (see the type's comment):
  // the state and party storage is initialized, pinned and reached only
  // through this value for as long as it exists.
  @_semantics("tarwin.context.any")
  public init?(
    state: UnsafeMutablePointer<KernelPhaserState>,
    parties: UnsafeMutableBufferPointer<KernelPhaserParty>,
    queue: consuming KernelWaitQueue
  ) {
    guard let parties = unsafe AdvancedPinnedSlab(parties),
      queue.capacity() >= parties.count - 1
    else { return nil }
    let state = unsafe AdvancedPinnedCell(state)
    state.pointee = KernelPhaserState()
    state.pointee.partyFreeHead = 0
    for index in parties.indices {
      parties[index] = KernelPhaserParty()
      parties[index].nextFree = index + 1 == parties.count ? -1 : index + 1
    }
    self.state = state
    self.parties = parties
    self.queue = consume queue
  }

  @_semantics("tarwin.context.any")
  private borrowing func validRegistration(_ registration: PhaserRegistration) -> Bool {
    parties.indices.contains(registration.slot)
      && parties[registration.slot].active
      && parties[registration.slot].serial == registration.serial
  }

  // Caller holds the outer generation gate. Completion inside that gate makes
  // count reset, release publication and successor admission one edge.
  @_semantics("tarwin.context.any")
  private borrowing func completeCritical(
    release: (WaitWake) -> Void
  ) -> (generation: UInt64, releases: UInt32) {
    let completed = state.pointee.generation
    state.pointee.arrived = 0
    state.pointee.generation &+= 1
    let releases = queue.wake(count: .max, ready: release)
    return (completed, releases)
  }

  // Caller holds the outer generation gate.
  @_semantics("tarwin.context.any")
  private borrowing func registerCritical() -> PhaserRegisterResult {
    let slot = state.pointee.partyFreeHead
    guard slot != -1 else { return .full }
    guard parties[slot].serial != .max else { return .serialExhausted }
    state.pointee.partyFreeHead = parties[slot].nextFree
    parties[slot].serial &+= 1
    parties[slot].active = true
    parties[slot].nextFree = -1
    parties[slot].arrivedGeneration = .max
    state.pointee.registered &+= 1
    return .registered(PhaserRegistration(slot: slot, serial: parties[slot].serial))
  }

  /// Register one additional party in the generation currently collecting
  /// arrivals. Registration itself never completes that generation because the
  /// new party has not arrived.
  @_semantics("tarwin.context.any")
  public borrowing func register(pause: () -> Void = {}) -> PhaserRegisterResult {
    gate.lock(pause: pause)
    let result = registerCritical()
    gate.unlock()
    return result
  }

  /// Interrupt-safe form of `register`, masking the complete fixed-table
  /// admission edge.
  @_semantics("tarwin.context.any")
  public borrowing func registerInterrupts(
    pause: () -> Void = {},
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> PhaserRegisterResult {
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = registerCritical()
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  // Caller holds the outer generation gate. Validate the longest exact free
  // prefix before any mutation or callback so refusal is non-destructive.
  @_semantics("tarwin.context.any")
  private borrowing func registerBatchCritical(
    count: UInt32,
    publish: (PhaserRegistration) -> Void
  ) -> PhaserRegisterBatchResult {
    guard count != 0 else { return .invalid }
    var scan = state.pointee.partyFreeHead
    for _ in 0..<Int(count) {
      guard scan != -1 else { return .full }
      guard parties[scan].serial != .max else { return .serialExhausted }
      scan = parties[scan].nextFree
    }

    for _ in 0..<Int(count) {
      let slot = state.pointee.partyFreeHead
      guard slot != -1 else {
        preconditionFailure("validated phaser registration batch lost its free prefix")
      }
      state.pointee.partyFreeHead = parties[slot].nextFree
      parties[slot].serial &+= 1
      parties[slot].active = true
      parties[slot].nextFree = -1
      parties[slot].arrivedGeneration = .max
      state.pointee.registered &+= 1
      publish(PhaserRegistration(slot: slot, serial: parties[slot].serial))
    }
    return .registered(count: count)
  }

  /// Register a caller-selected batch of parties as one serialized edge in
  /// the generation currently collecting arrivals. The complete batch is
  /// validated before mutation: capacity exhaustion, serial exhaustion and a
  /// zero count change no registration and run no callback. On success every
  /// exact capability is passed to `publish` in fixed-slot allocation order
  /// before the gate edge ends. `publish` runs inside synchronization gates,
  /// so it must be bounded, non-sleeping, non-faulting and non-allocating
  /// fixed work such as copying the capability into caller-pinned machine
  /// registration storage.
  ///
  /// Newly registered parties have not arrived, so the batch itself never
  /// completes the generation. Atomic admission means unrelated arrival or
  /// retirement cannot interleave between members of a machine population
  /// whose registration is already known to be one fixed batch.
  @_semantics("tarwin.context.any")
  public borrowing func registerBatch(
    pause: () -> Void = {},
    count: UInt32,
    publish: (PhaserRegistration) -> Void
  ) -> PhaserRegisterBatchResult {
    gate.lock(pause: pause)
    let result = registerBatchCritical(count: count, publish: publish)
    gate.unlock()
    return result
  }

  /// Interrupt-safe form of `registerBatch`. Prefix validation, every fixed
  /// table admission and the complete capability publication sequence are
  /// one architecture-masked generation-gate edge.
  @_semantics("tarwin.context.any")
  public borrowing func registerBatchInterrupts(
    pause: () -> Void = {},
    count: UInt32,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    publish: (PhaserRegistration) -> Void
  ) -> PhaserRegisterBatchResult {
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = registerBatchCritical(count: count, publish: publish)
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  // Caller holds the outer generation gate.
  @_semantics("tarwin.context.any")
  private borrowing func deregisterCritical(
    _ registration: PhaserRegistration,
    release: (WaitWake) -> Void
  ) -> PhaserDeregisterResult {
    guard validRegistration(registration) else { return .invalid }
    parties[registration.slot].active = false
    parties[registration.slot].nextFree = state.pointee.partyFreeHead
    state.pointee.partyFreeHead = registration.slot
    state.pointee.registered &-= 1

    if state.pointee.arrived >= state.pointee.registered {
      let completion = completeCritical(release: release)
      return .completed(generation: completion.generation, releases: completion.releases)
    }
    return .deregistered
  }

  /// Retire one live registration. If it had not arrived, the current
  /// generation's denominator decreases. If it had arrived, that committed
  /// numerator remains counted; in both cases the generation completes when
  /// every remaining registration has arrived. `release` receives frozen FIFO
  /// evidence inside the gate and must be bounded fixed work.
  @_semantics("tarwin.context.any")
  public borrowing func deregister(
    pause: () -> Void = {},
    _ registration: PhaserRegistration,
    release: (WaitWake) -> Void = { _ in }
  ) -> PhaserDeregisterResult {
    gate.lock(pause: pause)
    let result = deregisterCritical(registration, release: release)
    gate.unlock()
    return result
  }

  /// Interrupt-safe form of `deregister`. Retirement, denominator reduction,
  /// completion, reset and the complete FIFO release batch are one masked edge.
  @_semantics("tarwin.context.any")
  public borrowing func deregisterInterrupts(
    pause: () -> Void = {},
    _ registration: PhaserRegistration,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    release: (WaitWake) -> Void = { _ in }
  ) -> PhaserDeregisterResult {
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = deregisterCritical(registration, release: release)
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  // Caller holds the outer generation gate. Active records always carry
  // `nextFree == -1`; while the batch is validated, `-2` is a private
  // duplicate-detection mark. The mark is either overwritten by retirement
  // or exactly retracted on refusal, so failed validation remains externally
  // non-destructive without allocation or a capacity-sized scratch bitmap.
  @_semantics("tarwin.context.any")
  private borrowing func deregisterBatchCritical(
    _ registrations: UnsafeBufferPointer<PhaserRegistration>,
    release: (WaitWake) -> Void
  ) -> PhaserDeregisterBatchResult {
    guard registrations.count != 0 else { return .invalid }

    for index in 0..<registrations.count {
      guard validRegistration(unsafe registrations[index]) else {
        return .invalidRegistration(index: index)
      }
    }

    for index in 0..<registrations.count {
      let registration = unsafe registrations[index]
      if parties[registration.slot].nextFree == -2 {
        for prior in 0..<index {
          parties[unsafe registrations[prior].slot].nextFree = -1
        }
        return .invalidRegistration(index: index)
      }
      parties[registration.slot].nextFree = -2
    }

    for index in 0..<registrations.count {
      let registration = unsafe registrations[index]
      parties[registration.slot].active = false
      parties[registration.slot].nextFree = state.pointee.partyFreeHead
      state.pointee.partyFreeHead = registration.slot
      state.pointee.registered &-= 1
    }

    if state.pointee.arrived >= state.pointee.registered {
      let completion = completeCritical(release: release)
      return .completed(generation: completion.generation, releases: completion.releases)
    }
    return .deregistered(count: registrations.count)
  }

  /// Retire a caller-selected batch of live registrations as one serialized
  /// edge. Input storage must be initialized and pinned for the call. Every
  /// capability is validated before any retirement; a zero-length input, a
  /// stale or malformed capability, or a repeated live capability is refused
  /// without changing the phaser. Duplicate detection uses fixed metadata
  /// already present in the registration table, keeping the edge linear in
  /// the batch rather than quadratic in machine population size.
  ///
  /// Unlike repeated single retirements, intermediate denominator reductions
  /// cannot complete the generation. The batch first retires the whole
  /// population, then performs exactly one denominator test; if it completes
  /// the generation, `release` receives the frozen FIFO evidence inside the
  /// same gate and must be bounded, non-sleeping, non-faulting and
  /// non-allocating fixed work.
  @_semantics("tarwin.context.any")
  public borrowing func deregisterBatch(
    pause: () -> Void = {},
    _ registrations: UnsafeBufferPointer<PhaserRegistration>,
    release: (WaitWake) -> Void = { _ in }
  ) -> PhaserDeregisterBatchResult {
    gate.lock(pause: pause)
    let result = unsafe deregisterBatchCritical(registrations, release: release)
    gate.unlock()
    return result
  }

  /// Interrupt-safe form of `deregisterBatch`. Validation, duplicate marking,
  /// retirement, the single post-batch generation test and release publication
  /// are one architecture-masked generation-gate edge.
  @_semantics("tarwin.context.any")
  public borrowing func deregisterBatchInterrupts(
    pause: () -> Void = {},
    _ registrations: UnsafeBufferPointer<PhaserRegistration>,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    release: (WaitWake) -> Void = { _ in }
  ) -> PhaserDeregisterBatchResult {
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = unsafe deregisterBatchCritical(registrations, release: release)
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  // Caller holds the outer generation gate.
  @_semantics("tarwin.context.any")
  private borrowing func arriveCritical(
    _ registration: PhaserRegistration,
    thread: UInt64,
    context: UInt64,
    release: (WaitWake) -> Void
  ) -> PhaserArriveResult {
    guard thread != 0, validRegistration(registration) else { return .invalid }
    let generation = state.pointee.generation
    guard parties[registration.slot].arrivedGeneration != generation else {
      return .alreadyArrived
    }

    let nextCount = state.pointee.arrived + 1
    if nextCount == state.pointee.registered {
      parties[registration.slot].arrivedGeneration = generation
      let completion = completeCritical(release: release)
      return .completed(generation: completion.generation, releases: completion.releases)
    }

    guard let ticket = queue.prepare(thread: thread, context: context) else {
      return .full
    }
    parties[registration.slot].arrivedGeneration = generation
    state.pointee.arrived = nextCount
    return .queued(PhaserTicket(
      generation: generation, registration: registration, wait: ticket))
  }

  /// Commit one arrival for a live registration. `.queued` is the exact ticket
  /// a scheduler parks; `.completed` means this caller released the generation
  /// and continues immediately. A registration can contribute at most once per
  /// generation and may arrive in its successor after completion.
  @_semantics("tarwin.context.any")
  public borrowing func arrive(
    pause: () -> Void = {},
    _ registration: PhaserRegistration,
    thread: UInt64,
    context: UInt64,
    release: (WaitWake) -> Void = { _ in }
  ) -> PhaserArriveResult {
    gate.lock(pause: pause)
    let result = arriveCritical(
      registration, thread: thread, context: context, release: release)
    gate.unlock()
    return result
  }

  /// Interrupt-safe form of `arrive`. Validation, duplicate suppression,
  /// admission, generation completion, reset and FIFO release publication are
  /// one masked edge. The scheduler transition represented by each release
  /// remains outside this primitive even though its evidence is published here.
  @_semantics("tarwin.context.any")
  public borrowing func arriveInterrupts(
    pause: () -> Void = {},
    _ registration: PhaserRegistration,
    thread: UInt64,
    context: UInt64,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    release: (WaitWake) -> Void = { _ in }
  ) -> PhaserArriveResult {
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = arriveCritical(
      registration, thread: thread, context: context, release: release)
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  // Caller holds the outer generation gate.
  @_semantics("tarwin.context.any")
  private borrowing func cancelCritical(_ ticket: PhaserTicket) -> Bool {
    guard queue.cancel(ticket.wait) else { return false }
    state.pointee.arrived -= 1
    // Retraction makes the contribution as absent as if admission had never
    // completed. When the same live registration is still present, clear its
    // duplicate-arrival mark so the participant can retry this generation.
    // A replacement registration carries a new serial and is deliberately not
    // affected by cancellation of its predecessor's still-queued contribution.
    if validRegistration(ticket.registration),
      parties[ticket.registration.slot].arrivedGeneration == ticket.generation
    {
      parties[ticket.registration.slot].arrivedGeneration = .max
    }
    return true
  }

  /// Retract one still-queued arrival. True means timeout or cancellation won
  /// before generation completion and the arrival no longer counts. False
  /// means the ticket is stale or generation completion had already won; for a
  /// ticket known to be live, the blocking adapter treats false as release.
  @_semantics("tarwin.context.any")
  public borrowing func cancel(
    pause: () -> Void = {}, _ ticket: PhaserTicket
  ) -> Bool {
    gate.lock(pause: pause)
    let removed = cancelCritical(ticket)
    gate.unlock()
    return removed
  }

  /// Interrupt-safe form of `cancel`. Ticket-generation validation, count
  /// retraction and queue-list surgery occur in the same masked edge.
  @_semantics("tarwin.context.any")
  public borrowing func cancelInterrupts(
    pause: () -> Void = {},
    _ ticket: PhaserTicket,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> Bool {
    let interruptTicket = gate.lockInterrupts(mask: mask, pause: pause)
    let removed = cancelCritical(ticket)
    gate.unlockInterrupts(interruptTicket, restore: restore)
    return removed
  }

  // Caller holds the outer generation gate.
  @_semantics("tarwin.context.any")
  private borrowing func snapshotCritical() -> KernelPhaserSnapshot {
    KernelPhaserSnapshot(
      generation: state.pointee.generation,
      registered: state.pointee.registered,
      arrived: state.pointee.arrived,
      queued: queue.queuedCount(),
      capacity: parties.count)
  }

  /// Exact constant-time diagnostic state serialized with registration,
  /// arrival, completion and cancellation rather than assembled from racy
  /// counter samples.
  @_semantics("tarwin.context.any")
  public borrowing func snapshot() -> KernelPhaserSnapshot {
    gate.lock()
    let snapshot = snapshotCritical()
    gate.unlock()
    return snapshot
  }

  /// Interrupt-safe form of `snapshot`.
  @_semantics("tarwin.context.any")
  public borrowing func snapshotInterrupts(
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> KernelPhaserSnapshot {
    let ticket = gate.lockInterrupts(mask: mask)
    let snapshot = snapshotCritical()
    gate.unlockInterrupts(ticket, restore: restore)
    return snapshot
  }

  /// Complete scheduler-boundary blocking arrival. Admission and generation
  /// accounting are performed by the primitive; `machine` performs only the
  /// thread-state transition for the exact ticket. Timeout and cancellation
  /// are linearized by `cancel` after the machine resumes, so release that
  /// already won is never erased by a late scheduler edge.
  @_semantics("tarwin.context.any")
  public borrowing func arriveBlocking<M: WaitQueueBlockingMachine>(
    _ registration: PhaserRegistration,
    thread: UInt64,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M
  ) -> BlockingPhaserEnd {
    switch arrive(
      pause: pause, registration, thread: thread, context: context,
      release: { machine.wakeWait($0) })
    {
    case .completed:
      return .released
    case .alreadyArrived:
      return .alreadyArrived
    case .full:
      return .full
    case .invalid:
      return .invalid
    case .queued(let ticket):
      switch machine.parkWait(ticket.wait, deadline: deadline) {
      case .woken:
        return .released
      case .timeout:
        return cancel(pause: pause, ticket) ? .timeout : .released
      case .cancelled:
        return cancel(pause: pause, ticket) ? .cancelled : .released
      }
    }
  }

  /// Interrupt-safe admission and cancellation form of `arriveBlocking`. The
  /// park itself remains a thread-context scheduler operation; `mask` and
  /// `restore` wrap only generation-gate critical sections.
  @_semantics("tarwin.context.any")
  public borrowing func arriveBlockingInterrupts<M: WaitQueueBlockingMachine>(
    _ registration: PhaserRegistration,
    thread: UInt64,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> BlockingPhaserEnd {
    switch arriveInterrupts(
      pause: pause, registration, thread: thread, context: context,
      mask: mask, restore: restore,
      release: { machine.wakeWait($0) })
    {
    case .completed:
      return .released
    case .alreadyArrived:
      return .alreadyArrived
    case .full:
      return .full
    case .invalid:
      return .invalid
    case .queued(let ticket):
      switch machine.parkWait(ticket.wait, deadline: deadline) {
      case .woken:
        return .released
      case .timeout:
        return cancelInterrupts(pause: pause, ticket, mask: mask, restore: restore)
          ? .timeout : .released
      case .cancelled:
        return cancelInterrupts(pause: pause, ticket, mask: mask, restore: restore)
          ? .cancelled : .released
      }
    }
  }

  /// Scheduler-boundary form of `deregister`, forwarding every frozen release
  /// to the machine in the same FIFO order the primitive publishes it.
  @_semantics("tarwin.context.any")
  public borrowing func deregisterBlocking<M: WaitQueueBlockingMachine>(
    _ registration: PhaserRegistration,
    pause: () -> Void = {},
    machine: inout M
  ) -> PhaserDeregisterResult {
    deregister(pause: pause, registration, release: { machine.wakeWait($0) })
  }

  /// Interrupt-safe form of `deregisterBlocking`.
  @_semantics("tarwin.context.any")
  public borrowing func deregisterBlockingInterrupts<M: WaitQueueBlockingMachine>(
    _ registration: PhaserRegistration,
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> PhaserDeregisterResult {
    deregisterInterrupts(
      pause: pause, registration, mask: mask, restore: restore,
      release: { machine.wakeWait($0) })
  }

  /// Scheduler-boundary form of `deregisterBatch`, forwarding the single
  /// post-batch generation completion's exact FIFO release batch to the
  /// machine in publication order.
  @_semantics("tarwin.context.any")
  public borrowing func deregisterBatchBlocking<M: WaitQueueBlockingMachine>(
    _ registrations: UnsafeBufferPointer<PhaserRegistration>,
    pause: () -> Void = {},
    machine: inout M
  ) -> PhaserDeregisterBatchResult {
    unsafe deregisterBatch(
      pause: pause, registrations,
      release: { machine.wakeWait($0) })
  }

  /// Interrupt-safe form of `deregisterBatchBlocking`. The primitive's one
  /// mask covers validation, retirement, completion and release publication;
  /// forwarding remains the bounded fixed evidence operation required of the
  /// machine.
  @_semantics("tarwin.context.any")
  public borrowing func deregisterBatchBlockingInterrupts<M: WaitQueueBlockingMachine>(
    _ registrations: UnsafeBufferPointer<PhaserRegistration>,
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> PhaserDeregisterBatchResult {
    unsafe deregisterBatchInterrupts(
      pause: pause, registrations, mask: mask, restore: restore,
      release: { machine.wakeWait($0) })
  }

  /// Run `body` with exactly one live dynamic-phase registration and retire
  /// that registration before returning, including when the body throws.
  /// Registration itself never parks: `.full` and `.serialExhausted` are the
  /// exact non-scoped admission evidence and run no body. The body receives
  /// the capability so it can arrive in the generation whose membership it
  /// joined; copying that capability out of the body does not extend its
  /// lifetime, because retirement before the result makes every escaped copy
  /// stale evidence. The scoped composition owns that retirement edge:
  /// independently deregistering the live capability inside the body is an
  /// ownership contradiction and traps when the deferred edge runs.
  ///
  /// The deferred retirement is the ordinary exact deregistration edge. If
  /// reducing the denominator completes the generation — including the case
  /// in which the scoped party had already committed its own arrival — every
  /// frozen FIFO release is forwarded to the same machine before the result
  /// or error escapes. `.invalid` of that retirement after a proven admission
  /// is fixed-table corruption rather than body evidence and traps.
  @_semantics("tarwin.context.any")
  public borrowing func withRegistrationBlocking<M: WaitQueueBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    machine: inout M,
    _ body: (PhaserRegistration) throws -> R
  ) rethrows -> BlockingScopedPhaserRegistrationResult<R> {
    switch register(pause: pause) {
    case .registered(let registration):
      defer {
        switch deregisterBlocking(registration, pause: pause, machine: &machine) {
        case .deregistered, .completed:
          break
        case .invalid:
          preconditionFailure("scoped phaser retirement contradicted proven registration")
        }
      }
      return .completed(try body(registration))
    case .full:
      return .full
    case .serialExhausted:
      return .serialExhausted
    }
  }

  /// Interrupt-safe form of `withRegistrationBlocking`. The mask/restore
  /// pair wraps only the generation-gate sections of registration admission
  /// and deferred retirement, exactly as in the underlying interrupt forms.
  /// Release evidence callbacks remain the bounded fixed work those edges
  /// already perform inside their gates; the scheduler transition they
  /// represent and the arbitrary caller body are outside the mask.
  @_semantics("tarwin.context.any")
  public borrowing func withRegistrationBlockingInterrupts<M: WaitQueueBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: (PhaserRegistration) throws -> R
  ) rethrows -> BlockingScopedPhaserRegistrationResult<R> {
    switch registerInterrupts(pause: pause, mask: mask, restore: restore) {
    case .registered(let registration):
      defer {
        switch deregisterBlockingInterrupts(
          registration, pause: pause, machine: &machine,
          mask: mask, restore: restore)
        {
        case .deregistered, .completed:
          break
        case .invalid:
          preconditionFailure("scoped phaser retirement contradicted proven registration")
        }
      }
      return .completed(try body(registration))
    case .full:
      return .full
    case .serialExhausted:
      return .serialExhausted
    }
  }

  /// Run `body` with one atomically admitted batch of live dynamic-phase
  /// registrations and retire exactly that batch before returning, including
  /// when the body throws. `registrations` is caller-pinned output storage
  /// whose length is the batch size; admission writes every capability to it
  /// in fixed-slot allocation order before the body receives the same storage
  /// as initialized read-only input. The body and every nested operation it
  /// invokes must not mutate or independently retire those capabilities or
  /// their storage: the scoped composition owns the complete batch retirement
  /// edge, and contradiction of the proven live input traps as fixed-table or
  /// storage corruption.
  ///
  /// Batch admission never parks, so refusal is immediate evidence rather
  /// than timeout or cancellation. The deferred retirement is the atomic
  /// `deregisterBatch` edge, not a loop of independent retirements: the
  /// complete population leaves before one denominator test runs, and any
  /// resulting FIFO release batch is forwarded to the same machine before the
  /// result or error escapes. Empty or unrepresentably large storage is
  /// `.invalid` and admits nothing.
  @_semantics("tarwin.context.any")
  public borrowing func withRegistrationBatchBlocking<M: WaitQueueBlockingMachine, R: ~Copyable>(
    _ registrations: UnsafeMutableBufferPointer<PhaserRegistration>,
    pause: () -> Void = {},
    machine: inout M,
    _ body: (UnsafeBufferPointer<PhaserRegistration>) throws -> R
  ) rethrows -> BlockingScopedPhaserRegistrationBatchResult<R> {
    guard registrations.count != 0, registrations.count <= Int(UInt32.max) else {
      return .invalid
    }
    var written = 0
    let admission = registerBatch(
      pause: pause,
      count: UInt32(registrations.count),
      publish: { registration in
        unsafe registrations[written] = registration
        written += 1
      })

    switch admission {
    case .registered(let count):
      precondition(
        count == UInt32(registrations.count) && written == registrations.count,
        "phaser registration batch publication count contradicted its admission edge")
      defer {
        let live = UnsafeBufferPointer(registrations)
        switch unsafe deregisterBatchBlocking(live, pause: pause, machine: &machine) {
        case .deregistered, .completed:
          break
        case .invalid, .invalidRegistration:
          preconditionFailure("scoped phaser batch retirement contradicted proven registrations")
        }
      }
      return unsafe .completed(try body(UnsafeBufferPointer(registrations)))
    case .full:
      return .full
    case .serialExhausted:
      return .serialExhausted
    case .invalid:
      preconditionFailure("validated phaser registration batch storage became invalid")
    }
  }

  /// Interrupt-safe form of `withRegistrationBatchBlocking`. Masking is
  /// exactly that of the underlying atomic admission and retirement batches:
  /// validation, capability publication, retirement, generation completion
  /// and frozen release forwarding occur inside their gates, while the caller
  /// body and the scheduler transitions represented by forwarded evidence are
  /// outside every architecture mask.
  @_semantics("tarwin.context.any")
  public borrowing func withRegistrationBatchBlockingInterrupts<M: WaitQueueBlockingMachine, R: ~Copyable>(
    _ registrations: UnsafeMutableBufferPointer<PhaserRegistration>,
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: (UnsafeBufferPointer<PhaserRegistration>) throws -> R
  ) rethrows -> BlockingScopedPhaserRegistrationBatchResult<R> {
    guard registrations.count != 0, registrations.count <= Int(UInt32.max) else {
      return .invalid
    }
    var written = 0
    let admission = registerBatchInterrupts(
      pause: pause,
      count: UInt32(registrations.count),
      mask: mask,
      restore: restore,
      publish: { registration in
        unsafe registrations[written] = registration
        written += 1
      })

    switch admission {
    case .registered(let count):
      precondition(
        count == UInt32(registrations.count) && written == registrations.count,
        "phaser registration batch publication count contradicted its admission edge")
      defer {
        let live = UnsafeBufferPointer(registrations)
        switch unsafe deregisterBatchBlockingInterrupts(
          live, pause: pause, machine: &machine, mask: mask, restore: restore)
        {
        case .deregistered, .completed:
          break
        case .invalid, .invalidRegistration:
          preconditionFailure("scoped phaser batch retirement contradicted proven registrations")
        }
      }
      return unsafe .completed(try body(UnsafeBufferPointer(registrations)))
    case .full:
      return .full
    case .serialExhausted:
      return .serialExhausted
    case .invalid:
      preconditionFailure("validated phaser registration batch storage became invalid")
    }
  }

  /// Run `body` as the phase work represented by one registered party and
  /// arrive through the ordinary blocking adapter before returning,
  /// including when the body throws. A zero thread identifier or a
  /// registration already dead at entry is refused before the body runs:
  /// neither can ever constitute a party of the generation, and registration
  /// death is terminal because retirement never reverses and serials never
  /// regress. Entry validation is one exact generation-gate edge; it does
  /// not sample statistics and it does not close the race against a
  /// retirement that lands after it, because no validation can.
  ///
  /// Otherwise the body runs outside every primitive gate, after which the
  /// scope arrives, parks as needed and resolves timeout or cancellation
  /// exactly as `arriveBlocking` does. Normal return pairs the body value
  /// with the exact arrival evidence. Timeout or cancellation therefore
  /// still carries that value: the work happened, but its arrival was
  /// retracted and does not count toward the generation. `.invalidRegistration`
  /// likewise carries the value: entry validation proved the capability
  /// live, so invalid evidence at the arrival edge means retirement won the
  /// interleaving race. `.alreadyArrived` means the generation already held
  /// this registration's one committed contribution; the duplicate was not
  /// counted and the body result is exact evidence of redundant work, never
  /// of double accounting. On throwing return the same arrival and
  /// resolution happen before the error escapes, so participant failure
  /// cannot silently leave the generation's other parties waiting for an
  /// arrival the composition had already represented as complete.
  @_semantics("tarwin.context.any")
  public borrowing func withArrivalBlocking<M: WaitQueueBlockingMachine, R: ~Copyable>(
    _ registration: PhaserRegistration,
    thread: UInt64,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedPhaserArrivalResult<R> {
    guard thread != 0 else { return .invalid }
    gate.lock(pause: pause)
    let live = validRegistration(registration)
    gate.unlock()
    guard live else { return .invalid }
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = arriveBlocking(
          registration, thread: thread, context: context, pause: pause,
          deadline: deadline, machine: &machine)
      }
    }
    let value = try body()
    bodySucceeded = true

    switch arriveBlocking(
      registration, thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &machine)
    {
    case .released:
      return .released(value)
    case .timeout:
      return .timeout(value)
    case .cancelled:
      return .cancelled(value)
    case .alreadyArrived:
      return .alreadyArrived(value)
    case .full:
      return .full(value)
    case .invalid:
      return .invalidRegistration(value)
    }
  }

  /// Interrupt-safe form of `withArrivalBlocking`. Entry validation,
  /// primitive admission, generation completion and timeout/cancellation
  /// retraction use the exact mask/restore pairs of the underlying interrupt
  /// forms. The caller body and the host scheduler park are never
  /// architecture-masked.
  @_semantics("tarwin.context.any")
  public borrowing func withArrivalBlockingInterrupts<M: WaitQueueBlockingMachine, R: ~Copyable>(
    _ registration: PhaserRegistration,
    thread: UInt64,
    context: UInt64,
    pause: () -> Void = {},
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedPhaserArrivalResult<R> {
    guard thread != 0 else { return .invalid }
    let validationTicket = gate.lockInterrupts(mask: mask, pause: pause)
    let live = validRegistration(registration)
    gate.unlockInterrupts(validationTicket, restore: restore)
    guard live else { return .invalid }
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = arriveBlockingInterrupts(
          registration, thread: thread, context: context, pause: pause,
          deadline: deadline, machine: &machine,
          mask: mask, restore: restore)
      }
    }
    let value = try body()
    bodySucceeded = true

    switch arriveBlockingInterrupts(
      registration, thread: thread, context: context, pause: pause,
      deadline: deadline, machine: &machine,
      mask: mask, restore: restore)
    {
    case .released:
      return .released(value)
    case .timeout:
      return .timeout(value)
    case .cancelled:
      return .cancelled(value)
    case .alreadyArrived:
      return .alreadyArrived(value)
    case .full:
      return .full(value)
    case .invalid:
      return .invalidRegistration(value)
    }
  }

  /// Run `body` as the final work of one retiring dynamic-phase party and
  /// retire its registration through the ordinary blocking adapter before
  /// returning, including when the body throws. A registration already dead
  /// at entry is refused before the body runs: retirement is terminal and
  /// serials never regress, so such a capability can never be retired by
  /// this or any later edge, and entry validation — one exact constant-time
  /// generation-gate edge — is proof rather than a statistical sample. The
  /// race against a retirement that lands after entry validation cannot be
  /// closed by any validation; when it is lost, the deferred edge's invalid
  /// answer is exact evidence and the result carries the body value as
  /// `.invalidRegistration`.
  ///
  /// Otherwise the body runs outside every primitive gate, after which the
  /// scope performs exactly one retirement edge, forwarding every frozen
  /// FIFO release to the same machine when the denominator reduction
  /// completes the generation. Normal return pairs the body value with the
  /// exact retirement evidence. On throwing return the same retirement
  /// happens before the error escapes: party failure cannot strand the
  /// generation's remaining parties behind a denominator the composition
  /// had already represented as ending, and the caller neither re-enters
  /// nor compensates the edge because retirement is exactly-once terminal
  /// state rather than transferrable ownership.
  ///
  /// Independently retiring the same live capability inside the body is not
  /// an ownership contradiction of the scope — capabilities are copyable
  /// machine evidence with no owner identity — but it deterministically
  /// loses the race, producing `.invalidRegistration` paired with the body
  /// result.
  @_semantics("tarwin.context.any")
  public borrowing func withDeregistrationBlocking<M: WaitQueueBlockingMachine, R: ~Copyable>(
    _ registration: PhaserRegistration,
    pause: () -> Void = {},
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedPhaserDeregistrationResult<R> {
    gate.lock(pause: pause)
    let live = validRegistration(registration)
    gate.unlock()
    guard live else { return .invalid }
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = deregisterBlocking(registration, pause: pause, machine: &machine)
      }
    }
    let value = try body()
    bodySucceeded = true

    switch deregisterBlocking(registration, pause: pause, machine: &machine) {
    case .deregistered:
      return .deregistered(value)
    case .completed(let generation, let releases):
      return .completed(value, generation: generation, releases: releases)
    case .invalid:
      return .invalidRegistration(value)
    }
  }

  /// Interrupt-safe form of `withDeregistrationBlocking`. Entry validation
  /// and the deferred retirement edge — denominator reduction, generation
  /// completion, reset and frozen release publication — use the exact
  /// mask/restore pairs of the underlying interrupt forms. The caller body
  /// and the scheduler transitions represented by forwarded evidence are
  /// never architecture-masked.
  @_semantics("tarwin.context.any")
  public borrowing func withDeregistrationBlockingInterrupts<M: WaitQueueBlockingMachine, R: ~Copyable>(
    _ registration: PhaserRegistration,
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedPhaserDeregistrationResult<R> {
    let validationTicket = gate.lockInterrupts(mask: mask, pause: pause)
    let live = validRegistration(registration)
    gate.unlockInterrupts(validationTicket, restore: restore)
    guard live else { return .invalid }
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = deregisterBlockingInterrupts(
          registration, pause: pause, machine: &machine,
          mask: mask, restore: restore)
      }
    }
    let value = try body()
    bodySucceeded = true

    switch deregisterBlockingInterrupts(
      registration, pause: pause, machine: &machine,
      mask: mask, restore: restore)
    {
    case .deregistered:
      return .deregistered(value)
    case .completed(let generation, let releases):
      return .completed(value, generation: generation, releases: releases)
    case .invalid:
      return .invalidRegistration(value)
    }
  }

  /// Run `body` as the final collective work of one retiring dynamic-phase
  /// population and retire exactly the caller's input batch through the
  /// atomic batch edge before returning, including when the body throws.
  /// Empty input storage is `.invalid` before the body runs: a zero-length
  /// batch's invalidity depends on neither the body nor live state. Input
  /// storage is the batch itself, initialized and pinned before entry and
  /// neither mutated nor independently retired until the deferred edge
  /// completes; the primitive copies no defensive batch because scoped
  /// kernel sections cannot allocate.
  ///
  /// Every other validation — staleness, malformation and duplication — is
  /// the input-linear exact work of the atomic edge itself. The edge is
  /// all-or-nothing and non-destructive, so its refusal after the body is
  /// complete evidence: no registration was retired, the named input index
  /// is exact and the body result is carried because the collective work
  /// already happened. Pre-scanning the batch at entry would double the
  /// linear cost without adding exactness, because no entry scan can close
  /// the race against a concurrent retirement; the composition instead pays
  /// validation exactly once, inside the edge that consumes it. The single
  /// post-batch denominator test, generation completion and frozen FIFO
  /// release forwarding are exactly those of `deregisterBatchBlocking`.
  @_semantics("tarwin.context.any")
  public borrowing func withDeregistrationBatchBlocking<M: WaitQueueBlockingMachine, R: ~Copyable>(
    _ registrations: UnsafeBufferPointer<PhaserRegistration>,
    pause: () -> Void = {},
    machine: inout M,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedPhaserDeregistrationBatchResult<R> {
    guard registrations.count != 0 else { return .invalid }
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = unsafe deregisterBatchBlocking(registrations, pause: pause, machine: &machine)
      }
    }
    let value = try body()
    bodySucceeded = true

    switch unsafe deregisterBatchBlocking(registrations, pause: pause, machine: &machine) {
    case .deregistered(let count):
      return .deregistered(value, count: count)
    case .completed(let generation, let releases):
      return .completed(value, generation: generation, releases: releases)
    case .invalid:
      preconditionFailure("validated nonempty phaser deregistration batch became empty")
    case .invalidRegistration(let index):
      return .invalidRegistration(value, index: index)
    }
  }

  /// Interrupt-safe form of `withDeregistrationBatchBlocking`. The
  /// primitive's one mask covers validation, duplicate marking, retirement,
  /// the single post-batch generation test and frozen release publication,
  /// exactly as in `deregisterBatchBlockingInterrupts`. The caller body and
  /// the scheduler transitions represented by forwarded evidence are never
  /// architecture-masked.
  @_semantics("tarwin.context.any")
  public borrowing func withDeregistrationBatchBlockingInterrupts<M: WaitQueueBlockingMachine, R: ~Copyable>(
    _ registrations: UnsafeBufferPointer<PhaserRegistration>,
    pause: () -> Void = {},
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> BlockingScopedPhaserDeregistrationBatchResult<R> {
    guard registrations.count != 0 else { return .invalid }
    var bodySucceeded = false
    defer {
      if !bodySucceeded {
        _ = unsafe deregisterBatchBlockingInterrupts(
          registrations, pause: pause, machine: &machine,
          mask: mask, restore: restore)
      }
    }
    let value = try body()
    bodySucceeded = true

    switch unsafe deregisterBatchBlockingInterrupts(
      registrations, pause: pause, machine: &machine,
      mask: mask, restore: restore)
    {
    case .deregistered(let count):
      return .deregistered(value, count: count)
    case .completed(let generation, let releases):
      return .completed(value, generation: generation, releases: releases)
    case .invalid:
      preconditionFailure("validated nonempty phaser deregistration batch became empty")
    case .invalidRegistration(let index):
      return .invalidRegistration(value, index: index)
    }
  }
}
