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

  /// Record that this CPU invalidated through `ticket`. False means the
  /// ticket was never requested here (or is not a shootdown ticket), which
  /// prevents a stray handler from fabricating completion evidence.
  @_semantics("tarwin.context.any")
  @discardableResult
  public borrowing func acknowledge(_ ticket: UInt64) -> Bool {
    guard ticket & 1 == 1, ticket <= requested.load(ordering: .acquiring) else { return false }
    Self.publishMaximum(completed, ticket)
    return true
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
  /// Another shootdown has not completed.
  case busy
  /// The CPU references, initiating CPU or target list are malformed.
  case invalid
  /// An architecture operation failed. No backing may be reused on this
  /// evidence; the coordinator is again idle so the caller can retry.
  case failed
}

public enum TranslationShootdownCompletion: Equatable, Sendable {
  case idle
  case pending(UInt64)
  case complete(UInt64)
}

/// Cross-core TLB shootdown coordination. This type owns no instruction
/// encodings, IPI mechanism, CPU mask policy or blocking primitive: the
/// architecture/platform composition supplies those operations. Its exact
/// contract is the ordering and evidence — target publication, broadcast
/// versus IPI selection, per-CPU acknowledgment, and no completion before
/// every CPU that may hold the translation has invalidated. Unchecked
/// sendability is the same caller-owned-memory lifetime boundary as its CPU
/// reference and target-list buffers; all mutable shared state is atomic or
/// serialized by the coordinator gate.
///
/// `isTarget` is the translation-residency snapshot for one context: true for
/// a CPU that may hold a translation of the identity being invalidated. ASID
/// or PCID use keeps that set narrow; CPUs not running the context are not
/// interrupted. The snapshot is consumed once at start and captured in the
/// caller-pinned target list, so later scheduling changes cannot retract a
/// required acknowledgment. Where the memory manager already has the set
/// materialized, the `targets` form is the scale form: starting and polling
/// cost the target count rather than the machine's CPU count.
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
  ) -> TranslationShootdownStart {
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
      return .complete(ticket)
    }

    if remoteTargets != 0 && broadcastAvailable {
      guard broadcastInvalidate(ticket) else {
        abandonUnpublished(ticket)
        return .failed
      }
      // The broadcast contract is synchronous completion evidence for every
      // target. No per-CPU acknowledgment remains to publish or poll.
      abandonUnpublished(ticket)
      return .complete(ticket)
    }

    if initiatingTarget {
      guard localInvalidate(ticket) else {
        abandonUnpublished(ticket)
        return .failed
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
          abandonUnpublished(ticket)
          return .failed
        }
      }
    }

    publishActive(ticket: ticket, targetCount: targetCount)
    switch completion() {
    case .complete: return .complete(ticket)
    case .pending: return .pending(ticket)
    case .idle: return .failed
    }
  }

  /// Start one shootdown for an already materialized target list. This is
  /// the form memory management uses when its translation-residency snapshot
  /// is already a CPU set: validation, publication, signalling and polling
  /// are proportional to the target count, not to unrelated CPUs. The buffer
  /// is copied synchronously and need not outlive the call. Every index must
  /// name a CPU of the coordinator table.
  @_semantics("tarwin.context.any")
  @unsafe public borrowing func begin(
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

    gate.lock()
    let targetCount = unsafe copyExplicitTargets(targets)
    gate.unlock()
    return beginPrepared(
      ticket: ticket, targetCount: targetCount, initiatingCpu: initiatingCpu,
      broadcastAvailable: broadcastAvailable,
      broadcastInvalidate: broadcastInvalidate,
      localInvalidate: localInvalidate,
      sendIpi: sendIpi)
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
  /// - `sendIpi` arranges for the target CPU to perform that local
  ///   invalidation and then acknowledge the ticket; true means delivery was
  ///   accepted, not that invalidation has completed.
  /// The initiating CPU is the caller's current CPU.
  @_semantics("tarwin.context.any")
  public borrowing func begin(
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
      gate.lock()
      targetScratch[targetCount] = cpu
      gate.unlock()
      targetCount += 1
    }
    return beginPrepared(
      ticket: ticket, targetCount: targetCount, initiatingCpu: initiatingCpu,
      broadcastAvailable: broadcastAvailable,
      broadcastInvalidate: broadcastInvalidate,
      localInvalidate: localInvalidate,
      sendIpi: sendIpi)
  }

  /// Poll the active shootdown. Completion becomes true exactly once every
  /// mailbox requested for this ticket has acknowledged it; the state then
  /// admits the next generation. Callers reusing backing must wait for this
  /// result, not merely for IPI delivery. The scan visits the captured target
  /// list, never unrelated CPUs.
  @_semantics("tarwin.context.any")
  public borrowing func completion() -> TranslationShootdownCompletion {
    let ticket = state.load(ordering: .sequentiallyConsistent)
    guard ticket & 1 == 1 else { return .idle }
    gate.lock()
    let count = publishedTargetCount.load(ordering: .acquiring)
    var incomplete = false
    for position in 0..<count {
      let cpu = targetScratch[position]
      if cpus[cpu].mailbox.requestedTicket() == ticket
        && cpus[cpu].mailbox.completedTicket() < ticket
      {
        incomplete = true
        break
      }
    }
    gate.unlock()
    guard !incomplete else { return .pending(ticket) }
    if finishActive(ticket) { return .complete(ticket) }
    // A concurrent poller may have won the single completion transition; the
    // shootdown itself is complete either way.
    return .complete(ticket)
  }
}
