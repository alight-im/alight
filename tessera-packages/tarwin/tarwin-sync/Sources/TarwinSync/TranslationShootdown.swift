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
  /// The CPU references or initiating CPU are malformed.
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
/// reference buffer; all mutable shared state is atomic.
///
/// `isTarget` is the translation-residency snapshot for one context: true for
/// a CPU that may hold a translation of the identity being invalidated. ASID
/// or PCID use keeps that set narrow; CPUs not running the context are not
/// interrupted. The snapshot is consumed once at start and captured in the
/// per-CPU mailboxes, so later scheduling changes cannot retract a required
/// acknowledgment.
public struct TranslationShootdown: ~Copyable, @unchecked Sendable {
  // Bit zero: shootdown in flight. The odd value itself is its ticket.
  private let state = Atomic<UInt64>(0)
  private let cpus: PinnedSlab<TranslationShootdownCpuReference>

  // Invariant: The caller's promise, taken once (see the type's comment):
  // the reference table is initialized and outlives the coordinator, which
  // only ever reads it.
  @_semantics("tarwin.context.any")
  public init?(cpus: UnsafeBufferPointer<TranslationShootdownCpuReference>) {
    guard let cpus = unsafe PinnedSlab(UnsafeMutableBufferPointer(mutating: cpus)) else {
      return nil
    }
    // Duplicate mailboxes would let one CPU's acknowledgment stand for two
    // different targets. The table is fixed at boot, so this exact quadratic
    // validation runs once and never allocates.
    for i in cpus.indices {
      for j in (i + 1)..<cpus.count where unsafe cpus[i].state == cpus[j].state { return nil }
    }
    self.cpus = cpus
  }

  private enum TicketReservation {
    case reserved(UInt64)
    case busy
    case exhausted
  }

  @_semantics("tarwin.context.any")
  private func reserveTicket() -> TicketReservation {
    while true {
      let before = state.load(ordering: .sequentiallyConsistent)
      if before & 1 != 0 { return .busy }
      // The finish transition adds one more; reserve enough headroom that the
      // odd ticket can always become the following even idle state.
      guard before <= UInt64.max - 3 else { return .exhausted }
      let ticket = before + 1
      if state.compareExchange(
        expected: before, desired: ticket, ordering: .sequentiallyConsistent
      ).exchanged {
        return .reserved(ticket)
      }
    }
  }

  @_semantics("tarwin.context.any")
  @discardableResult
  private func finish(_ ticket: UInt64) -> Bool {
    state.compareExchange(
      expected: ticket, desired: ticket + 1, ordering: .sequentiallyConsistent
    ).exchanged
  }

  @_semantics("tarwin.context.any")
  private func abandon(_ ticket: UInt64) {
    _ = finish(ticket)
  }

  /// Start one shootdown. Closure contracts:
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
    var initiatingTarget = false
    for cpu in cpus.indices where isTarget(cpu) {
      cpus[cpu].mailbox.request(ticket)
      targetCount += 1
      if cpu == initiatingCpu { initiatingTarget = true }
    }

    if targetCount == 0 {
      guard finish(ticket) else { return .failed }
      return .complete(ticket)
    }

    let remoteTargets = targetCount - (initiatingTarget ? 1 : 0)
    if remoteTargets != 0 && broadcastAvailable {
      guard broadcastInvalidate(ticket) else {
        abandon(ticket)
        return .failed
      }
      guard finish(ticket) else { return .failed }
      return .complete(ticket)
    }

    if initiatingTarget {
      guard localInvalidate(ticket) else {
        abandon(ticket)
        return .failed
      }
      // The mailbox was already published, so this acknowledgment cannot be
      // mistaken for a stray or future one.
      _ = cpus[initiatingCpu].mailbox.acknowledge(ticket)
    }

    if remoteTargets != 0 {
      for cpu in cpus.indices
      where cpu != initiatingCpu && cpus[cpu].mailbox.requestedTicket() == ticket {
        guard sendIpi(cpu, ticket) else {
          abandon(ticket)
          return .failed
        }
      }
    }

    switch completion() {
    case .complete:
      return .complete(ticket)
    case .pending:
      return .pending(ticket)
    case .idle:
      return .failed
    }
  }

  /// Poll the active shootdown. Completion becomes true exactly once every
  /// mailbox requested for this ticket has acknowledged it; the state then
  /// admits the next generation. Callers reusing backing must wait for this
  /// result, not merely for IPI delivery.
  @_semantics("tarwin.context.any")
  public borrowing func completion() -> TranslationShootdownCompletion {
    let ticket = state.load(ordering: .sequentiallyConsistent)
    guard ticket & 1 == 1 else { return .idle }
    for cpu in cpus.indices {
      if cpus[cpu].mailbox.requestedTicket() == ticket
        && cpus[cpu].mailbox.completedTicket() < ticket
      {
        return .pending(ticket)
      }
    }
    if finish(ticket) { return .complete(ticket) }
    // A concurrent poller may have won the single completion transition; the
    // shootdown itself is complete either way.
    return .complete(ticket)
  }
}
