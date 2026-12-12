import KCore

/// Per-CPU mailbox for one translation shootdown generation. The coordinator
/// publishes a ticket before signalling the CPU; the CPU acknowledges only
/// after its local invalidation and architecture-required barriers complete.
/// Tickets are odd, monotonically increasing coordinator states, so a stale
/// acknowledgment can never satisfy a later shootdown.
public struct TranslationShootdownCpuState: ~Copyable, Sendable {
  private let requested = KernelAtomicUInt64(0)
  private let completed = KernelAtomicUInt64(0)

  public init() {}

  private static func publishMaximum(_ atomic: borrowing KernelAtomicUInt64, _ value: UInt64) {
    while true {
      let old = atomic.loadAcquire()
      if old >= value { return }
      if atomic.compareExchangeAcquire(
        expected: old, desired: value
      ).exchanged {
        return
      }
    }
  }

  borrowing func request(_ ticket: UInt64) {
    // The coordinator admits only one shootdown generation at a time, so
    // requests to one mailbox are already serialized. A release store is the
    // publication edge required before the platform's IPI mechanism runs.
    requested.storeRelease(ticket)
  }

  borrowing func requestedTicket() -> UInt64 {
    requested.loadAcquire()
  }

  borrowing func completedTicket() -> UInt64 {
    completed.loadAcquire()
  }

  /// Record that this CPU invalidated through `ticket`. False means the
  /// ticket was never requested here (or is not a shootdown ticket), which
  /// prevents a stray handler from fabricating completion evidence. The
  /// invalidation closure already owns the architecture barrier that proves
  /// the invalidation complete; this atomic records only that evidence and
  /// publishes no backing-memory payload.
  @discardableResult
  public borrowing func acknowledge(_ ticket: UInt64) -> Bool {
    guard ticket & 1 == 1, ticket <= requested.loadAcquire() else { return false }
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

  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given, and
  // anything written to it here is at positions inside its own count.
  public init(_ state: UnsafePointer<TranslationShootdownCpuState>) {
    unsafe self.state = state  // Invariant: the per-CPU state is the caller's allocation whose lifetime covers the coordinator, per the reference contract.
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
@safe
public struct TranslationShootdown: ~Copyable, @unchecked Sendable {
  // Bit zero: shootdown in flight. The odd value itself is its ticket.
  private let state = KernelAtomicUInt64(0)
  private let cpus: UnsafeBufferPointer<TranslationShootdownCpuReference>

  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given, and
  // anything written to it here is at positions inside its own count.
  public init?(cpus: UnsafeBufferPointer<TranslationShootdownCpuReference>) {
    guard !cpus.isEmpty else { return nil }
    // Duplicate mailboxes would let one CPU's acknowledgment stand for two
    // different targets. The table is fixed at boot, so this exact quadratic
    // validation runs once and never allocates.
    for i in cpus.indices {
      for j in (i + 1)..<cpus.count where unsafe cpus[i].state == cpus[j].state { return nil }  // Invariant: the cpus buffer is the caller's boot-fixed storage, alive for the coordinator; both indices are inside its count.
    }
    unsafe self.cpus = cpus  // Invariant: the cpus buffer is the caller's, kept allocated and reached through nothing mutable while the coordinator is used.
  }

  private enum TicketReservation {
    case reserved(UInt64)
    case busy
    case exhausted
  }

  private func reserveTicket() -> TicketReservation {
    while true {
      let before = state.loadAcquire()
      if before & 1 != 0 { return .busy }
      // The finish transition adds one more; reserve enough headroom that the
      // odd ticket can always become the following even idle state.
      guard before <= UInt64.max - 3 else { return .exhausted }
      let ticket = before + 1
      if state.compareExchangeAcquire(
        expected: before, desired: ticket
      ).exchanged {
        return .reserved(ticket)
      }
    }
  }

  @discardableResult
  private func finish(_ ticket: UInt64) -> Bool {
    state.compareExchangeAcquire(
      expected: ticket, desired: ticket + 1
    ).exchanged
  }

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
  // Invariant: the pointer names a record its supplier keeps allocated and
  // initialized for as long as this value is used (the supplier's contract);
  // it is reached only for the duration of this call.
  public borrowing func begin(
    initiatingCpu: Int,
    broadcastAvailable: Bool,
    isTarget: (Int) -> Bool,
    broadcastInvalidate: (UInt64) -> Bool,
    localInvalidate: (UInt64) -> Bool,
    sendIpi: (Int, UInt64) -> Bool
  ) -> TranslationShootdownStart {
    guard initiatingCpu >= 0, unsafe initiatingCpu < cpus.count else { return .invalid }
    let ticket: UInt64
    switch reserveTicket() {
    case .reserved(let reserved): ticket = reserved
    case .busy: return .busy
    case .exhausted: return .failed
    }

    var targetCount = 0
    var initiatingTarget = false
    for cpu in unsafe cpus.indices where isTarget(cpu) {
      unsafe cpus[cpu].state.pointee.request(ticket)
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
      _ = unsafe cpus[initiatingCpu].state.pointee.acknowledge(ticket)
    }

    if remoteTargets != 0 {
      for cpu in unsafe cpus.indices
      where unsafe cpu != initiatingCpu && cpus[cpu].state.pointee.requestedTicket() == ticket {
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
  // Invariant: the pointer names a record its supplier keeps allocated and
  // initialized for as long as this value is used (the supplier's contract);
  // it is reached only for the duration of this call.
  public borrowing func completion() -> TranslationShootdownCompletion {
    let ticket = state.loadAcquire()
    guard ticket & 1 == 1 else { return .idle }
    for cpu in unsafe cpus.indices {
      if unsafe cpus[cpu].state.pointee.requestedTicket() == ticket
        && cpus[cpu].state.pointee.completedTicket() < ticket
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
