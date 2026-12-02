import Synchronization

/// Per-CPU mailbox for one machine clock-refresh generation. The coordinator
/// publishes an odd ticket only after the clock publication is visible; the
/// CPU acknowledges only after its lane publications and architectural
/// comparator have been reevaluated. Tickets are monotonically increasing, so
/// a stale acknowledgment can never satisfy a later transition.
public struct DeepClockRefreshCpuState: ~Copyable, Sendable {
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
  public borrowing func requestedTicket() -> UInt64 {
    requested.load(ordering: .acquiring)
  }

  @_semantics("tarwin.context.any")
  public borrowing func completedTicket() -> UInt64 {
    completed.load(ordering: .acquiring)
  }

  /// Withdraw exactly `ticket`'s outstanding request. The replacement is
  /// the following even value, which is never a servable refresh ticket. A
  /// newer request already published by a retry is never moved backwards.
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

  /// Record that this CPU refreshed through `ticket`. The exact-equality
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

/// A stable reference to one per-CPU clock-refresh mailbox. The referenced
/// state is a per-CPU variable or other allocation whose lifetime covers the
/// rendezvous. Unchecked sendability is the raw per-CPU lifetime boundary;
/// the mailbox contents themselves are atomic.
@safe
public struct DeepClockRefreshCpuReference: @unchecked Sendable {
  public let state: UnsafePointer<DeepClockRefreshCpuState>

  // Invariant: The caller's promise, taken once (see the type's comment):
  // `state` is an initialized mailbox that outlives the rendezvous.
  @_semantics("tarwin.context.any")
  public init(_ state: UnsafePointer<DeepClockRefreshCpuState>) {
    unsafe self.state = state
  }

  var mailbox: DeepClockRefreshCpuState {
    // Invariant: The mailbox is initialized and alive by the initializer's
    // contract, and all of its state is atomic.
    @_semantics("tarwin.context.any")
    unsafeAddress { unsafe state }
  }

  @_semantics("tarwin.context.any")
  borrowing func request(_ ticket: UInt64) {
    mailbox.request(ticket)
  }

  @_semantics("tarwin.context.any")
  borrowing func requestedTicket() -> UInt64 {
    mailbox.requestedTicket()
  }

  @_semantics("tarwin.context.any")
  borrowing func completedTicket() -> UInt64 {
    mailbox.completedTicket()
  }

  @_semantics("tarwin.context.any")
  borrowing func cancelRequest(_ ticket: UInt64) {
    mailbox.cancelRequest(ticket)
  }

  @_semantics("tarwin.context.any")
  borrowing func acknowledge(_ ticket: UInt64) -> Bool {
    mailbox.acknowledge(ticket)
  }
}

public enum DeepClockRefreshStart: Equatable, Sendable {
  /// Every target CPU has already refreshed. The ticket is complete.
  case complete(UInt64)
  /// Remote refreshes are in flight; poll completion before entering another
  /// clock transition or treating the machine state as fully republished.
  case pending(UInt64)
  /// Another clock refresh has not completed or been abandoned.
  case busy
  /// The CPU references, initiating CPU or target list are malformed.
  case invalid
  /// The clock publication itself was refused. No mailbox was requested.
  case rejected
  /// The publication succeeded but the local refresh or one remote delivery
  /// was refused. The coordinator is again idle so the machine owner can
  /// repair the cause and retry; this case is explicit uncertainty, never a
  /// completed transition.
  case failed
}

public enum DeepClockRefreshCompletion: Equatable, Sendable {
  case idle
  case pending(UInt64)
  case complete(UInt64)
}

/// Outcome of explicitly abandoning a published clock-refresh generation.
/// Abandonment never rewinds the already-published clock: it withdraws the
/// exact generation tickets that were still outstanding and makes a repair
/// publication possible. `complete` means every captured target acknowledgment
/// was already present in the pre-withdrawal snapshot, so the generation's
/// evidence is not uncertain after all. `abandoned` counts the captured target
/// entries missing from that snapshot; duplicate target entries are counted
/// separately exactly as they are delivered.
public enum DeepClockRefreshAbandonment: Equatable, Sendable {
  case idle
  case complete(UInt64)
  case abandoned(ticket: UInt64, unacknowledged: Int)
}

/// Machine-wide rendezvous for awake clock publications such as a UTC step,
/// slew or leap-smear change. This type owns no time-page writing, lane
/// refresh, IPI mechanism, CPU-online policy or blocking primitive: the time
/// and platform composers supply those operations. Its exact contract is the
/// ordering and evidence — validate and capture targets, publish the clock
/// first, publish per-CPU requests second, refresh the local target and only
/// then accept remote deliveries. Completion is never reported before every
/// captured target mailbox has acknowledged the same ticket.
///
/// `beginAfterPublication`, `abandon` and `completion` are coordinator
/// operations and are serialized by the machine clock-transition lock that
/// already serializes the underlying time-page update. Per-CPU `requestedRefresh`
/// and `acknowledgeRefresh` run concurrently on their target CPUs and touch
/// only atomic mailbox state. The coordinator consequently has no spin lock
/// of its own and no interrupt-versus-thread deadlock shape.
///
/// The target list is copied synchronously before publication and need not
/// outlive the call. Starting and polling cost the captured target count,
/// never the number of unrelated CPUs in the machine. The list may contain a
/// CPU more than once: duplicates cost redundant delivery attempts but cannot
/// impersonate another CPU, because completion still reads the mailbox named
/// by each captured entry.
@safe
public struct DeepClockRefreshRendezvous: ~Copyable, @unchecked Sendable {
  // Bit zero: refresh in flight. The odd value itself is its ticket. This
  // word is published only after every mailbox request and accepted delivery
  // is visible; a poller must never see an empty active generation.
  private let state = Atomic<UInt64>(0)
  // Same ticket space, used only to serialize preparation. A refused or
  // failed start skips a ticket rather than exposing it as active evidence.
  private let reservation = Atomic<UInt64>(0)
  private let publishedTargetCount = Atomic<Int>(0)
  private let cpus: UnsafeBufferPointer<DeepClockRefreshCpuReference>
  private let targetScratch: UnsafeMutableBufferPointer<Int>

  // Invariant: The caller's promise, taken once (see the type's comment):
  // both tables are initialized, pinned and outlive the rendezvous, which
  // only ever reads the CPU table and writes target indexes below the count
  // of a generation it owns. Coordinator operations are externally serialized
  // as the type comment states.
  @_semantics("tarwin.context.any")
  public init?(
    cpus: UnsafeBufferPointer<DeepClockRefreshCpuReference>,
    targetScratch: UnsafeMutableBufferPointer<Int>
  ) {
    guard targetScratch.count >= cpus.count else { return nil }
    // Duplicate mailboxes would let one CPU's acknowledgment stand for two
    // different targets. The table is fixed at boot, so this exact quadratic
    // validation runs once and never allocates.
    for i in cpus.indices {
      for j in (i + 1)..<cpus.count where unsafe cpus[i].state == cpus[j].state { return nil }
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
    // The scratch entries were written by the serialized coordinator before
    // publication. This release pair is what admits pollers; before it the
    // active generation does not exist and cannot complete empty.
    publishedTargetCount.store(targetCount, ordering: .releasing)
    state.store(ticket, ordering: .releasing)
  }

  /// Validate an explicit target list before any generation state changes.
  // Invariant: `indexes` addresses initialized Int elements for its whole
  // count. Every subscript is below that count, checked here.
  @_semantics("tarwin.context.any")
  @unsafe private func explicitTargetsValid(_ indexes: UnsafeBufferPointer<Int>) -> Bool {
    let cpuCount = unsafe cpus.count
    guard indexes.count <= cpuCount else { return false }
    guard let base = indexes.baseAddress else { return indexes.isEmpty }
    for position in 0..<indexes.count {
      let cpu = unsafe base[position]
      guard cpu >= 0, cpu < cpuCount else { return false }
    }
    return true
  }

  /// Copy an already validated explicit target list into the generation's
  /// pinned scratch. The caller holds the ticket reservation and coordinator
  // serialization described by the type.
  // Invariant: as `explicitTargetsValid`; `targetScratch` has at least
  // `cpus.count` initialized slots and `indexes.count <= cpus.count`.
  @_semantics("tarwin.context.any")
  @unsafe private func copyExplicitTargets(_ indexes: UnsafeBufferPointer<Int>) -> Int {
    guard let base = indexes.baseAddress else { return 0 }
    var count = 0
    for position in 0..<indexes.count {
      unsafe targetScratch[count] = unsafe base[position]
      count += 1
    }
    return count
  }

  /// Publish one awake clock transition and rendezvous the captured target
  /// CPUs behind it. Closure contracts:
  /// - `publish` performs the time-page update and returns whether the new
  ///   clock was accepted. It runs before every mailbox request, so no CPU
  ///   can ever receive refresh work for a clock that does not exist.
  /// - `refreshLocal` performs the complete lane/comparator refresh for the
  ///   initiating CPU when that CPU is a target. It runs after publication.
  /// - `kick` arranges for the target CPU to perform the same refresh and
  ///   acknowledge the ticket; true means delivery was accepted, not that the
  ///   refresh has completed.
  ///
  /// The closure capture order is therefore structural evidence rather than a
  /// comment: target capture and publication authorization happen before
  /// mutation, clock publication happens before refresh request publication,
  /// and completion evidence remains pending until each captured target
  /// acknowledges exactly this ticket.
  @_semantics("tarwin.context.any")
  @unsafe public borrowing func beginAfterPublication(
    initiatingCpu: Int,
    targets: UnsafeBufferPointer<Int>,
    publish: () -> Bool,
    refreshLocal: (UInt64) -> Bool,
    kick: (Int, UInt64) -> Bool
  ) -> DeepClockRefreshStart {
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

    let targetCount = unsafe copyExplicitTargets(targets)
    guard publish() else {
      abandonUnpublished(ticket)
      return .rejected
    }

    var initiatingTarget = false
    var remoteTargets = 0
    for position in 0..<targetCount {
      let cpu = unsafe targetScratch[position]
      unsafe cpus[cpu].request(ticket)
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

    if initiatingTarget {
      guard refreshLocal(ticket) else {
        abandonUnpublished(ticket)
        return .failed
      }
      // The mailbox was already published, so this acknowledgment cannot be
      // mistaken for a stray or future one.
      _ = unsafe cpus[initiatingCpu].acknowledge(ticket)
    }

    if remoteTargets != 0 {
      for position in 0..<targetCount {
        let cpu = unsafe targetScratch[position]
        guard cpu != initiatingCpu else { continue }
        guard kick(cpu, ticket) else {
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

  /// Return the outstanding refresh ticket for one target CPU, or nil when
  /// there is none or the newest request has already been acknowledged. A
  /// target interrupt or execution context calls this before refreshing its
  /// lane and comparator. Repeating a stale interrupt is harmless: the ticket
  /// either remains the same idempotent refresh or has advanced beyond the
  /// completed one.
  @_semantics("tarwin.context.any")
  public borrowing func requestedRefresh(on cpu: Int) -> UInt64? {
    let cpuCount = unsafe cpus.count
    guard cpu >= 0, cpu < cpuCount else { return nil }
    let ticket = unsafe cpus[cpu].requestedTicket()
    let completed = unsafe cpus[cpu].completedTicket()
    guard ticket & 1 == 1, completed < ticket else { return nil }
    return ticket
  }

  /// Acknowledge a ticket after the target CPU's complete refresh. False is
  /// exact evidence that the ticket is not the CPU's newest request — either
  /// the caller passed a malformed/stale ticket or a retry superseded an
  /// abandoned generation.
  @_semantics("tarwin.context.any")
  @discardableResult
  public borrowing func acknowledgeRefresh(on cpu: Int, ticket: UInt64) -> Bool {
    let cpuCount = unsafe cpus.count
    guard cpu >= 0, cpu < cpuCount else { return false }
    return unsafe cpus[cpu].acknowledge(ticket)
  }

  /// Abandon the published active refresh when machine ownership has decided
  /// that waiting for one of its captured targets is no longer useful — for
  /// example because the target was removed or failed to accept service.
  /// This does not undo the clock publication and does not pretend the
  /// refresh completed. The operation first takes a completion snapshot: if
  /// every captured target had already acknowledged, the generation is
  /// finished normally. Otherwise the active state is withdrawn and every
  /// outstanding mailbox request is cancelled while the reservation is still
  /// held, so a repair generation cannot interleave with half-withdrawn
  /// mailboxes. The returned count is that exact pre-withdrawal snapshot;
  /// acknowledgments that race later cannot turn the abandoned generation
  /// into completion evidence.
  @_semantics("tarwin.context.any")
  public borrowing func abandon() -> DeepClockRefreshAbandonment {
    let ticket = state.load(ordering: .sequentiallyConsistent)
    guard ticket & 1 == 1 else { return .idle }
    let count = publishedTargetCount.load(ordering: .acquiring)

    var unacknowledged = 0
    for position in 0..<count {
      let cpu = unsafe targetScratch[position]
      if unsafe cpus[cpu].completedTicket() < ticket {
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
      let cpu = unsafe targetScratch[position]
      unsafe cpus[cpu].cancelRequest(ticket)
    }
    releaseReservation(ticket)
    return .abandoned(ticket: ticket, unacknowledged: unacknowledged)
  }

  /// Poll the active refresh. Completion becomes true exactly once every
  /// mailbox requested for this ticket has acknowledged it; the state then
  /// admits the next generation. The scan visits the captured target list,
  /// never unrelated CPUs.
  @_semantics("tarwin.context.any")
  public borrowing func completion() -> DeepClockRefreshCompletion {
    let ticket = state.load(ordering: .sequentiallyConsistent)
    guard ticket & 1 == 1 else { return .idle }
    let count = publishedTargetCount.load(ordering: .acquiring)
    var incomplete = false
    for position in 0..<count {
      let cpu = unsafe targetScratch[position]
      let requested = unsafe cpus[cpu].requestedTicket()
      let completed = unsafe cpus[cpu].completedTicket()
      if requested == ticket && completed < ticket {
        incomplete = true
        break
      }
    }
    guard !incomplete else { return .pending(ticket) }
    if finishActive(ticket) { return .complete(ticket) }
    // Coordinator operations are externally serialized, so a failed final
    // compare can only come from an incorrect concurrent poller. The refresh
    // is complete either way once another poller won that single transition.
    return .complete(ticket)
  }
}
