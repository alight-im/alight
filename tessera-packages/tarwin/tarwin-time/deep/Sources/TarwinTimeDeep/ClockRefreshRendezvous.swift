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

/// Start of a rendezvous whose publication cannot be rewound or usefully
/// republished as the same transition, such as the one suspend publication of
/// a sleep cycle. Unlike `DeepClockRefreshStart.failed`, a refused delivery
/// leaves the exact generation active so the machine owner can retry delivery
/// instead of losing the only evidence that can ever satisfy it.
public enum DeepClockRefreshIrreversibleStart: Equatable, Sendable {
  /// Every target CPU has already acknowledged. The ticket is complete.
  case complete(UInt64)
  /// The generation is active and every accepted delivery has been arranged;
  /// one or more acknowledgments are still owed.
  case pending(UInt64)
  /// The publication and mailbox requests are visible, but arranging delivery
  /// to `cpu` was refused. The generation remains active under `ticket` and
  /// `retryDelivery` can arrange the same exact service later.
  case deliveryRefused(ticket: UInt64, cpu: Int)
  /// Another clock refresh has not completed or been abandoned.
  case busy
  /// The CPU references, initiating CPU or target list are malformed.
  case invalid
  /// The publication itself was refused. No mailbox was requested.
  case rejected
  /// The ticket space is exhausted before a well-defined generation exists.
  case exhausted
}

/// Result of arranging delivery for the incomplete targets of the active
/// generation. Delivery acceptance is not completion evidence; completion
/// still comes only from the exact per-CPU acknowledgments.
public enum DeepClockRefreshDelivery: Equatable, Sendable {
  case idle
  case complete(UInt64)
  case pending(UInt64)
  case deliveryRefused(ticket: UInt64, cpu: Int)
}

public enum DeepClockRefreshCompletion: Equatable, Sendable {
  case idle
  case pending(UInt64)
  case complete(UInt64)
}

/// Outcome of starting a repairable clock refresh whose target list is the
/// machine clock-admission table itself. The nested rendezvous result keeps
/// every ordinary publication, delivery and completion outcome exact; the
/// additional cases are evidence-consistency failures detected before any
/// ticket was reserved or any clock mutation attempted.
public enum DeepClockEpochRefreshStart: Equatable, Sendable {
  /// Capture succeeded and the ordinary rendezvous start produced this exact
  /// outcome.
  case started(DeepClockRefreshStart)
  /// The admission table and rendezvous mailbox table do not describe the
  /// same fixed CPU-index space. This is machine-construction evidence: an
  /// admitted CPU outside the mailbox table could otherwise be silently
  /// omitted or, worse, interpreted through another CPU's mailbox.
  case admissionMailboxMismatch
  /// The CPU initiating the transition has no proof of membership in the
  /// clock epoch it is attempting to republish. Its local lane cannot be
  /// refreshed against that clock, so the machine must not publish the
  /// transition as machine-wide evidence.
  case initiatingCPUUnproven
  /// The initiating CPU is epoch-proven but currently withheld from refresh
  /// participation. A withheld CPU cannot refresh its own lane, so allowing
  /// it to publish a machine transition would manufacture completion evidence
  /// for a lane that was not repaired.
  case initiatingCPUUnavailable
}

/// Outcome of starting an irreversible clock refresh from exact clock-epoch
/// admission evidence. As with the repairable form, consistency failures are
/// distinct from every publication and delivery outcome and happen before
/// mutation.
public enum DeepClockEpochIrreversibleRefreshStart: Equatable, Sendable {
  /// Capture succeeded and the ordinary irreversible rendezvous start
  /// produced this exact outcome.
  case started(DeepClockRefreshIrreversibleStart)
  /// The admission table and rendezvous mailbox table do not describe the
  /// same fixed CPU-index space.
  case admissionMailboxMismatch
  /// The initiating CPU is not admitted to the epoch it is attempting to
  /// transition.
  case initiatingCPUUnproven
  /// The initiating CPU is admitted but currently withheld from refresh
  /// participation and therefore cannot perform the local lane repair this
  /// irreversible transition requires.
  case initiatingCPUUnavailable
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

/// Machine-wide rendezvous for clock publications such as a UTC step, slew,
/// leap-smear change or system-suspend transition. This type owns no
/// time-page writing, lane refresh, IPI mechanism, CPU-online policy or
/// blocking primitive: the time and platform composers supply those
/// operations. Its exact contract is the ordering and evidence — validate
/// and capture targets, publish the clock first, publish per-CPU requests
/// second, refresh the local target and only then accept remote deliveries.
/// Completion is never reported before every
/// captured target mailbox has acknowledged the same ticket.
///
/// `beginAfterPublication`, `beginIrreversibleAfterPublication`,
/// `retryDelivery`, `abandon` and `completion` are coordinator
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
  // Bit zero: refresh in flight. The odd value itself is its ticket. In the
  // repairable form this word is published only after every mailbox request
  // and accepted delivery is visible; in the irreversible form it is published
  // after every mailbox request and before delivery attempts so a refused
  // delivery remains retrievable exact evidence. Either way a poller must
  // never see an empty active generation.
  private let state = Atomic<UInt64>(0)
  // Same ticket space, used only to serialize preparation. A refused or
  // failed repairable start skips a ticket rather than exposing it as active
  // evidence; an irreversible start keeps its ticket active when only delivery
  // was refused.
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

  private enum AdmittedTargetCapture: Equatable {
    case captured(Int)
    case admissionMailboxMismatch
    case initiatingCPUUnproven
    case initiatingCPUUnavailable
  }

  /// Capture every admitted CPU currently participating in machine clock
  /// refresh directly into the rendezvous's pinned generation scratch. The
  /// admission table is the ownership evidence; callers never supply a
  /// parallel list that could disagree with it. Equality of the two fixed
  /// CPU-index spaces is required rather than sampling only currently admitted
  /// indexes: otherwise a CPU admitted later would have no mailbox and the
  /// capture contract would depend on mutation order. Withheld CPUs retain
  /// epoch proof but are not captured, because they cannot execute lane repair
  /// while offline; withholding never rewrites a generation that was already
  /// captured.
  // Invariant: as the rendezvous initializer. `admission` is externally
  // serialized with this coordinator exactly as the machine clock transition
  // lock already serializes CPU-online admission and clock publication.
  @_semantics("tarwin.context.any")
  @unsafe private func captureAdmittedTargets(
    from admission: borrowing DeepMachineClockAdmission, initiatingCpu: Int
  ) -> AdmittedTargetCapture {
    let cpuCount = unsafe cpus.count
    guard admission.capacity == cpuCount else { return .admissionMailboxMismatch }
    guard admission.proof(forCPU: initiatingCpu) != nil else { return .initiatingCPUUnproven }
    guard admission.refreshParticipation(forCPU: initiatingCpu) == .participating
    else { return .initiatingCPUUnavailable }
    let selection = unsafe admission.refreshParticipantCPUs(into: targetScratch)
    let count = selection.written
    // Equal capacities make truncation impossible: every CPU identity in the
    // admission table is a valid index in the scratch-sized mailbox table.
    // Verify the initiating proof is represented rather than trusting the
    // two independent reads never to disagree under incorrect serialization.
    for position in 0..<count where unsafe targetScratch[position] == initiatingCpu {
      return .captured(count)
    }
    return .initiatingCPUUnavailable
  }

  /// Start a repairable machine clock transition against exactly the admitted
  /// CPUs currently participating in the current counter epoch. This is the
  /// preferred clock-refresh composition: unproven and refused CPUs can never
  /// be placed in the target list by mistake, withheld offline CPUs are not
  /// asked to perform repairs they cannot execute, and every participating
  /// CPU is captured before publication in the ordinary rendezvous order. The
  /// publication, local refresh and kick closures have the same contracts as
  /// `beginAfterPublication`.
  ///
  /// The admission table and mailbox table must cover the same dense CPU
  /// index space. CPU-online serialization must be the same serialization
  /// that excludes concurrent coordinator operations, so the table cannot
  /// change between capture and publication. Cost is proportional to the
  /// machine's CPU-index space for evidence collection plus the admitted
  /// target count for delivery; it never scans unrelated timer or lane state.
  @_semantics("tarwin.context.any")
  @unsafe public borrowing func beginClockEpochRefreshAfterPublication(
    admission: borrowing DeepMachineClockAdmission,
    initiatingCpu: Int,
    publish: () -> Bool,
    refreshLocal: (UInt64) -> Bool,
    kick: (Int, UInt64) -> Bool
  ) -> DeepClockEpochRefreshStart {
    let cpuCount = unsafe cpus.count
    guard admission.capacity == cpuCount else { return .admissionMailboxMismatch }
    guard admission.proof(forCPU: initiatingCpu) != nil else { return .initiatingCPUUnproven }
    guard admission.refreshParticipation(forCPU: initiatingCpu) == .participating
    else { return .initiatingCPUUnavailable }
    let ticket: UInt64
    switch reserveTicket() {
    case .reserved(let reserved): ticket = reserved
    case .busy: return .started(.busy)
    case .exhausted: return .started(.failed)
    }

    let count: Int
    switch unsafe captureAdmittedTargets(from: admission, initiatingCpu: initiatingCpu) {
    case .captured(let captured): count = captured
    case .admissionMailboxMismatch:
      abandonUnpublished(ticket)
      return .admissionMailboxMismatch
    case .initiatingCPUUnproven:
      abandonUnpublished(ticket)
      return .initiatingCPUUnproven
    case .initiatingCPUUnavailable:
      abandonUnpublished(ticket)
      return .initiatingCPUUnavailable
    }
    return .started(unsafe continueAfterPublication(
      ticket: ticket, targetCount: count, initiatingCpu: initiatingCpu,
      publish: publish, refreshLocal: refreshLocal, kick: kick))
  }

  /// Start an irreversible machine clock transition against exactly the
  /// admitted CPUs currently participating in the current counter epoch.
  /// Target ownership and consistency rules are those of
  /// `beginClockEpochRefreshAfterPublication`; publication and delivery
  /// ordering are those of `beginIrreversibleAfterPublication`.
  @_semantics("tarwin.context.any")
  @unsafe public borrowing func beginIrreversibleClockEpochRefreshAfterPublication(
    admission: borrowing DeepMachineClockAdmission,
    initiatingCpu: Int,
    publish: () -> Bool,
    refreshLocal: (UInt64) -> Void,
    kick: (Int, UInt64) -> Bool
  ) -> DeepClockEpochIrreversibleRefreshStart {
    let cpuCount = unsafe cpus.count
    guard admission.capacity == cpuCount else { return .admissionMailboxMismatch }
    guard admission.proof(forCPU: initiatingCpu) != nil else { return .initiatingCPUUnproven }
    guard admission.refreshParticipation(forCPU: initiatingCpu) == .participating
    else { return .initiatingCPUUnavailable }
    let ticket: UInt64
    switch reserveTicket() {
    case .reserved(let reserved): ticket = reserved
    case .busy: return .started(.busy)
    case .exhausted: return .started(.exhausted)
    }

    let count: Int
    switch unsafe captureAdmittedTargets(from: admission, initiatingCpu: initiatingCpu) {
    case .captured(let captured): count = captured
    case .admissionMailboxMismatch:
      abandonUnpublished(ticket)
      return .admissionMailboxMismatch
    case .initiatingCPUUnproven:
      abandonUnpublished(ticket)
      return .initiatingCPUUnproven
    case .initiatingCPUUnavailable:
      abandonUnpublished(ticket)
      return .initiatingCPUUnavailable
    }
    return .started(unsafe continueIrreversibleAfterPublication(
      ticket: ticket, targetCount: count, initiatingCpu: initiatingCpu,
      publish: publish, refreshLocal: refreshLocal, kick: kick))
  }

  /// Complete one repairable transition after its ticket has been reserved
  /// and `targetScratch` already contains exactly this generation's targets.
  /// Splitting the body here is what lets admission-owned capture write the
  /// scratch only after reservation: a busy rendezvous must never have the
  /// target list of its active generation overwritten by a newer attempt.
  @_semantics("tarwin.context.any")
  @unsafe private func continueAfterPublication(
    ticket: UInt64, targetCount: Int, initiatingCpu: Int,
    publish: () -> Bool,
    refreshLocal: (UInt64) -> Bool,
    kick: (Int, UInt64) -> Bool
  ) -> DeepClockRefreshStart {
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
    return unsafe continueAfterPublication(
      ticket: ticket, targetCount: targetCount, initiatingCpu: initiatingCpu,
      publish: publish, refreshLocal: refreshLocal, kick: kick)
  }

  /// Complete one irreversible transition after ticket reservation and exact
  /// target capture. The generation is activated before delivery attempts so
  /// a refused kick remains retrievable evidence for the same publication.
  @_semantics("tarwin.context.any")
  @unsafe private func continueIrreversibleAfterPublication(
    ticket: UInt64, targetCount: Int, initiatingCpu: Int,
    publish: () -> Bool,
    refreshLocal: (UInt64) -> Void,
    kick: (Int, UInt64) -> Bool
  ) -> DeepClockRefreshIrreversibleStart {
    guard publish() else {
      abandonUnpublished(ticket)
      return .rejected
    }

    var initiatingTarget = false
    for position in 0..<targetCount {
      let cpu = unsafe targetScratch[position]
      unsafe cpus[cpu].request(ticket)
      if cpu == initiatingCpu { initiatingTarget = true }
    }

    if targetCount == 0 {
      abandonUnpublished(ticket)
      return .complete(ticket)
    }

    if initiatingTarget {
      refreshLocal(ticket)
      // The mailbox was already published, so this acknowledgment cannot be
      // mistaken for a stray or future one.
      _ = unsafe cpus[initiatingCpu].acknowledge(ticket)
    }

    // The generation is now well-defined and visible even if no delivery can
    // yet be arranged. Every mailbox request above is part of its evidence.
    publishActive(ticket: ticket, targetCount: targetCount)
    for position in 0..<targetCount {
      let cpu = unsafe targetScratch[position]
      guard cpu != initiatingCpu else { continue }
      let requested = unsafe cpus[cpu].requestedTicket()
      let completed = unsafe cpus[cpu].completedTicket()
      guard requested == ticket, completed < ticket else { continue }
      guard kick(cpu, ticket) else {
        return .deliveryRefused(ticket: ticket, cpu: cpu)
      }
    }

    switch completion() {
    case .complete: return .complete(ticket)
    case .pending: return .pending(ticket)
    case .idle: return .exhausted
    }
  }

  /// Publish one irreversible clock transition and keep its rendezvous
  /// active even when initial delivery cannot be arranged. This form exists
  /// for transitions such as system-suspend publication: once accepted, there
  /// is no second publication of the same transition with which a skipped
  /// retry could be correlated, so treating delivery refusal as generation
  /// failure would strand the machine with unproven comparator state forever.
  ///
  /// The ordering is otherwise the rendezvous ordering: capture targets,
  /// publish first, publish every mailbox request second, perform the
  /// initiating CPU's infallible local transition half, activate the generation
  /// and only then accept remote delivery. Because activation precedes the
  /// delivery loop, a refusal is explicit pending evidence rather than a
  /// half-visible or skipped generation. `refreshLocal` is infallible at this
  /// boundary: a caller whose local half can fail must use the repairable
  /// awake-transition form and its explicit failure semantics instead.
  @_semantics("tarwin.context.any")
  @unsafe public borrowing func beginIrreversibleAfterPublication(
    initiatingCpu: Int,
    targets: UnsafeBufferPointer<Int>,
    publish: () -> Bool,
    refreshLocal: (UInt64) -> Void,
    kick: (Int, UInt64) -> Bool
  ) -> DeepClockRefreshIrreversibleStart {
    let cpuCount = unsafe cpus.count
    guard initiatingCpu >= 0, initiatingCpu < cpuCount,
      unsafe explicitTargetsValid(targets)
    else { return .invalid }
    let ticket: UInt64
    switch reserveTicket() {
    case .reserved(let reserved): ticket = reserved
    case .busy: return .busy
    case .exhausted: return .exhausted
    }

    let targetCount = unsafe copyExplicitTargets(targets)
    return unsafe continueIrreversibleAfterPublication(
      ticket: ticket, targetCount: targetCount, initiatingCpu: initiatingCpu,
      publish: publish, refreshLocal: refreshLocal, kick: kick)
  }

  /// Arrange delivery again for exactly the incomplete targets of the active
  /// generation. Re-delivery is safe because target service is idempotent for
  /// one ticket: it samples the mailbox, performs that ticket's CPU-local
  /// transition half and acknowledges only the newest exact request. The scan
  /// is the captured target list, never unrelated CPUs.
  @_semantics("tarwin.context.any")
  public borrowing func retryDelivery(
    kick: (Int, UInt64) -> Bool
  ) -> DeepClockRefreshDelivery {
    let ticket = state.load(ordering: .sequentiallyConsistent)
    guard ticket & 1 == 1 else { return .idle }
    let count = publishedTargetCount.load(ordering: .acquiring)
    for position in 0..<count {
      let cpu = unsafe targetScratch[position]
      let requested = unsafe cpus[cpu].requestedTicket()
      let completed = unsafe cpus[cpu].completedTicket()
      guard requested == ticket, completed < ticket else { continue }
      guard kick(cpu, ticket) else {
        return .deliveryRefused(ticket: ticket, cpu: cpu)
      }
    }
    switch completion() {
    case .idle: return .idle
    case .pending(let pending): return .pending(pending)
    case .complete(let complete): return .complete(complete)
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
