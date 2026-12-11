import Synchronization

/// Per-CPU mailbox for one translation shootdown generation. The coordinator
/// publishes a ticket before signalling the CPU; the CPU acknowledges only
/// after its local invalidation and architecture-required barriers complete.
/// Tickets are odd, monotonically increasing coordinator states, so a stale
/// acknowledgment can never satisfy a later shootdown.
public struct TranslationShootdownCpuState: ~Copyable, Sendable {
  private let requested = Atomic<UInt64>(0)
  private let completed = Atomic<UInt64>(0)

  @_semantics("tarwin.context.any")
  public init() {}

  @_semantics("tarwin.context.any")
  private static func publishMaximum(_ atomic: borrowing Atomic<UInt64>, _ value: UInt64) {
    while true {
      let old = atomic.load(ordering: .acquiring)
      if old >= value { return }
      if atomic.compareExchange(
        expected: old, desired: value, ordering: .sequentiallyConsistent
      ).exchanged {
        return
      }
    }
  }

  @_semantics("tarwin.context.any")
  borrowing func request(_ ticket: UInt64) {
    Self.publishMaximum(requested, ticket)
  }

  @_semantics("tarwin.context.any")
  borrowing func requestedTicket() -> UInt64 {
    requested.load(ordering: .acquiring)
  }

  @_semantics("tarwin.context.any")
  borrowing func completedTicket() -> UInt64 {
    completed.load(ordering: .acquiring)
  }

  /// Withdraw exactly `ticket`'s request, whether or not the CPU has
  /// already acknowledged it. The replacement is the following even value,
  /// which is never a servable shootdown ticket. A newer request already
  /// published by a retry is never moved backwards.
  @_semantics("tarwin.context.any")
  borrowing func cancelRequest(_ ticket: UInt64) {
    while true {
      let current = requested.load(ordering: .sequentiallyConsistent)
      guard current == ticket else { return }
      if requested.compareExchange(
        expected: ticket, desired: ticket + 1, ordering: .sequentiallyConsistent
      ).exchanged {
        return
      }
    }
  }

  /// Record that this CPU invalidated through `ticket`. The exact-equality
  /// request check prevents a handler for an abandoned generation from
  /// turning itself into evidence for a retry that has already superseded it.
  /// The second request sample is the acknowledgment's linearization with
  /// cancellation or supersession: a stale completion word is harmless, but
  /// it is never reported as accepted evidence.
  @_semantics("tarwin.context.any")
  @discardableResult
  public borrowing func acknowledge(_ ticket: UInt64) -> Bool {
    guard ticket & 1 == 1, ticket == requested.load(ordering: .acquiring) else { return false }
    Self.publishMaximum(completed, ticket)
    return ticket == requested.load(ordering: .sequentiallyConsistent)
  }
}

/// A stable reference to one per-CPU mailbox. The referenced state is a
/// per-CPU variable or other allocation whose lifetime covers the coordinator.
/// Unchecked sendability is the raw per-CPU lifetime boundary; the mailbox
/// contents themselves are atomic.
@safe
public struct TranslationShootdownCpuReference: @unchecked Sendable {
  public let state: UnsafePointer<TranslationShootdownCpuState>

  // Invariant: The caller's promise, taken once (see the type's comment):
  // `state` is an initialized mailbox that outlives the coordinator.
  @_semantics("tarwin.context.any")
  public init(_ state: UnsafePointer<TranslationShootdownCpuState>) {
    unsafe self.state = state
  }

  var mailbox: TranslationShootdownCpuState {
    // Invariant: The mailbox is initialized and alive by the initializer's
    // contract, and all of its state is atomic.
    @_semantics("tarwin.context.any")
    unsafeAddress { unsafe state }
  }
}

public enum TranslationShootdownStart: Equatable, Sendable {
  /// Every required CPU is already invalidated. The ticket is complete.
  case complete(UInt64)
  /// Remote invalidations are in flight; poll completion before backing reuse.
  case pending(UInt64)
  /// Another shootdown has not completed or been abandoned.
  case busy
  /// The CPU references, initiating CPU or target list are malformed.
  case invalid
  /// An architecture operation failed. No backing may be reused on this
  /// evidence; the coordinator is again idle so the caller can retry.
  case failed
}

public enum TranslationShootdownCompletion: Equatable, Sendable {
  /// No generation is active. This is never evidence that an abandoned
  /// generation's invalidations completed; backing reuse requires `complete`.
  case idle
  case pending(UInt64)
  case complete(UInt64)
}

/// Outcome of explicitly abandoning a published translation-shootdown
/// generation. Abandonment never makes the abandoned invalidation complete:
/// it withdraws the exact generation ticket from every captured mailbox so
/// the memory owner can retry the invalidation instead of remaining busy
/// behind a removed or nonresponsive CPU. `complete` means every captured
/// target acknowledgment was already present in the pre-withdrawal snapshot,
/// so the generation's evidence is not uncertain after all. `abandoned`
/// counts the captured target entries missing from that snapshot; duplicate
/// target entries are counted separately exactly as they are signalled.
public enum TranslationShootdownAbandonment: Equatable, Sendable {
  case idle
  case complete(UInt64)
  case abandoned(ticket: UInt64, unacknowledged: Int)
}

/// The target-CPU half of one translation-shootdown generation. The local
/// invalidation is always attempted before acknowledgment; a generation that
/// is superseded while the target runs is explicit uncertainty and is never
/// counted as completion evidence for the retry.
public enum TranslationShootdownTargetOutcome: Equatable, Sendable {
  /// The CPU has no outstanding unacknowledged invalidation request.
  case none
  /// The CPU index does not name a mailbox of the coordinator.
  case invalid
  /// The exact ticket was invalidated on this CPU and acknowledged while it
  /// was still the newest request visible to that CPU.
  case acknowledged(ticket: UInt64)
  /// The architecture invalidation refused the ticket. The request remains
  /// unacknowledged so the memory owner can repair the cause and retry rather
  /// than treating backing as safe to reuse.
  case invalidationFailed(ticket: UInt64)
  /// The invalidation ran, but the ticket sampled at entry was superseded
  /// before acknowledgment. It is not completion evidence for either
  /// generation; the newest request remains to be served on this CPU.
  case superseded(ticket: UInt64)
}

/// Cross-core TLB shootdown coordination. This type owns no instruction
/// encodings, IPI mechanism, CPU mask policy or blocking primitive: the
/// architecture/platform composition supplies those operations. Its exact
/// contract is the ordering and evidence — target publication, broadcast
/// versus IPI selection, per-CPU acknowledgment, no completion before every
/// CPU that may hold the translation has invalidated, and exact withdrawal
/// when machine ownership abandons a target that can never finish. A
/// delivered IPI receiver composes its local architecture operation through
/// `serveTarget` rather than open-coding ticket sampling and acknowledgment.
/// Unchecked sendability is the same caller-owned-memory lifetime boundary as
/// its CPU reference and target-list buffers; all mutable shared state is
/// atomic or serialized by the coordinator gate.
///
/// `isTarget` is the translation-residency snapshot for one context: true for
/// a CPU that may hold a translation of the identity being invalidated. ASID
/// or PCID use keeps that set narrow; CPUs not running the context are not
/// interrupted. The snapshot is consumed once at start and captured in the
/// caller-pinned target list, so later scheduling changes cannot retract a
/// required acknowledgment. Where the memory manager already has the set
/// materialized, the `targets` form is the scale form: starting and polling
/// cost the target count rather than the machine's CPU count. State-moving
/// forms accept a caller-shaped non-sleeping relaxation hint for contention on
/// the short coordinator scratch gate. It never represents target invalidation,
/// IPI delivery, completion waiting or abandonment policy, and architecture
/// operations remain outside the gate exactly as before.
public struct TranslationShootdown: ~Copyable, @unchecked Sendable {
  // Bit zero: shootdown in flight. The odd value itself is its ticket. This
  // word is published only after every target mailbox and the target list are
  // visible; a concurrent poll must never see an empty active generation.
  private let state = Atomic<UInt64>(0)
  // Same ticket space, used only to serialize preparation. A failed start
  // skips a ticket rather than exposing it as an active generation.
  private let reservation = Atomic<UInt64>(0)
  private let publishedTargetCount = Atomic<Int>(0)
  private let gate = KernelSpinLock(class: .translationShootdown)
  private let cpus: PinnedSlab<TranslationShootdownCpuReference>
  private let targetScratch: PinnedSlab<Int>

  // Invariant: The caller's promise, taken once (see the type's comment):
  // both tables are initialized, pinned and outlive the coordinator, which
  // only ever reads the CPU table and writes target indexes below the count
  // of the generation it has exclusively reserved.
  @_semantics("tarwin.context.any")
  public init?(
    cpus: UnsafeBufferPointer<TranslationShootdownCpuReference>,
    targetScratch: UnsafeMutableBufferPointer<Int>
  ) {
    guard targetScratch.count >= cpus.count,
      let cpus = unsafe PinnedSlab(UnsafeMutableBufferPointer(mutating: cpus)),
      let targets = unsafe PinnedSlab(targetScratch)
    else { return nil }
    // Duplicate mailboxes would let one CPU's acknowledgment stand for two
    // different targets. The table is fixed at boot, so this exact quadratic
    // validation runs once and never allocates.
    for i in cpus.indices {
      for j in (i + 1)..<cpus.count where unsafe cpus[i].state == cpus[j].state { return nil }
    }
    self.cpus = cpus
    self.targetScratch = targets
  }

  private enum TicketReservation {
    case reserved(UInt64)
    case busy
    case exhausted
  }

  @_semantics("tarwin.context.any")
  private func reserveTicket() -> TicketReservation {
    while true {
      let before = reservation.load(ordering: .sequentiallyConsistent)
      if before & 1 != 0 { return .busy }
      // The release transition adds one more; reserve enough headroom that
      // the odd ticket can always become the following even idle state.
      guard before <= UInt64.max - 3 else { return .exhausted }
      let ticket = before + 1
      if reservation.compareExchange(
        expected: before, desired: ticket, ordering: .sequentiallyConsistent
      ).exchanged {
        return .reserved(ticket)
      }
    }
  }

  @_semantics("tarwin.context.any")
  private func releaseReservation(_ ticket: UInt64) {
    // Only the generation owner or the single completion transition releases,
    // and exactly one of those paths exists for a reserved ticket.
    reservation.store(ticket + 1, ordering: .releasing)
  }

  @_semantics("tarwin.context.any")
  @discardableResult
  private func finishActive(_ ticket: UInt64) -> Bool {
    guard state.compareExchange(
      expected: ticket, desired: ticket + 1, ordering: .sequentiallyConsistent
    ).exchanged else { return false }
    releaseReservation(ticket)
    return true
  }

  @_semantics("tarwin.context.any")
  private func abandonUnpublished(_ ticket: UInt64) {
    releaseReservation(ticket)
  }

  /// Retire a never-published failed start. Every target mailbox request was
  /// already made visible before the architecture operation that failed, so
  /// leaving it in place would make a later target CPU perform invalidation
  /// work for a generation the memory owner was told did not start. Cancel
  /// the exact ticket in every captured mailbox before releasing the ticket
  /// reservation; target acknowledgment races remain harmless because the
  /// stale completion word can never satisfy the retry's newer ticket.
  @_semantics("tarwin.context.any")
  private func cancelUnpublished(_ ticket: UInt64, targetCount: Int) {
    for position in 0..<targetCount {
      cpus[targetScratch[position]].mailbox.cancelRequest(ticket)
    }
    releaseReservation(ticket)
  }

  @_semantics("tarwin.context.any")
  private func publishActive(ticket: UInt64, targetCount: Int) {
    // The scratch entries were written under the gate before the hardware
    // operations. This release pair is what admits concurrent pollers; before
    // it the active generation does not exist and cannot complete empty.
    publishedTargetCount.store(targetCount, ordering: .releasing)
    state.store(ticket, ordering: .releasing)
  }

  /// Validate an explicit target list before any generation state changes.
  /// The list may contain a CPU more than once: duplicates cost redundant
  /// signals but cannot impersonate a different CPU, because completion still
  /// reads the same mailbox named by that entry. More entries than CPUs is
  /// malformed rather than useful work.
  // Invariant: `indexes` addresses initialized Int elements for its whole
  // count. Every subscript is below that count, checked here.
  @_semantics("tarwin.context.any")
  @unsafe private func explicitTargetsValid(_ indexes: UnsafeBufferPointer<Int>) -> Bool {
    guard indexes.count <= cpus.count else { return false }
    guard let base = indexes.baseAddress else { return indexes.isEmpty }
    for position in 0..<indexes.count {
      let cpu = unsafe base[position]
      guard cpu >= 0, cpu < cpus.count else { return false }
    }
    return true
  }

  /// Copy an already validated explicit target list into the generation's
  /// pinned scratch. The caller holds the ticket reservation and the gate.
  // Invariant: as `explicitTargetsValid`; `targetScratch` has at least
  // `cpus.count` initialized slots and `indexes.count <= cpus.count`.
  @_semantics("tarwin.context.any")
  @unsafe private func copyExplicitTargets(_ indexes: UnsafeBufferPointer<Int>) -> Int {
    guard let base = indexes.baseAddress else { return 0 }
    var count = 0
    for position in 0..<indexes.count {
      targetScratch[count] = unsafe base[position]
      count += 1
    }
    return count
  }

  private enum PreparedStart {
    case finished(TranslationShootdownStart)
    case published(UInt64)
  }

  /// Run a prepared generation whose first `targetCount` scratch entries are
  /// the target CPUs. The ticket is already reserved. No completion poller can
  /// observe the generation until every mailbox request and architecture
  /// operation has been accepted and `publishActive` makes the full state
  /// visible.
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
      let cpu = targetScratch[position]
      cpus[cpu].mailbox.request(ticket)
      if cpu == initiatingCpu {
        initiatingTarget = true
      } else {
        remoteTargets += 1
      }
    }

    if targetCount == 0 {
      abandonUnpublished(ticket)
      return .finished(.complete(ticket))
    }

    if remoteTargets != 0 && broadcastAvailable {
      guard broadcastInvalidate(ticket) else {
        cancelUnpublished(ticket, targetCount: targetCount)
        return .finished(.failed)
      }
      // The broadcast contract is synchronous completion evidence for every
      // target. Publish that evidence into the mailboxes as well as returning
      // it synchronously, so target service never mistakes the completed
      // generation for an owed IPI invalidation.
      for position in 0..<targetCount {
        _ = cpus[targetScratch[position]].mailbox.acknowledge(ticket)
      }
      abandonUnpublished(ticket)
      return .finished(.complete(ticket))
    }

    if initiatingTarget {
      guard localInvalidate(ticket) else {
        cancelUnpublished(ticket, targetCount: targetCount)
        return .finished(.failed)
      }
      // The mailbox was already published, so this acknowledgment cannot be
      // mistaken for a stray or future one.
      _ = cpus[initiatingCpu].mailbox.acknowledge(ticket)
    }

    if remoteTargets != 0 {
      for position in 0..<targetCount {
        let cpu = targetScratch[position]
        guard cpu != initiatingCpu else { continue }
        guard sendIpi(cpu, ticket) else {
          cancelUnpublished(ticket, targetCount: targetCount)
          return .finished(.failed)
        }
      }
    }

    publishActive(ticket: ticket, targetCount: targetCount)
    return .published(ticket)
  }

  /// Finish a published generation through the caller-selected completion
  /// operation. Keeping this poll outside `beginPrepared` lets the ordinary
  /// and interrupt-safe forms use the same publication path without masking
  /// architecture invalidation or IPI delivery operations.
  @_semantics("tarwin.context.any")
  private borrowing func finishPrepared(
    _ prepared: PreparedStart,
    completionPoll: () -> TranslationShootdownCompletion
  ) -> TranslationShootdownStart {
    switch prepared {
    case .finished(let result): return result
    case .published(let ticket):
      switch completionPoll() {
      case .complete: return .complete(ticket)
      case .pending: return .pending(ticket)
      case .idle: return .failed
      }
    }
  }

  /// Serialize one scratch critical section for a caller running without
  /// outer interrupt exclusion. Architecture invalidation and IPI delivery
  /// deliberately remain outside this helper: masking is needed only while
  /// the coordinator gate or captured target list is owned.
  @_semantics("tarwin.context.any")
  private borrowing func withGateInterrupts<R>(
    pause: () -> Void,
    mask: () -> UInt64, restore: (UInt64) -> Void, _ body: () -> R
  ) -> R {
    let token = mask()
    gate.lock(pause: pause)
    let result = body()
    gate.unlock()
    restore(token)
    return result
  }

  /// Start one shootdown for an already materialized target list. This is
  /// the form memory management uses when its translation-residency snapshot
  /// is already a CPU set: validation, publication, signalling and polling
  /// are proportional to the target count, not to unrelated CPUs. The buffer
  /// is copied synchronously and need not outlive the call. Every index must
  /// name a CPU of the coordinator table. `pause` shapes only a lost retry of
  /// the coordinator scratch gate during target capture or the final evidence
  /// scan; architecture invalidation and IPI delivery never invoke it.
  @_semantics("tarwin.context.any")
  @unsafe public borrowing func begin(
    pause: () -> Void = {},
    initiatingCpu: Int,
    targets: UnsafeBufferPointer<Int>,
    broadcastAvailable: Bool,
    broadcastInvalidate: (UInt64) -> Bool,
    localInvalidate: (UInt64) -> Bool,
    sendIpi: (Int, UInt64) -> Bool
  ) -> TranslationShootdownStart {
    guard initiatingCpu >= 0, initiatingCpu < cpus.count, unsafe explicitTargetsValid(targets)
    else { return .invalid }
    let ticket: UInt64
    switch reserveTicket() {
    case .reserved(let reserved): ticket = reserved
    case .busy: return .busy
    case .exhausted: return .failed
    }

    gate.lock(pause: pause)
    let targetCount = unsafe copyExplicitTargets(targets)
    gate.unlock()
    let prepared = beginPrepared(
      ticket: ticket, targetCount: targetCount, initiatingCpu: initiatingCpu,
      broadcastAvailable: broadcastAvailable,
      broadcastInvalidate: broadcastInvalidate,
      localInvalidate: localInvalidate,
      sendIpi: sendIpi)
    return finishPrepared(prepared) { completion(pause: pause) }
  }

  /// Interrupt-safe form of the explicit-target start. The mask covers every
  /// coordinator-gate critical section, including the final completion scan;
  /// target validation, architecture invalidation and IPI delivery stay
  /// unmasked because they do not own the scratch gate.
  @_semantics("tarwin.context.any")
  @unsafe public borrowing func beginInterrupts(
    pause: () -> Void = {},
    initiatingCpu: Int,
    targets: UnsafeBufferPointer<Int>,
    broadcastAvailable: Bool,
    broadcastInvalidate: (UInt64) -> Bool,
    localInvalidate: (UInt64) -> Bool,
    sendIpi: (Int, UInt64) -> Bool,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> TranslationShootdownStart {
    guard initiatingCpu >= 0, initiatingCpu < cpus.count, unsafe explicitTargetsValid(targets)
    else { return .invalid }
    let ticket: UInt64
    switch reserveTicket() {
    case .reserved(let reserved): ticket = reserved
    case .busy: return .busy
    case .exhausted: return .failed
    }

    let targetCount = withGateInterrupts(pause: pause, mask: mask, restore: restore) {
      unsafe copyExplicitTargets(targets)
    }
    let prepared = beginPrepared(
      ticket: ticket, targetCount: targetCount, initiatingCpu: initiatingCpu,
      broadcastAvailable: broadcastAvailable,
      broadcastInvalidate: broadcastInvalidate,
      localInvalidate: localInvalidate,
      sendIpi: sendIpi)
    return finishPrepared(prepared) {
      completionInterrupts(pause: pause, mask: mask, restore: restore)
    }
  }

  /// Start one shootdown by evaluating the residency predicate for every CPU.
  /// Use this only when the memory manager does not already carry a CPU set;
  /// its cost necessarily includes one predicate evaluation per CPU. The
  /// captured target list and all later polling still cost only the number of
  /// targets. Closure contracts:
  /// - `broadcastInvalidate` performs the architecture's broadcast form and
  ///   every barrier needed to make it complete before returning true.
  /// - `localInvalidate` performs the same invalidation on the calling CPU
  ///   before returning true.
  /// - `sendIpi` arranges for the target CPU to serve the ticket through
  ///   `serveTarget`, whose local invalidation precedes acknowledgment; true
  ///   means delivery was accepted, not that invalidation has completed.
  /// The initiating CPU is the caller's current CPU. `pause` shapes only a
  /// lost retry of the coordinator scratch gate; the residency predicate and
  /// architecture operations never invoke it.
  @_semantics("tarwin.context.any")
  public borrowing func begin(
    pause: () -> Void = {},
    initiatingCpu: Int,
    broadcastAvailable: Bool,
    isTarget: (Int) -> Bool,
    broadcastInvalidate: (UInt64) -> Bool,
    localInvalidate: (UInt64) -> Bool,
    sendIpi: (Int, UInt64) -> Bool
  ) -> TranslationShootdownStart {
    guard initiatingCpu >= 0, initiatingCpu < cpus.count else { return .invalid }
    let ticket: UInt64
    switch reserveTicket() {
    case .reserved(let reserved): ticket = reserved
    case .busy: return .busy
    case .exhausted: return .failed
    }

    var targetCount = 0
    for cpu in cpus.indices {
      // The residency predicate belongs to memory management and may consult
      // its own state, so it is never evaluated while this coordinator's
      // gate is held. Each capture write is still serialized against stale
      // completion scans, which may otherwise outlive their generation.
      guard isTarget(cpu) else { continue }
      gate.lock(pause: pause)
      targetScratch[targetCount] = cpu
      gate.unlock()
      targetCount += 1
    }
    let prepared = beginPrepared(
      ticket: ticket, targetCount: targetCount, initiatingCpu: initiatingCpu,
      broadcastAvailable: broadcastAvailable,
      broadcastInvalidate: broadcastInvalidate,
      localInvalidate: localInvalidate,
      sendIpi: sendIpi)
    return finishPrepared(prepared) { completion(pause: pause) }
  }

  /// Interrupt-safe form of predicate target capture. Each scratch write is
  /// masked independently so the memory-management residency predicate itself
  /// never runs with interrupts masked or with this coordinator's gate held.
  /// Architecture invalidation and IPI delivery remain outside the mask for
  /// the same reason; the final evidence scan is masked as one gate section.
  @_semantics("tarwin.context.any")
  public borrowing func beginInterrupts(
    pause: () -> Void = {},
    initiatingCpu: Int,
    broadcastAvailable: Bool,
    isTarget: (Int) -> Bool,
    broadcastInvalidate: (UInt64) -> Bool,
    localInvalidate: (UInt64) -> Bool,
    sendIpi: (Int, UInt64) -> Bool,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> TranslationShootdownStart {
    guard initiatingCpu >= 0, initiatingCpu < cpus.count else { return .invalid }
    let ticket: UInt64
    switch reserveTicket() {
    case .reserved(let reserved): ticket = reserved
    case .busy: return .busy
    case .exhausted: return .failed
    }

    var targetCount = 0
    for cpu in cpus.indices {
      // The residency predicate belongs to memory management and may consult
      // its own state, so it is never evaluated while this coordinator's
      // gate is held. Each capture write is still serialized against stale
      // completion scans, which may otherwise outlive their generation.
      guard isTarget(cpu) else { continue }
      withGateInterrupts(pause: pause, mask: mask, restore: restore) {
        targetScratch[targetCount] = cpu
      }
      targetCount += 1
    }
    let prepared = beginPrepared(
      ticket: ticket, targetCount: targetCount, initiatingCpu: initiatingCpu,
      broadcastAvailable: broadcastAvailable,
      broadcastInvalidate: broadcastInvalidate,
      localInvalidate: localInvalidate,
      sendIpi: sendIpi)
    return finishPrepared(prepared) {
      completionInterrupts(pause: pause, mask: mask, restore: restore)
    }
  }

  /// Serve one target CPU's outstanding invalidation request. This is the
  /// complete remote half of the IPI contract: sample the exact owed ticket,
  /// perform the architecture invalidation on the CPU that owns that mailbox,
  /// and only then acknowledge the ticket. A refused invalidation remains
  /// unacknowledged. If abandonment and retry supersede the ticket while this
  /// CPU is running, the result is explicit uncertainty and the newest request
  /// remains to be served; neither generation may count uncertain evidence.
  ///
  /// Service deliberately reads the mailbox rather than the coordinator's
  /// active-generation word. IPI delivery is accepted before that word is
  /// published, so a prompt target can validly run while a poller still sees
  /// no active generation. The mailbox ticket is the target's evidence; the
  /// active word is only the coordinator's completion-scan admission.
  ///
  /// The post-acknowledgment request read is the conservative linearization
  /// check: if it still names the same ticket, any retry request was published
  /// after the acknowledgment and cannot have been satisfied by it. If it
  /// names a newer ticket the outcome is reported as superseded even when the
  /// acknowledgment might have won the race, because backing for a failed or
  /// abandoned generation already requires the retry to be served exactly.
  /// Service cost is one indexed mailbox access and the architecture
  /// invalidation, never a scan of the coordinator's target list or unrelated
  /// CPUs.
  @_semantics("tarwin.context.any")
  public borrowing func serveTarget(
    on cpu: Int,
    invalidate: (UInt64) -> Bool
  ) -> TranslationShootdownTargetOutcome {
    guard cpu >= 0, cpu < cpus.count else { return .invalid }
    let ticket = cpus[cpu].mailbox.requestedTicket()
    guard ticket & 1 == 1, cpus[cpu].mailbox.completedTicket() < ticket else { return .none }
    guard invalidate(ticket) else { return .invalidationFailed(ticket: ticket) }
    guard cpus[cpu].mailbox.acknowledge(ticket), cpus[cpu].mailbox.requestedTicket() == ticket
    else { return .superseded(ticket: ticket) }
    return .acknowledged(ticket: ticket)
  }

  /// Interrupt-safe target service. Masking begins before the owed ticket is
  /// sampled and covers invalidation and acknowledgment, so a nested or
  /// re-entered shootdown handler on the same CPU cannot split service of one
  /// generation. The exact token is restored once even when there is no
  /// request, invalidation refuses, or the ticket was superseded.
  @_semantics("tarwin.context.any")
  public borrowing func serveTargetInterrupts(
    on cpu: Int,
    invalidate: (UInt64) -> Bool,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> TranslationShootdownTargetOutcome {
    let token = mask()
    defer { restore(token) }
    return serveTarget(on: cpu, invalidate: invalidate)
  }

  /// Scan the captured target list for `ticket`. The caller owns `gate`, which
  /// is what keeps this scan coherent if it outlives the generation that
  /// admitted it and overlaps capture for a later one.
  @_semantics("tarwin.context.any")
  private borrowing func incompleteLocked(ticket: UInt64) -> Bool {
    let count = publishedTargetCount.load(ordering: .acquiring)
    for position in 0..<count {
      let cpu = targetScratch[position]
      if cpus[cpu].mailbox.requestedTicket() == ticket
        && cpus[cpu].mailbox.completedTicket() < ticket
      {
        return true
      }
    }
    return false
  }

  /// Poll the current generation while the scratch gate is held. Reading
  /// the active ticket inside the gate is what keeps the poll linearizable
  /// with abandonment: cancellation can never make a scan of the old ticket
  /// look complete after the old generation has been retired.
  @_semantics("tarwin.context.any")
  private borrowing func completionLocked() -> TranslationShootdownCompletion {
    let ticket = state.load(ordering: .sequentiallyConsistent)
    guard ticket & 1 == 1 else { return .idle }
    guard !incompleteLocked(ticket: ticket) else { return .pending(ticket) }
    if finishActive(ticket) { return .complete(ticket) }
    // Terminal transitions are serialized by this gate, so a failed compare
    // is not evidence for either completion or abandonment.
    return .idle
  }

  /// Abandon the current generation while the scratch gate is held. The
  /// reservation remains owned across the state transition and every mailbox
  /// withdrawal, so no repair generation can interleave with half-cancelled
  /// target evidence or overwrite the captured target list being read here.
  @_semantics("tarwin.context.any")
  private borrowing func abandonLocked() -> TranslationShootdownAbandonment {
    let ticket = state.load(ordering: .sequentiallyConsistent)
    guard ticket & 1 == 1 else { return .idle }
    let count = publishedTargetCount.load(ordering: .acquiring)

    var unacknowledged = 0
    for position in 0..<count {
      let cpu = targetScratch[position]
      if cpus[cpu].mailbox.completedTicket() < ticket {
        unacknowledged += 1
      }
    }
    if unacknowledged == 0 {
      if finishActive(ticket) { return .complete(ticket) }
      return .idle
    }

    guard state.compareExchange(
      expected: ticket, desired: ticket + 1, ordering: .sequentiallyConsistent
    ).exchanged else { return .idle }
    for position in 0..<count {
      let cpu = targetScratch[position]
      cpus[cpu].mailbox.cancelRequest(ticket)
    }
    releaseReservation(ticket)
    return .abandoned(ticket: ticket, unacknowledged: unacknowledged)
  }

  /// Abandon the published active shootdown when memory ownership has
  /// decided that waiting for one of its captured targets is no longer
  /// useful — for example because the target CPU was removed or failed to
  /// accept service. This does not pretend the invalidation completed:
  /// backing whose translation needed the abandoned ticket remains unsafe
  /// until a repair shootdown completes. The operation first takes a
  /// completion snapshot; if every captured target had already acknowledged,
  /// the generation is finished normally. Otherwise its active state is
  /// withdrawn and its exact ticket is cancelled in every captured mailbox
  /// while the generation reservation is still held. The returned count is
  /// the exact pre-withdrawal snapshot; acknowledgments racing later cannot
  /// turn the abandoned generation into completion evidence. `pause` shapes
  /// only contention on the scratch gate and cannot make withdrawal complete.
  @_semantics("tarwin.context.any")
  public borrowing func abandon(
    pause: () -> Void = {}
  ) -> TranslationShootdownAbandonment {
    let ticket = state.load(ordering: .sequentiallyConsistent)
    guard ticket & 1 == 1 else { return .idle }
    gate.lock(pause: pause)
    let outcome = abandonLocked()
    gate.unlock()
    return outcome
  }

  /// Interrupt-safe abandonment. The mask covers the complete gate-protected
  /// evidence snapshot, state withdrawal and exact ticket cancellation edge;
  /// the exact caller token is restored after the gate is released. No
  /// architecture invalidation or IPI delivery runs inside this operation.
  @_semantics("tarwin.context.any")
  public borrowing func abandonInterrupts(
    pause: () -> Void = {},
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> TranslationShootdownAbandonment {
    let ticket = state.load(ordering: .sequentiallyConsistent)
    guard ticket & 1 == 1 else { return .idle }
    return withGateInterrupts(pause: pause, mask: mask, restore: restore) {
      abandonLocked()
    }
  }

  /// Poll the active shootdown. Completion becomes true exactly once every
  /// mailbox requested for this ticket has acknowledged it; the state then
  /// admits the next generation. Callers reusing backing must wait for
  /// `complete`, not merely for IPI delivery or for an idle state that an
  /// abandonment may have produced. The scan visits the captured target list,
  /// never unrelated CPUs. `pause` shapes only contention on the scratch gate;
  /// it is not a completion wait or retry policy.
  @_semantics("tarwin.context.any")
  public borrowing func completion(
    pause: () -> Void = {}
  ) -> TranslationShootdownCompletion {
    let ticket = state.load(ordering: .sequentiallyConsistent)
    guard ticket & 1 == 1 else { return .idle }
    gate.lock(pause: pause)
    let outcome = completionLocked()
    gate.unlock()
    return outcome
  }

  /// Interrupt-safe completion poll. The mask is taken only once the caller
  /// has an active ticket to scan and covers exactly the gate-protected
  /// captured-target scan and terminal ticket transition. Target-mailbox
  /// acknowledgments need no mask because they never own the coordinator
  /// gate.
  @_semantics("tarwin.context.any")
  public borrowing func completionInterrupts(
    pause: () -> Void = {},
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> TranslationShootdownCompletion {
    let ticket = state.load(ordering: .sequentiallyConsistent)
    guard ticket & 1 == 1 else { return .idle }
    return withGateInterrupts(pause: pause, mask: mask, restore: restore) {
      completionLocked()
    }
  }
}
