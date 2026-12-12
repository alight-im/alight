/// Per-CPU mailbox for one translation-shootdown generation. The coordinator
/// publishes an odd request ticket before signalling the CPU; the CPU records
/// completion only after its local invalidation and architecture-required
/// synchronization have finished. Tickets never wrap in practice because the
/// machine is stopped if the finite monotonic space is exhausted, and stale
/// even cancellation values are never servable requests.
@safe
public struct KernelTranslationShootdownCpuState: ~Copyable, Sendable {
  private let requested = KernelAtomicUInt64(0)
  private let completed = KernelAtomicUInt64(0)

  @_semantics("tarwin.context.any")
  public init() {}

  @_semantics("tarwin.context.any")
  private static func publishMaximum(
    _ atomic: borrowing KernelAtomicUInt64, _ value: UInt64
  ) {
    while true {
      let old = atomic.loadAcquire()
      if old >= value { return }
      if atomic.compareExchangeSeqCst(expected: old, desired: value).exchanged { return }
    }
  }

  /// Publish a newer generation request. Requests to one mailbox are
  /// serialized by the coordinator reservation, while cancellation can race a
  /// target that is already servicing the older ticket.
  @_semantics("tarwin.context.any")
  borrowing func request(_ ticket: UInt64) {
    Self.publishMaximum(requested, ticket)
  }

  /// Withdraw exactly `ticket`, replacing it with the following even value.
  /// A newer retry request is never moved backwards. Cancellation is what
  /// makes an abandoned generation explicit uncertainty rather than work a
  /// target can later present as evidence.
  @_semantics("tarwin.context.any")
  borrowing func cancelRequest(_ ticket: UInt64) {
    while true {
      let current = requested.loadSeqCst()
      guard current == ticket else { return }
      if requested.compareExchangeSeqCst(expected: ticket, desired: ticket + 1).exchanged {
        return
      }
    }
  }

  @_semantics("tarwin.context.any")
  borrowing func requestedTicket() -> UInt64 {
    requested.loadAcquire()
  }

  @_semantics("tarwin.context.any")
  borrowing func completedTicket() -> UInt64 {
    completed.loadAcquire()
  }

  /// Record that this CPU invalidated through `ticket`. Equality with the
  /// current request is required: an acknowledgment for an abandoned or
  /// superseded generation is not evidence for a retry merely because the
  /// retry happens to be numerically newer. The post-write request sample is
  /// the acknowledgment's conservative linearization check.
  @_semantics("tarwin.context.any")
  @discardableResult
  public borrowing func acknowledge(_ ticket: UInt64) -> Bool {
    guard ticket & 1 == 1, ticket == requested.loadAcquire() else { return false }
    Self.publishMaximum(completed, ticket)
    return ticket == requested.loadSeqCst()
  }
}

/// Stable reference to one per-CPU shootdown mailbox. The referenced storage
/// is normally a kcore per-CPU variable; it must remain initialized and pinned
/// for the coordinator's lifetime. Unchecked sendability represents that raw
/// lifetime boundary only: every mutable word inside the mailbox is atomic.
@safe
public struct KernelTranslationShootdownCpuReference: @unchecked Sendable {
  public let state: UnsafePointer<KernelTranslationShootdownCpuState>

  // Invariant: the caller vouches that `state` names an initialized mailbox
  // that outlives every coordinator using this reference. Forming the
  // reference dereferences nothing.
  @_semantics("tarwin.context.any")
  public init(_ state: UnsafePointer<KernelTranslationShootdownCpuState>) {
    unsafe self.state = state
  }
}

/// Result of starting one translation shootdown.
public enum KernelTranslationShootdownStart: Equatable, Sendable {
  /// Every captured target is already invalidated. The ticket is complete.
  case complete(UInt64)
  /// One or more remote invalidations are still owed; poll completion before
  /// reusing backing whose translation was invalidated.
  case pending(UInt64)
  /// Another generation still owns the coordinator reservation.
  case busy
  /// The CPU table, initiating index or explicit target list is malformed.
  case invalid
  /// An architecture operation or signal-refusal made the outcome uncertain.
  /// The coordinator is idle again, but this is never completion evidence.
  case failed
}

/// Completion evidence for the coordinator's newest published generation.
public enum KernelTranslationShootdownCompletion: Equatable, Sendable {
  /// No generation is active. Idle is not evidence that an abandoned or
  /// failed invalidation completed.
  case idle
  case pending(UInt64)
  case complete(UInt64)
}

/// Result of abandoning a published generation. Abandonment is a machine
/// ownership decision, not evidence: backing protected by the abandoned
/// generation remains unsafe until a repair shootdown completes.
public enum KernelTranslationShootdownAbandonment: Equatable, Sendable {
  case idle
  /// Every captured target had acknowledged before withdrawal, so the
  /// generation was completed normally instead.
  case complete(UInt64)
  /// The exact ticket was withdrawn. `unacknowledged` counts captured target
  /// entries that had not acknowledged in the pre-withdrawal scan; duplicate
  /// entries are counted separately because they were signalled separately.
  case abandoned(ticket: UInt64, unacknowledged: Int)
}

/// Bounded progress evidence for one active generation. Counts are captured
/// target entries, not unique CPUs: duplicate explicit entries were signalled
/// separately and are therefore reported separately. The scan is diagnostic
/// evidence only; it never completes or abandons the generation.
public struct KernelTranslationShootdownProgress: Equatable, Sendable {
  /// Exact active ticket sampled under the coordinator scratch gate.
  public let ticket: UInt64
  /// Captured target entries published for this generation.
  public let targetCount: Int
  /// Captured entries whose mailbox no longer owes the ticket.
  public let acknowledgedTargets: Int
  /// Captured entries whose mailbox still requests the ticket without a
  /// completion at least as new.
  public let incompleteTargets: Int

  @_semantics("tarwin.context.any")
  public init(
    ticket: UInt64, targetCount: Int,
    acknowledgedTargets: Int, incompleteTargets: Int
  ) {
    self.ticket = ticket
    self.targetCount = targetCount
    self.acknowledgedTargets = acknowledgedTargets
    self.incompleteTargets = incompleteTargets
  }
}

/// Result of repairing signal delivery for an active generation.
public enum KernelTranslationShootdownDeliveryRetry: Equatable, Sendable {
  /// No generation remained active when the retry scanned or finished. A
  /// concurrent completion or abandonment transition can produce this even
  /// after signals were sent; exact-ticket mailboxes discard stale work.
  case idle
  /// The caller-pinned retry scratch cannot represent every CPU in the fixed
  /// mailbox table. No signal was sent and generation state was not changed.
  case scratchTooSmall
  /// The retry's final scan found no incomplete captured entry and published
  /// completion for this exact ticket.
  case complete(UInt64)
  /// The exact ticket remains active. `acceptedSignals` and `refusedSignals`
  /// count delivery attempts made for entries that still owed the ticket when
  /// copied; `remainingTargets` counts captured entries still unacknowledged
  /// after every retry signal returned. Signal acceptance is never completion
  /// evidence, so accepted entries normally remain counted here until their
  /// handlers execute.
  case pending(
    ticket: UInt64,
    acceptedSignals: Int,
    refusedSignals: Int,
    remainingTargets: Int
  )
}

/// Result of servicing one target CPU mailbox.
public enum KernelTranslationShootdownTargetOutcome: Equatable, Sendable {
  /// No outstanding unacknowledged invalidation request exists.
  case none
  /// The CPU index is outside the coordinator table.
  case invalid
  /// The exact ticket was invalidated on this CPU and acknowledged while it
  /// remained the newest request visible there.
  case acknowledged(ticket: UInt64)
  /// The architecture invalidation refused the ticket. The request remains
  /// unacknowledged so memory ownership can repair and retry.
  case invalidationFailed(ticket: UInt64)
  /// The invalidation ran, but cancellation or a retry superseded the ticket
  /// before acknowledgment. Neither generation may count uncertain evidence;
  /// the newest request remains to be served exactly.
  case superseded(ticket: UInt64)
}

/// Cross-core translation-shootdown coordination for Tarwin §18.3.
///
/// This type owns ordering and evidence, never instruction encodings, IPI
/// delivery, CPU-residency policy or a blocking primitive. The architecture
/// or platform composition supplies local and broadcast invalidation and the
/// signal operation. Its contract is exact: capture the target set once,
/// publish mailbox requests before signalling, locally invalidate before any
/// acknowledgment, never complete before every captured target acknowledges,
/// and withdraw an abandoned ticket exactly so a later retry cannot inherit
/// uncertain evidence.
///
/// CPU and scratch storage are caller-pinned fixed storage. `targetScratch`
/// must have at least one initialized `Int` element per CPU reference. The
/// explicit-target form copies the memory manager's CPU set synchronously, so
/// starting and polling cost the captured target count rather than unrelated
/// processors. The predicate form evaluates residency for every CPU and is
/// for compositions that do not already carry a set. Progress uses the same
/// captured-entry cost without taking the completion transition. Delivery
/// repair copies exactly the entries that still owe the active ticket into
/// caller-pinned scratch, signals them outside the scratch gate and reports
/// accepted, refused and still-remaining entries; retrying a transient signal
/// or invalidation failure never turns delivery acceptance into completion
/// evidence.
@safe
public struct KernelTranslationShootdown: ~Copyable, @unchecked Sendable {
  /// Newest published generation: odd while active, even while idle. The
  /// active word is published only after the captured list, count and mailbox
  /// requests are visible, so a poller cannot complete an empty generation.
  private let state = KernelAtomicUInt64(0)
  /// Preparation reservation in the same monotonic ticket space. A failed
  /// start can skip a ticket without exposing it as an active generation.
  private let reservation = KernelAtomicUInt64(0)
  private let publishedTargetCount = KernelAtomicUInt64(0)
  private let gate = TicketSpinLock()
  private let cpus: UnsafeBufferPointer<KernelTranslationShootdownCpuReference>
  private let targetScratch: UnsafeMutableBufferPointer<Int>

  /// Form a coordinator over fixed CPU mailboxes and target-list scratch.
  /// Both buffers must be initialized, pinned and unaliased for the
  /// coordinator's lifetime. Duplicate mailbox references are rejected at
  /// boot because one CPU's acknowledgment must never stand for another CPU.
  // Invariant: the caller of this `@unsafe` initializer vouches for the
  // pinned lifetime and initialization of both buffers. Validation reads only
  // CPU reference values; no target scratch element is read or written here.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    cpus: UnsafeBufferPointer<KernelTranslationShootdownCpuReference>,
    targetScratch: UnsafeMutableBufferPointer<Int>
  ) {
    guard !cpus.isEmpty, targetScratch.count >= cpus.count else { return nil }
    for first in cpus.indices {
      for second in (first + 1)..<cpus.count
      where unsafe cpus[first].state == cpus[second].state {
        return nil
      }
    }
    unsafe self.cpus = cpus
    unsafe self.targetScratch = targetScratch
  }

  private enum TicketReservation {
    case reserved(UInt64)
    case busy
    case exhausted
  }

  @_semantics("tarwin.context.any")
  private borrowing func reserveTicket() -> TicketReservation {
    while true {
      let before = reservation.loadSeqCst()
      if before & 1 != 0 { return .busy }
      // Completion or abandonment releases the reservation with one further
      // addition. Keep enough headroom that both odd ticket and following
      // even reservation value cannot wrap.
      guard before <= UInt64.max - 3 else { return .exhausted }
      let ticket = before + 1
      if reservation.compareExchangeSeqCst(expected: before, desired: ticket).exchanged {
        return .reserved(ticket)
      }
    }
  }

  @_semantics("tarwin.context.any")
  private borrowing func releaseReservation(_ ticket: UInt64) {
    // Exactly one generation owner or terminal transition releases a reserved
    // ticket; no compare is needed because there is no competing release.
    reservation.storeRelease(ticket + 1)
  }

  @_semantics("tarwin.context.any")
  @discardableResult
  private borrowing func finishActive(_ ticket: UInt64) -> Bool {
    guard state.compareExchangeSeqCst(expected: ticket, desired: ticket + 1).exchanged else {
      return false
    }
    releaseReservation(ticket)
    return true
  }

  @_semantics("tarwin.context.any")
  // Invariant: unpublished target entries are still stable in scratch because
  // the reservation has not been released; entries were validated CPU indexes.
  // Cancellation touches only atomic mailbox words in pinned storage.
  private borrowing func abandonUnpublished(_ ticket: UInt64, targetCount: Int) {
    for position in 0..<targetCount {
      let cpu = unsafe targetScratch[position]
      unsafe cpus[cpu].state.pointee.cancelRequest(ticket)
    }
    releaseReservation(ticket)
  }

  @_semantics("tarwin.context.any")
  private borrowing func publishActive(ticket: UInt64, targetCount: Int) {
    publishedTargetCount.storeRelease(UInt64(targetCount))
    state.storeRelease(ticket)
  }

  /// Validate an explicit target list before any generation state changes.
  /// Duplicates are permitted: they cost duplicate signals but cannot
  /// impersonate another CPU because completion still uses the mailbox named
  /// by the entry. More entries than CPUs is malformed rather than useful.
  // Invariant: `indexes` addresses initialized Int elements for its whole
  // count. Every position read is below that count after the base check.
  @_semantics("tarwin.context.any")
  @unsafe private borrowing func explicitTargetsValid(_ indexes: UnsafeBufferPointer<Int>) -> Bool {
    let cpuCount = unsafe cpus.count
    guard indexes.count <= cpuCount else { return false }
    guard let base = indexes.baseAddress else { return indexes.isEmpty }
    for position in 0..<indexes.count {
      let cpu = unsafe base[position]
      guard cpu >= 0, cpu < cpuCount else { return false }
    }
    return true
  }

  /// Copy a validated explicit list into generation scratch.
  // Invariant: the caller holds the gate and reservation; validation proved
  // `indexes.count <= cpus.count <= targetScratch.count`, so every write is
  // inside pinned initialized scratch.
  @_semantics("tarwin.context.any")
  @unsafe private borrowing func copyExplicitTargets(_ indexes: UnsafeBufferPointer<Int>) -> Int {
    guard let base = indexes.baseAddress else { return 0 }
    var count = 0
    for position in 0..<indexes.count {
      unsafe targetScratch[count] = base[position]
      count += 1
    }
    return count
  }

  @_semantics("tarwin.context.any")
  private borrowing func withGate<R>(
    pause: () -> Void, _ body: () -> R
  ) -> R {
    gate.lock(pause: pause)
    defer { gate.unlock() }
    return body()
  }

  /// Serialize a scratch critical section with interrupts masked. The mask is
  /// taken before the gate and the exact token restored after its release, so
  /// a same-CPU interrupting shootdown operation cannot spin behind its
  /// interrupted victim.
  @_semantics("tarwin.context.any")
  private borrowing func withGateInterrupts<Mask: KernelInterruptMask, R>(
    mask: borrowing Mask, _ body: () -> R
  ) -> R {
    let token = mask.maskInterrupts()
    gate.lockWhileInterruptsMasked(mask: mask)
    let result = body()
    gate.unlock()
    mask.restoreInterrupts(token)
    return result
  }

  private enum PreparedStart {
    case finished(KernelTranslationShootdownStart)
    case published(UInt64)
  }

  /// Run a prepared generation whose first `targetCount` scratch entries are
  /// its targets. The ticket is already reserved. Architecture invalidation
  /// and signal delivery run outside the scratch gate; the active generation
  /// is published only after every operation the start will perform has been
  /// accepted.
  // Invariant: CPU indexes in scratch were validated against the fixed table
  // before capture. Mailbox pointers are pinned by the initializer contract;
  // accesses are confined to those mailboxes and their atomic words.
  @_semantics("tarwin.context.any")
  private borrowing func beginPrepared(
    ticket: UInt64, targetCount: Int, initiatingCpu: Int,
    broadcastAvailable: Bool,
    broadcastInvalidate: (UInt64) -> Bool,
    localInvalidate: (UInt64) -> Bool,
    sendIpi: (Int, UInt64) -> Bool
  ) -> PreparedStart {
    var initiatingTarget = false
    var remoteTargets = 0
    for position in 0..<targetCount {
      let cpu = unsafe targetScratch[position]
      unsafe cpus[cpu].state.pointee.request(ticket)
      if cpu == initiatingCpu {
        initiatingTarget = true
      } else {
        remoteTargets += 1
      }
    }

    if targetCount == 0 {
      abandonUnpublished(ticket, targetCount: targetCount)
      return .finished(.complete(ticket))
    }

    if remoteTargets != 0 && broadcastAvailable {
      guard broadcastInvalidate(ticket) else {
        abandonUnpublished(ticket, targetCount: targetCount)
        return .finished(.failed)
      }
      // A broadcast invalidation is synchronous evidence for every captured
      // target. Publish it into the mailboxes too so a target never mistakes
      // the already satisfied generation for owed IPI work.
      for position in 0..<targetCount {
        _ = unsafe cpus[targetScratch[position]].state.pointee.acknowledge(ticket)
      }
      abandonUnpublished(ticket, targetCount: targetCount)
      return .finished(.complete(ticket))
    }

    if initiatingTarget {
      guard localInvalidate(ticket) else {
        abandonUnpublished(ticket, targetCount: targetCount)
        return .finished(.failed)
      }
      _ = unsafe cpus[initiatingCpu].state.pointee.acknowledge(ticket)
    }

    if remoteTargets != 0 {
      for position in 0..<targetCount {
        let cpu = unsafe targetScratch[position]
        guard cpu != initiatingCpu else { continue }
        guard sendIpi(cpu, ticket) else {
          abandonUnpublished(ticket, targetCount: targetCount)
          return .finished(.failed)
        }
      }
    }

    publishActive(ticket: ticket, targetCount: targetCount)
    return .published(ticket)
  }

  @_semantics("tarwin.context.any")
  private static func finishPublished(
    ticket: UInt64, completion: KernelTranslationShootdownCompletion
  ) -> KernelTranslationShootdownStart {
    switch completion {
    case .complete: return .complete(ticket)
    case .pending: return .pending(ticket)
    case .idle: return .failed
    }
  }

  /// Start a shootdown for an already materialized target list. The buffer is
  /// copied synchronously and need not outlive the call. Every index must
  /// name a CPU in the coordinator table. `pause` is the architecture's
  /// bounded processor-relaxation operation for the short scratch gate.
  /// A true broadcast result must be synchronous invalidation evidence for
  /// every captured target; a true IPI result means only accepted delivery,
  /// never completion evidence.
  // Invariant: the caller of this `@unsafe` function vouches that `targets`
  // addresses initialized Int elements for its count during the call.
  // Validation bounds every copied index before scratch or mailbox use.
  @_semantics("tarwin.context.any")
  @unsafe public borrowing func begin(
    initiatingCpu: Int,
    targets: UnsafeBufferPointer<Int>,
    broadcastAvailable: Bool,
    broadcastInvalidate: (UInt64) -> Bool,
    localInvalidate: (UInt64) -> Bool,
    sendIpi: (Int, UInt64) -> Bool,
    pause: () -> Void
  ) -> KernelTranslationShootdownStart {
    let cpuCount = unsafe cpus.count
    guard initiatingCpu >= 0, initiatingCpu < cpuCount,
      unsafe explicitTargetsValid(targets)
    else { return .invalid }
    let ticket: UInt64
    switch reserveTicket() {
    case .reserved(let reserved): ticket = reserved
    case .busy: return .busy
    case .exhausted: return .failed
    }

    let targetCount = withGate(pause: pause) {
      unsafe copyExplicitTargets(targets)
    }
    let prepared = beginPrepared(
      ticket: ticket, targetCount: targetCount, initiatingCpu: initiatingCpu,
      broadcastAvailable: broadcastAvailable,
      broadcastInvalidate: broadcastInvalidate,
      localInvalidate: localInvalidate,
      sendIpi: sendIpi)
    switch prepared {
    case .finished(let result): return result
    case .published(let ticket):
      return Self.finishPublished(ticket: ticket, completion: completion(pause: pause))
    }
  }

  /// Interrupt-safe explicit-target start. The architecture mask covers every
  /// scratch-gate critical section, including the final completion scan;
  /// residency-independent validation, invalidation and signal delivery stay
  /// outside the mask because they never own that gate. The invalidation and
  /// IPI result contracts are exactly those of `begin`.
  // Invariant: as `begin`; `mask` is the architecture's current-CPU masking
  // object and its token discipline is supplied by that object.
  @_semantics("tarwin.context.any")
  @unsafe public borrowing func beginInterrupts<Mask: KernelInterruptMask>(
    initiatingCpu: Int,
    targets: UnsafeBufferPointer<Int>,
    broadcastAvailable: Bool,
    broadcastInvalidate: (UInt64) -> Bool,
    localInvalidate: (UInt64) -> Bool,
    sendIpi: (Int, UInt64) -> Bool,
    interruptMask: borrowing Mask
  ) -> KernelTranslationShootdownStart {
    let cpuCount = unsafe cpus.count
    guard initiatingCpu >= 0, initiatingCpu < cpuCount,
      unsafe explicitTargetsValid(targets)
    else { return .invalid }
    let ticket: UInt64
    switch reserveTicket() {
    case .reserved(let reserved): ticket = reserved
    case .busy: return .busy
    case .exhausted: return .failed
    }

    let targetCount = withGateInterrupts(mask: interruptMask) {
      unsafe copyExplicitTargets(targets)
    }
    let prepared = beginPrepared(
      ticket: ticket, targetCount: targetCount, initiatingCpu: initiatingCpu,
      broadcastAvailable: broadcastAvailable,
      broadcastInvalidate: broadcastInvalidate,
      localInvalidate: localInvalidate,
      sendIpi: sendIpi)
    switch prepared {
    case .finished(let result): return result
    case .published(let ticket):
      let completionState = completionInterrupts(interruptMask: interruptMask)
      return Self.finishPublished(ticket: ticket, completion: completionState)
    }
  }

  /// Start a shootdown by evaluating the residency predicate for every CPU.
  /// Use this only when memory management does not already carry a CPU set;
  /// capture necessarily costs one predicate evaluation per CPU, while later
  /// signalling and polling remain proportional to the captured target count.
  /// A true broadcast result must be synchronous invalidation evidence for
  /// every captured target; a true IPI result means only accepted delivery,
  /// never completion evidence.
  // Invariant: scratch positions are written only below `targetCount`,
  // which never exceeds `cpus.count <= targetScratch.count`; the gate
  // serializes those writes against stale scans.
  @_semantics("tarwin.context.any")
  public borrowing func begin(
    initiatingCpu: Int,
    broadcastAvailable: Bool,
    isTarget: (Int) -> Bool,
    broadcastInvalidate: (UInt64) -> Bool,
    localInvalidate: (UInt64) -> Bool,
    sendIpi: (Int, UInt64) -> Bool,
    pause: () -> Void
  ) -> KernelTranslationShootdownStart {
    let cpuCount = unsafe cpus.count
    guard initiatingCpu >= 0, initiatingCpu < cpuCount else { return .invalid }
    let ticket: UInt64
    switch reserveTicket() {
    case .reserved(let reserved): ticket = reserved
    case .busy: return .busy
    case .exhausted: return .failed
    }

    var targetCount = 0
    for cpu in unsafe cpus.indices where isTarget(cpu) {
      withGate(pause: pause) {
        unsafe targetScratch[targetCount] = cpu
      }
      targetCount += 1
    }
    let prepared = beginPrepared(
      ticket: ticket, targetCount: targetCount, initiatingCpu: initiatingCpu,
      broadcastAvailable: broadcastAvailable,
      broadcastInvalidate: broadcastInvalidate,
      localInvalidate: localInvalidate,
      sendIpi: sendIpi)
    switch prepared {
    case .finished(let result): return result
    case .published(let ticket):
      return Self.finishPublished(ticket: ticket, completion: completion(pause: pause))
    }
  }

  /// Interrupt-safe predicate target capture. The memory-management residency
  /// predicate runs outside both the mask and gate; only each fixed scratch
  /// write and the final evidence scan are masked. The invalidation and IPI
  /// result contracts are exactly those of the predicate `begin`.
  // Invariant: as the predicate `begin`; interrupt masking and restoration
  // are the architecture object's exact token pair.
  @_semantics("tarwin.context.any")
  public borrowing func beginInterrupts<Mask: KernelInterruptMask>(
    initiatingCpu: Int,
    broadcastAvailable: Bool,
    isTarget: (Int) -> Bool,
    broadcastInvalidate: (UInt64) -> Bool,
    localInvalidate: (UInt64) -> Bool,
    sendIpi: (Int, UInt64) -> Bool,
    interruptMask: borrowing Mask
  ) -> KernelTranslationShootdownStart {
    let cpuCount = unsafe cpus.count
    guard initiatingCpu >= 0, initiatingCpu < cpuCount else { return .invalid }
    let ticket: UInt64
    switch reserveTicket() {
    case .reserved(let reserved): ticket = reserved
    case .busy: return .busy
    case .exhausted: return .failed
    }

    var targetCount = 0
    for cpu in unsafe cpus.indices where isTarget(cpu) {
      withGateInterrupts(mask: interruptMask) {
        unsafe targetScratch[targetCount] = cpu
      }
      targetCount += 1
    }
    let prepared = beginPrepared(
      ticket: ticket, targetCount: targetCount, initiatingCpu: initiatingCpu,
      broadcastAvailable: broadcastAvailable,
      broadcastInvalidate: broadcastInvalidate,
      localInvalidate: localInvalidate,
      sendIpi: sendIpi)
    switch prepared {
    case .finished(let result): return result
    case .published(let ticket):
      let completionState = completionInterrupts(interruptMask: interruptMask)
      return Self.finishPublished(ticket: ticket, completion: completionState)
    }
  }

  /// Serve one target CPU's outstanding invalidation request. The delivered
  /// IPI handler calls this on the CPU owning the mailbox, with an
  /// invalidation closure that performs the architecture operation and its
  /// required barriers before returning true. Service cost is one mailbox and
  /// the architecture operation; it never scans the coordinator target list.
  // Invariant: `cpu` is bounds-checked before use and mailbox memory is
  // pinned by the coordinator initializer contract. Only atomic mailbox words
  // are accessed.
  @_semantics("tarwin.context.any")
  public borrowing func serveTarget(
    on cpu: Int,
    invalidate: (UInt64) -> Bool
  ) -> KernelTranslationShootdownTargetOutcome {
    let cpuCount = unsafe cpus.count
    guard cpu >= 0, cpu < cpuCount else { return .invalid }
    let ticket = unsafe cpus[cpu].state.pointee.requestedTicket()
    guard ticket & 1 == 1,
      unsafe cpus[cpu].state.pointee.completedTicket() < ticket
    else { return .none }
    guard invalidate(ticket) else { return .invalidationFailed(ticket: ticket) }
    guard unsafe cpus[cpu].state.pointee.acknowledge(ticket),
      unsafe cpus[cpu].state.pointee.requestedTicket() == ticket
    else { return .superseded(ticket: ticket) }
    return .acknowledged(ticket: ticket)
  }

  /// Interrupt-safe target service. The mask covers the owed-ticket sample,
  /// invalidation and acknowledgment so a nested same-CPU handler cannot
  /// split one generation's service. The exact token is restored on every
  /// return path.
  // Invariant: as `serveTarget`; masking is the architecture object's exact
  // current-CPU token discipline.
  @_semantics("tarwin.context.any")
  public borrowing func serveTargetInterrupts<Mask: KernelInterruptMask>(
    on cpu: Int,
    invalidate: (UInt64) -> Bool,
    interruptMask: borrowing Mask
  ) -> KernelTranslationShootdownTargetOutcome {
    let token = interruptMask.maskInterrupts()
    defer { interruptMask.restoreInterrupts(token) }
    return serveTarget(on: cpu, invalidate: invalidate)
  }

  /// Report bounded progress for the active generation, or nil while idle.
  /// The scan is exact for one gated sample and does not take the terminal
  /// completion transition; ownership must still poll `completion` before
  /// reusing protected backing.
  @_semantics("tarwin.context.any")
  public borrowing func progress(
    pause: () -> Void
  ) -> KernelTranslationShootdownProgress? {
    let ticket = state.loadSeqCst()
    guard ticket & 1 == 1 else { return nil }
    return withGate(pause: pause) { progressLocked() }
  }

  /// Interrupt-safe progress scan. The mask covers only the fixed scratch
  /// scan; target acknowledgments never acquire the coordinator gate.
  @_semantics("tarwin.context.any")
  public borrowing func progressInterrupts<Mask: KernelInterruptMask>(
    interruptMask: borrowing Mask
  ) -> KernelTranslationShootdownProgress? {
    let ticket = state.loadSeqCst()
    guard ticket & 1 == 1 else { return nil }
    return withGateInterrupts(mask: interruptMask) { progressLocked() }
  }

  /// Repair delivery for target entries that still owe the active ticket.
  /// `retryScratch` is caller-pinned temporary fixed storage with at least
  /// one initialized `Int` per CPU reference; it must not alias the
  /// coordinator's target scratch and need only remain valid for this call.
  /// The owed entries are copied under the coordinator gate, every signal is
  /// sent after that gate is released, and a final gated scan either finishes
  /// the generation or reports the exact remaining entries.
  ///
  /// A signal is attempted only for a copied mailbox that still requests this
  /// exact ticket without completion when the signal is reached. Accepted
  /// delivery means the target handler has another chance to execute its
  /// invalidation; it is not completion evidence. Refused delivery leaves the
  /// request unchanged and can be retried again after the composition repairs
  /// the cause. Duplicate captured entries are repaired as entries, preserving
  /// the generation's exact signal accounting.
  // Invariant: the caller of this `@unsafe` function vouches that
  // `retryScratch` is initialized, exclusive for this call and large enough;
  // the validated count bounds every copy. Signal delivery reads only copied
  // CPU values after the scratch gate has been released.
  @_semantics("tarwin.context.any")
  @unsafe public borrowing func retryDelivery(
    into retryScratch: UnsafeMutableBufferPointer<Int>,
    sendIpi: (Int, UInt64) -> Bool,
    pause: () -> Void
  ) -> KernelTranslationShootdownDeliveryRetry {
    let cpuCount = unsafe cpus.count
    guard retryScratch.count >= cpuCount else { return .scratchTooSmall }
    var ticket = state.loadSeqCst()
    guard ticket & 1 == 1 else { return .idle }

    var copied = 0
    var active = false
    withGate(pause: pause) {
      ticket = state.loadSeqCst()
      guard ticket & 1 == 1 else { return }
      copied = unsafe copyIncompleteTargetsLocked(ticket: ticket, into: retryScratch)
      active = true
    }
    guard active else { return .idle }

    var accepted = 0
    var refused = 0
    for position in 0..<copied {
      let cpu = unsafe retryScratch[position]
      guard unsafe cpus[cpu].state.pointee.requestedTicket() == ticket,
        unsafe cpus[cpu].state.pointee.completedTicket() < ticket
      else { continue }
      if sendIpi(cpu, ticket) {
        accepted += 1
      } else {
        refused += 1
      }
    }

    return withGate(pause: pause) {
      guard state.loadSeqCst() == ticket else { return .idle }
      let remaining = incompleteCountLocked(ticket: ticket)
      if remaining == 0 {
        if finishActive(ticket) { return .complete(ticket) }
        return .idle
      }
      return .pending(
        ticket: ticket, acceptedSignals: accepted,
        refusedSignals: refused, remainingTargets: remaining)
    }
  }

  /// Interrupt-safe delivery repair. Scratch copies and final evidence scans
  /// are masked exactly as in `completionInterrupts`; architecture signal
  /// delivery runs outside both the gate and the mask because it never owns
  /// coordinator scratch. The retry-scratch and signal-result contracts are
  /// exactly those of `retryDelivery`.
  // Invariant: as `retryDelivery`; masking is the architecture object's exact
  // current-CPU token discipline.
  @_semantics("tarwin.context.any")
  @unsafe public borrowing func retryDeliveryInterrupts<Mask: KernelInterruptMask>(
    into retryScratch: UnsafeMutableBufferPointer<Int>,
    sendIpi: (Int, UInt64) -> Bool,
    interruptMask: borrowing Mask
  ) -> KernelTranslationShootdownDeliveryRetry {
    let cpuCount = unsafe cpus.count
    guard retryScratch.count >= cpuCount else { return .scratchTooSmall }
    var ticket = state.loadSeqCst()
    guard ticket & 1 == 1 else { return .idle }

    var copied = 0
    var active = false
    withGateInterrupts(mask: interruptMask) {
      ticket = state.loadSeqCst()
      guard ticket & 1 == 1 else { return }
      copied = unsafe copyIncompleteTargetsLocked(ticket: ticket, into: retryScratch)
      active = true
    }
    guard active else { return .idle }

    var accepted = 0
    var refused = 0
    for position in 0..<copied {
      let cpu = unsafe retryScratch[position]
      guard unsafe cpus[cpu].state.pointee.requestedTicket() == ticket,
        unsafe cpus[cpu].state.pointee.completedTicket() < ticket
      else { continue }
      if sendIpi(cpu, ticket) {
        accepted += 1
      } else {
        refused += 1
      }
    }

    return withGateInterrupts(mask: interruptMask) {
      guard state.loadSeqCst() == ticket else { return .idle }
      let remaining = incompleteCountLocked(ticket: ticket)
      if remaining == 0 {
        if finishActive(ticket) { return .complete(ticket) }
        return .idle
      }
      return .pending(
        ticket: ticket, acceptedSignals: accepted,
        refusedSignals: refused, remainingTargets: remaining)
    }
  }

  /// Count captured entries still owing `ticket`. The caller owns the scratch
  /// gate, which keeps this scan coherent when it outlives its generation and
  /// overlaps capture for a later one.
  // Invariant: `publishedTargetCount` is bounded by the capture-time CPU
  // count and therefore by scratch count; entries were validated CPU indexes
  // before publication. Mailbox memory is pinned and atomic.
  @_semantics("tarwin.context.any")
  private borrowing func incompleteCountLocked(ticket: UInt64) -> Int {
    let count = Int(publishedTargetCount.loadAcquire())
    var incomplete = 0
    for position in 0..<count {
      let cpu = unsafe targetScratch[position]
      if unsafe cpus[cpu].state.pointee.requestedTicket() == ticket
        && (unsafe cpus[cpu].state.pointee.completedTicket()) < ticket
      {
        incomplete += 1
      }
    }
    return incomplete
  }

  @_semantics("tarwin.context.any")
  private borrowing func incompleteLocked(ticket: UInt64) -> Bool {
    incompleteCountLocked(ticket: ticket) != 0
  }

  /// Copy the CPU indexes of captured entries that still owe `ticket` into
  /// caller-owned retry scratch. The copy is deliberately taken under the
  /// generation scratch gate; signal delivery itself happens after the gate
  /// is released so architecture delivery never runs inside that lock.
  // Invariant: `retryScratch.count >= cpus.count` was validated by the
  // caller; at most `cpus.count` captured entries exist. Scratch writes stay
  // below `copied`, which is bounded by that captured count.
  @_semantics("tarwin.context.any")
  @unsafe private borrowing func copyIncompleteTargetsLocked(
    ticket: UInt64,
    into retryScratch: UnsafeMutableBufferPointer<Int>
  ) -> Int {
    let count = Int(publishedTargetCount.loadAcquire())
    var copied = 0
    for position in 0..<count {
      let cpu = unsafe targetScratch[position]
      if unsafe cpus[cpu].state.pointee.requestedTicket() == ticket
        && (unsafe cpus[cpu].state.pointee.completedTicket()) < ticket
      {
        unsafe retryScratch[copied] = cpu
        copied += 1
      }
    }
    return copied
  }

  // Invariant: called only with the scratch gate held. Counts are exact for
  // one scan and never mutate generation state.
  @_semantics("tarwin.context.any")
  private borrowing func progressLocked() -> KernelTranslationShootdownProgress? {
    let ticket = state.loadSeqCst()
    guard ticket & 1 == 1 else { return nil }
    let targetCount = Int(publishedTargetCount.loadAcquire())
    let incomplete = incompleteCountLocked(ticket: ticket)
    return KernelTranslationShootdownProgress(
      ticket: ticket, targetCount: targetCount,
      acknowledgedTargets: targetCount - incomplete, incompleteTargets: incomplete)
  }

  // Invariant: called only with the scratch gate held; terminal state
  // transitions are serialized by that same gate.
  @_semantics("tarwin.context.any")
  private borrowing func completionLocked() -> KernelTranslationShootdownCompletion {
    let ticket = state.loadSeqCst()
    guard ticket & 1 == 1 else { return .idle }
    guard !incompleteLocked(ticket: ticket) else { return .pending(ticket) }
    if finishActive(ticket) { return .complete(ticket) }
    return .idle
  }

  // Invariant: called only with the scratch gate held. Cancellation writes
  // occur before the reservation release, so no repair generation can
  // interleave with half-withdrawn evidence.
  @_semantics("tarwin.context.any")
  private borrowing func abandonLocked() -> KernelTranslationShootdownAbandonment {
    let ticket = state.loadSeqCst()
    guard ticket & 1 == 1 else { return .idle }
    let count = Int(publishedTargetCount.loadAcquire())

    var unacknowledged = 0
    for position in 0..<count {
      let cpu = unsafe targetScratch[position]
      if unsafe cpus[cpu].state.pointee.completedTicket() < ticket {
        unacknowledged += 1
      }
    }
    if unacknowledged == 0 {
      if finishActive(ticket) { return .complete(ticket) }
      return .idle
    }

    guard state.compareExchangeSeqCst(expected: ticket, desired: ticket + 1).exchanged else {
      return .idle
    }
    for position in 0..<count {
      let cpu = unsafe targetScratch[position]
      unsafe cpus[cpu].state.pointee.cancelRequest(ticket)
    }
    releaseReservation(ticket)
    return .abandoned(ticket: ticket, unacknowledged: unacknowledged)
  }

  /// Abandon the published active generation when memory ownership decides
  /// waiting is no longer useful, for example after CPU removal or a service
  /// refusal that cannot be repaired in place. This is not completion
  /// evidence: the protected backing requires a repair shootdown. If every
  /// captured target had already acknowledged, the generation completes
  /// normally instead.
  @_semantics("tarwin.context.any")
  public borrowing func abandon(
    pause: () -> Void
  ) -> KernelTranslationShootdownAbandonment {
    let ticket = state.loadSeqCst()
    guard ticket & 1 == 1 else { return .idle }
    return withGate(pause: pause) { abandonLocked() }
  }

  /// Interrupt-safe abandonment. No architecture invalidation or signal
  /// delivery runs inside the masked gate critical section.
  @_semantics("tarwin.context.any")
  public borrowing func abandonInterrupts<Mask: KernelInterruptMask>(
    interruptMask: borrowing Mask
  ) -> KernelTranslationShootdownAbandonment {
    let ticket = state.loadSeqCst()
    guard ticket & 1 == 1 else { return .idle }
    return withGateInterrupts(mask: interruptMask) { abandonLocked() }
  }

  /// Poll the active generation. Completion is published exactly once every
  /// captured target mailbox has acknowledged the ticket. Backing reuse must
  /// wait for `.complete`, not merely for signal delivery or for an idle
  /// state that abandonment can produce. The scan visits only captured
  /// targets, never unrelated CPUs.
  @_semantics("tarwin.context.any")
  public borrowing func completion(
    pause: () -> Void
  ) -> KernelTranslationShootdownCompletion {
    let ticket = state.loadSeqCst()
    guard ticket & 1 == 1 else { return .idle }
    return withGate(pause: pause) { completionLocked() }
  }

  /// Interrupt-safe completion poll. Target acknowledgments do not own the
  /// coordinator gate, so masking is needed only around this scan and its
  /// terminal state transition.
  @_semantics("tarwin.context.any")
  public borrowing func completionInterrupts<Mask: KernelInterruptMask>(
    interruptMask: borrowing Mask
  ) -> KernelTranslationShootdownCompletion {
    let ticket = state.loadSeqCst()
    guard ticket & 1 == 1 else { return .idle }
    return withGateInterrupts(mask: interruptMask) { completionLocked() }
  }
}
