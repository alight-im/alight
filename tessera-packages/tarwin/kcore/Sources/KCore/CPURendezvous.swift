/// Machine-independent exact-generation CPU rendezvous.
///
/// Several platform operations have the same shape: after a machine-visible
/// publication, a captured set of CPUs must each perform CPU-local repair and
/// acknowledge exactly that generation before the transition may be treated
/// as machine-wide. Clock correction, suspend resume, diagnostic capture and
/// machine-state reconfiguration differ in the payload and delivery mechanism,
/// but not in this ordering or evidence algebra. kcore owns that algebra in
/// fixed storage; the composition owns what is published, what the target CPU
/// repairs, how delivery is signalled and how long it chooses to wait.
///
/// The rendezvous is not a sleeping barrier. It never waits for completion,
/// blocks a thread, allocates, masks interrupts or writes another CPU's
/// machine state. A target observes its mailbox in interrupt or ordinary
/// context, performs the complete local half and only then acknowledges.
/// Completion is exact per-mailbox evidence, never the fact that delivery was
/// accepted.
@safe
public struct KernelCPURendezvousMailbox: ~Copyable, Sendable {
  private let requested = KernelAtomicUInt64(0)
  private let completed = KernelAtomicUInt64(0)

  @_semantics("tarwin.context.any")
  public init() {}

  /// Publish `value` when it is newer than the current word. Tickets are a
  /// monotone space, so a maximum update cannot move mailbox evidence back
  /// across cancellation or a repair generation.
  // Invariant: the atomic word is initialized storage embedded in this
  // pinned mailbox; the compare-exchange loop writes no other memory.
  @_semantics("tarwin.context.any")
  private static func publishMaximum(
    _ atomic: borrowing KernelAtomicUInt64, _ value: UInt64
  ) {
    while true {
      let old = atomic.loadAcquire()
      if old >= value { return }
      if atomic.compareExchangeSeqCst(expected: old, desired: value).exchanged {
        return
      }
    }
  }

  // Invariant: the mailbox is initialized pinned storage and `requested` is
  // its own atomic word.
  @_semantics("tarwin.context.any")
  borrowing func request(_ ticket: UInt64) {
    Self.publishMaximum(requested, ticket)
  }

  /// Withdraw exactly `ticket`'s outstanding request. The replacement is the
  /// following even value, which is never a servable generation ticket. A
  /// newer request already published by a retry is never moved backwards.
  // Invariant: only exact-current cancellation owns this transition; every
  // write remains inside the mailbox's atomic requested word.
  @_semantics("tarwin.context.any")
  borrowing func cancelRequest(_ ticket: UInt64) {
    while true {
      let current = requested.loadSeqCst()
      guard current == ticket else { return }
      if requested.compareExchangeSeqCst(
        expected: ticket, desired: ticket + 1
      ).exchanged {
        return
      }
    }
  }

  /// Newest request in this mailbox, including a cancellation sentinel.
  @_semantics("tarwin.context.any")
  public borrowing func requestedTicket() -> UInt64 {
    requested.loadAcquire()
  }

  /// Newest completed rendezvous ticket in this mailbox.
  @_semantics("tarwin.context.any")
  public borrowing func completedTicket() -> UInt64 {
    completed.loadAcquire()
  }

  /// Record that this CPU completed `ticket`. Exact equality prevents a
  /// target that sampled an abandoned generation from turning that stale
  /// service into evidence for a repair generation. The second request sample
  /// is the acknowledgment's linearization with cancellation or supersession:
  /// the stale completion word is harmless, but it is never reported as
  /// accepted evidence.
  // Invariant: both words are initialized atomic storage of this mailbox;
  // completion is published before the validation sample whose result the
  // caller receives.
  @_semantics("tarwin.context.any")
  @discardableResult
  public borrowing func acknowledge(_ ticket: UInt64) -> Bool {
    guard ticket & 1 == 1, ticket == requested.loadAcquire() else { return false }
    Self.publishMaximum(completed, ticket)
    return ticket == requested.loadSeqCst()
  }
}

/// A stable reference to one per-CPU rendezvous mailbox. The referenced state
/// is normally a per-CPU variable or another pinned allocation whose lifetime
/// covers the rendezvous. Unchecked sendability is that raw per-CPU lifetime
/// boundary; the mailbox contents themselves are atomic.
@safe
public struct KernelCPURendezvousMailboxReference: @unchecked Sendable {
  public let mailbox: UnsafePointer<KernelCPURendezvousMailbox>

  // Invariant: the caller of this `@unsafe` initializer vouches that
  // `mailbox` is initialized, pinned and live for every rendezvous that
  // carries this reference.
  @_semantics("tarwin.context.any")
  @unsafe public init(_ mailbox: UnsafePointer<KernelCPURendezvousMailbox>) {
    unsafe self.mailbox = mailbox
  }

  // Invariant: the initializer contract keeps the referenced mailbox live;
  // access is confined to its atomic methods.
  @_semantics("tarwin.context.any")
  borrowing func request(_ ticket: UInt64) {
    unsafe mailbox.pointee.request(ticket)
  }

  // Invariant: as `request`.
  @_semantics("tarwin.context.any")
  borrowing func requestedTicket() -> UInt64 {
    unsafe mailbox.pointee.requestedTicket()
  }

  // Invariant: as `request`.
  @_semantics("tarwin.context.any")
  borrowing func completedTicket() -> UInt64 {
    unsafe mailbox.pointee.completedTicket()
  }

  // Invariant: as `request`.
  @_semantics("tarwin.context.any")
  borrowing func cancelRequest(_ ticket: UInt64) {
    unsafe mailbox.pointee.cancelRequest(ticket)
  }

  // Invariant: as `request`.
  @_semantics("tarwin.context.any")
  borrowing func acknowledge(_ ticket: UInt64) -> Bool {
    unsafe mailbox.pointee.acknowledge(ticket)
  }
}

/// Start of a repairable rendezvous. Repairable means a failed local half or
/// refused initial delivery retires the unpublished generation so the machine
/// owner can repair the cause and publish a repair transition. The already
/// performed machine publication is not rewound; `failed` is explicit
/// uncertainty, never completion evidence.
public enum KernelCPURendezvousStart: Equatable, Sendable {
  /// Every captured target has already acknowledged `ticket`.
  case complete(UInt64)
  /// The generation is active and at least one acknowledgment is owed.
  case pending(UInt64)
  /// Another generation has not completed or been abandoned.
  case busy
  /// The initiating CPU or explicit target list is outside the machine.
  case malformed
  /// The machine publication itself was refused. No mailbox was requested.
  case publicationRejected
  /// The publication succeeded but the local half or initial delivery was
  /// refused before the generation became active.
  case failed
}

/// Start of a rendezvous whose publication cannot usefully be republished as
/// the same transition. A refused delivery therefore leaves the exact
/// generation active so `retryDelivery` can arrange service later.
public enum KernelCPURendezvousIrreversibleStart: Equatable, Sendable {
  /// Every captured target has already acknowledged `ticket`.
  case complete(UInt64)
  /// The generation is active and at least one acknowledgment is owed.
  case pending(UInt64)
  /// The generation is active, but arranging delivery to `cpu` was refused.
  case deliveryRefused(ticket: UInt64, cpu: UInt32)
  /// Another generation has not completed or been abandoned.
  case busy
  /// The initiating CPU or explicit target list is outside the machine.
  case malformed
  /// The machine publication itself was refused. No mailbox was requested.
  case publicationRejected
  /// The finite ticket space is exhausted before a generation exists.
  case exhausted
}

/// Result of arranging delivery for incomplete targets of an active
/// generation. Delivery acceptance is never completion evidence.
public enum KernelCPURendezvousDelivery: Equatable, Sendable {
  case idle
  case complete(UInt64)
  case pending(UInt64)
  case deliveryRefused(ticket: UInt64, cpu: UInt32)
}

public enum KernelCPURendezvousCompletion: Equatable, Sendable {
  case idle
  case pending(UInt64)
  case complete(UInt64)
}

/// Result of servicing the newest outstanding request in one target CPU's
/// mailbox. `superseded` means the CPU-local half ran but cancellation or a
/// newer generation withdrew exact acknowledgment permission before the
/// acknowledgment published; the service is not completion evidence even
/// though its CPU-local repair was harmless.
public enum KernelCPURendezvousService: Equatable, Sendable {
  case none
  case invalid
  case localRefused(ticket: UInt64)
  case acknowledged(ticket: UInt64)
  case superseded(ticket: UInt64)
}

/// Bounded diagnostic progress for one active generation. Counts are captured
/// target entries rather than unique CPUs because duplicate explicit entries
/// were delivered separately. The scan never completes, cancels or otherwise
/// changes the generation.
public struct KernelCPURendezvousProgress: Equatable, Sendable {
  public let ticket: UInt64
  public let targetCount: Int
  public let acknowledgedTargets: Int
  public let incompleteTargets: Int

  @_semantics("tarwin.context.any")
  public init(
    ticket: UInt64,
    targetCount: Int,
    acknowledgedTargets: Int,
    incompleteTargets: Int
  ) {
    self.ticket = ticket
    self.targetCount = targetCount
    self.acknowledgedTargets = acknowledgedTargets
    self.incompleteTargets = incompleteTargets
  }
}

/// Outcome of explicitly abandoning a published active generation. The
/// pre-withdrawal snapshot is exact: `complete` means every captured target
/// had already acknowledged, while `abandoned` counts the captured entries
/// that had not. Duplicate target entries are counted separately exactly as
/// they are delivered.
public enum KernelCPURendezvousAbandonment: Equatable, Sendable {
  case idle
  case complete(UInt64)
  case abandoned(ticket: UInt64, unacknowledged: Int)
}

/// Fixed-storage machine rendezvous over explicit CPU targets.
///
/// Formation takes a dense table of unique mailbox references, normally one
/// per logical CPU, and caller-pinned scratch able to hold one target index
/// for every CPU. Coordinator operations (`beginAfterPublication`,
/// `beginIrreversibleAfterPublication`, `retryDelivery`, `progress`, `abandon`
/// and `completion`) are externally serialized by the composition's
/// machine-state transition lock. Target-side `requested`, `serve` and
/// `acknowledge` operations run concurrently and touch only atomic mailbox
/// state. The rendezvous therefore needs no spin lock of its own and has no
/// interrupt-versus-thread deadlock shape. The mailbox is evidence rather
/// than a service-in-progress mutex: the composition owes non-reentrant
/// delivery on one CPU, or a CPU-local half that is explicitly safe under the
/// concurrency its delivery path permits.
///
/// The explicit target list is validated and copied into generation scratch
/// before publication and need not outlive the begin call. Starting, polling,
/// retry, progress and abandonment cost the captured target count, never
/// unrelated CPUs or machine history. The list may contain a CPU more than
/// once: duplicates cost redundant delivery attempts, but they cannot
/// impersonate another CPU because completion still reads the mailbox named by
/// each captured entry.
@safe
public struct KernelCPURendezvous: ~Copyable, @unchecked Sendable {
  /// Maximum logical CPUs in the fixed machine CPU-index space. This is the
  /// section 32 machine bound also used by kcore's other CPU-control planes.
  public static let maximumCPUCount = 4096

  // Bit zero: generation in flight. The odd value itself is its ticket. In
  // the repairable form this word is published only after every mailbox
  // request and accepted delivery is visible; in the irreversible form it is
  // published after every mailbox request and before delivery attempts so a
  // refused delivery remains retrievable exact evidence. Either way a poller
  // never sees an empty active generation.
  private let state = KernelAtomicUInt64(0)
  // Same ticket space, used only to serialize preparation. A refused or
  // failed repairable start skips a ticket rather than exposing it as active
  // evidence; an irreversible start keeps its ticket active when only
  // delivery was refused.
  private let reservation = KernelAtomicUInt64(0)
  private let publishedTargetCount = KernelAtomicUInt64(0)
  private let mailboxes: UnsafeBufferPointer<KernelCPURendezvousMailboxReference>
  private let targetScratch: UnsafeMutableBufferPointer<UInt32>

  // Invariant: the caller of this `@unsafe` initializer vouches that both
  // tables are initialized, pinned and live for the whole rendezvous; the
  // rendezvous only reads the mailbox table and writes target indexes below
  // the count of a generation it owns.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    mailboxes: UnsafeBufferPointer<KernelCPURendezvousMailboxReference>,
    targetScratch: UnsafeMutableBufferPointer<UInt32>
  ) {
    let cpuCount = mailboxes.count
    guard cpuCount > 0, cpuCount <= Self.maximumCPUCount,
      targetScratch.count >= cpuCount
    else { return nil }
    // Duplicate mailboxes would let one CPU's acknowledgment stand for two
    // different targets. The dense table is fixed at boot, so this exact
    // quadratic validation runs once and allocates nothing.
    for first in mailboxes.indices {
      let firstReference = unsafe mailboxes[first]
      for second in (first + 1)..<cpuCount {
        let secondReference = unsafe mailboxes[second]
        if firstReference.mailbox == secondReference.mailbox { return nil }
      }
    }
    unsafe self.mailboxes = mailboxes
    unsafe self.targetScratch = targetScratch
  }

  /// Number of logical CPU indexes in the dense mailbox table.
  // Invariant: reads only the buffer count, never memory behind it.
  @_semantics("tarwin.context.any")
  public borrowing func cpuCount() -> Int {
    unsafe mailboxes.count
  }

  private enum TicketReservation {
    case reserved(UInt64)
    case busy
    case exhausted
  }

  // Invariant: the reservation word is initialized atomic state of this
  // pinned rendezvous; the compare-exchange is the only transition.
  @_semantics("tarwin.context.any")
  private func reserveTicket() -> TicketReservation {
    while true {
      let before = reservation.loadSeqCst()
      if before & 1 != 0 { return .busy }
      // The release transition adds one more; reserve enough headroom that
      // the odd ticket can always become the following even idle state.
      guard before <= UInt64.max - 3 else { return .exhausted }
      let ticket = before + 1
      if reservation.compareExchangeSeqCst(
        expected: before, desired: ticket
      ).exchanged {
        return .reserved(ticket)
      }
    }
  }

  // Invariant: only the generation owner or the single completion transition
  // releases, and exactly one of those paths exists for a reserved ticket.
  @_semantics("tarwin.context.any")
  private func releaseReservation(_ ticket: UInt64) {
    reservation.storeRelease(ticket + 1)
  }

  // Invariant: `state` is initialized atomic state of this pinned rendezvous;
  // completion has exactly one terminal compare-exchange transition.
  @_semantics("tarwin.context.any")
  @discardableResult
  private func finishActive(_ ticket: UInt64) -> Bool {
    guard state.compareExchangeSeqCst(
      expected: ticket, desired: ticket + 1
    ).exchanged else { return false }
    releaseReservation(ticket)
    return true
  }

  // Invariant: the ticket was never published in `state`; scratch entries are
  // still stable because the reservation has not been released. Cancellation
  // touches only exact-ticket atomic mailbox words in pinned storage.
  @_semantics("tarwin.context.any")
  private func abandonUnpublished(_ ticket: UInt64, targetCount: Int) {
    for position in 0..<targetCount {
      let cpu = unsafe targetScratch[position]
      mailbox(for: cpu).cancelRequest(ticket)
    }
    releaseReservation(ticket)
  }

  // Invariant: coordinator serialization owns the scratch entries; release
  // publication admits pollers only after those writes are ordered.
  @_semantics("tarwin.context.any")
  private func publishActive(ticket: UInt64, targetCount: Int) {
    publishedTargetCount.storeRelease(UInt64(targetCount))
    state.storeRelease(ticket)
  }

  // Invariant: `targets` addresses initialized UInt32 elements for its whole
  // count. Every subscript is below that count, checked here.
  @_semantics("tarwin.context.any")
  @unsafe private func explicitTargetsValid(
    _ targets: UnsafeBufferPointer<UInt32>
  ) -> Bool {
    let cpuCount = unsafe mailboxes.count
    guard targets.count <= cpuCount else { return false }
    guard let base = targets.baseAddress else { return targets.isEmpty }
    for position in 0..<targets.count {
      let cpu = unsafe base[position]
      guard cpu < UInt32(cpuCount) else { return false }
    }
    return true
  }

  // Invariant: as `explicitTargetsValid`; `targetScratch` has at least
  // `mailboxes.count` initialized slots and `targets.count <= mailboxes.count`.
  @_semantics("tarwin.context.any")
  @unsafe private func copyExplicitTargets(
    _ targets: UnsafeBufferPointer<UInt32>
  ) -> Int {
    guard let base = targets.baseAddress else { return 0 }
    var count = 0
    for position in 0..<targets.count {
      unsafe targetScratch[count] = unsafe base[position]
      count += 1
    }
    return count
  }

  // Invariant: every target in scratch was validated below the dense mailbox
  // count before copying, so the mailbox subscript remains in bounds.
  @_semantics("tarwin.context.any")
  private borrowing func mailbox(for cpu: UInt32) -> KernelCPURendezvousMailboxReference {
    unsafe mailboxes[Int(cpu)]
  }

  /// Publish one repairable machine transition and rendezvous the captured
  /// target CPUs behind it. Closure contracts:
  /// - `publish` performs the machine-state publication and returns whether
  ///   it was accepted. It runs before every mailbox request, so no CPU can
  ///   receive work for a publication that does not exist.
  /// - `performLocal` performs the complete local half for the initiating CPU
  ///   when that CPU is a target. It runs after publication and before remote
  ///   delivery acceptance.
  /// - `deliver` arranges for the target CPU to perform its local half and
  ///   acknowledge the ticket; true means delivery was accepted, not that the
  ///   target has completed.
  ///
  /// If publication succeeds but local work or initial delivery is refused,
  /// the generation never becomes active and the ticket is skipped. Before the
  /// reservation is released, every captured mailbox's exact request is
  /// withdrawn with the following even value. A target already inside the
  /// local half can still finish that CPU-local transition half, but its
  /// stale acknowledgment is never permission or completion evidence
  /// for this or a later generation.
  @_semantics("tarwin.context.any")
  @unsafe public borrowing func beginAfterPublication(
    initiatingCpu: UInt32,
    targets: UnsafeBufferPointer<UInt32>,
    publish: () -> Bool,
    performLocal: (UInt64) -> Bool,
    deliver: (UInt32, UInt64) -> Bool
  ) -> KernelCPURendezvousStart {
    let cpuCount = unsafe mailboxes.count
    guard initiatingCpu < UInt32(cpuCount), unsafe explicitTargetsValid(targets)
    else { return .malformed }
    let ticket: UInt64
    switch reserveTicket() {
    case .reserved(let reserved): ticket = reserved
    case .busy: return .busy
    case .exhausted: return .failed
    }
    let targetCount = unsafe copyExplicitTargets(targets)
    return unsafe continueAfterPublication(
      ticket: ticket, targetCount: targetCount, initiatingCpu: initiatingCpu,
      publish: publish, performLocal: performLocal, deliver: deliver)
  }

  // Invariant: the caller holds the ticket reservation and coordinator
  // serialization; scratch contains exactly this generation's validated
  // targets, so every mailbox index is in bounds.
  @_semantics("tarwin.context.any")
  @unsafe private func continueAfterPublication(
    ticket: UInt64,
    targetCount: Int,
    initiatingCpu: UInt32,
    publish: () -> Bool,
    performLocal: (UInt64) -> Bool,
    deliver: (UInt32, UInt64) -> Bool
  ) -> KernelCPURendezvousStart {
    guard publish() else {
      abandonUnpublished(ticket, targetCount: targetCount)
      return .publicationRejected
    }

    var initiatingTarget = false
    var remoteTargets = 0
    for position in 0..<targetCount {
      let cpu = unsafe targetScratch[position]
      mailbox(for: cpu).request(ticket)
      if cpu == initiatingCpu {
        initiatingTarget = true
      } else {
        remoteTargets += 1
      }
    }

    if targetCount == 0 {
      abandonUnpublished(ticket, targetCount: targetCount)
      return .complete(ticket)
    }

    if initiatingTarget {
      guard performLocal(ticket) else {
        abandonUnpublished(ticket, targetCount: targetCount)
        return .failed
      }
      // The mailbox was already requested, so this acknowledgment cannot be
      // mistaken for a stray or future one.
      _ = mailbox(for: initiatingCpu).acknowledge(ticket)
    }

    if remoteTargets != 0 {
      for position in 0..<targetCount {
        let cpu = unsafe targetScratch[position]
        guard cpu != initiatingCpu else { continue }
        guard deliver(cpu, ticket) else {
          abandonUnpublished(ticket, targetCount: targetCount)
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

  /// Publish one irreversible machine transition and keep its rendezvous
  /// active even when initial delivery cannot be arranged. This form exists
  /// for transitions whose publication cannot be rewound or usefully repeated
  /// as the same generation, such as one suspend/resume epoch. Ordering is
  /// otherwise the rendezvous ordering: capture targets, publish first,
  /// publish every mailbox request second, perform the initiating CPU's
  /// infallible local half, activate the generation and only then accept
  /// remote delivery. Because activation precedes the delivery loop, refusal
  /// is explicit pending evidence rather than a half-visible or skipped
  /// generation.
  ///
  /// `performLocal` is infallible at this boundary. A caller whose local half
  /// can fail must use the repairable form and its explicit failure semantics.
  @_semantics("tarwin.context.any")
  @unsafe public borrowing func beginIrreversibleAfterPublication(
    initiatingCpu: UInt32,
    targets: UnsafeBufferPointer<UInt32>,
    publish: () -> Bool,
    performLocal: (UInt64) -> Void,
    deliver: (UInt32, UInt64) -> Bool
  ) -> KernelCPURendezvousIrreversibleStart {
    let cpuCount = unsafe mailboxes.count
    guard initiatingCpu < UInt32(cpuCount), unsafe explicitTargetsValid(targets)
    else { return .malformed }
    let ticket: UInt64
    switch reserveTicket() {
    case .reserved(let reserved): ticket = reserved
    case .busy: return .busy
    case .exhausted: return .exhausted
    }
    let targetCount = unsafe copyExplicitTargets(targets)
    return unsafe continueIrreversibleAfterPublication(
      ticket: ticket, targetCount: targetCount, initiatingCpu: initiatingCpu,
      publish: publish, performLocal: performLocal, deliver: deliver)
  }

  // Invariant: as `continueAfterPublication`; activation occurs before
  // delivery attempts so every request already belongs to retrievable exact
  // generation evidence.
  @_semantics("tarwin.context.any")
  @unsafe private func continueIrreversibleAfterPublication(
    ticket: UInt64,
    targetCount: Int,
    initiatingCpu: UInt32,
    publish: () -> Bool,
    performLocal: (UInt64) -> Void,
    deliver: (UInt32, UInt64) -> Bool
  ) -> KernelCPURendezvousIrreversibleStart {
    guard publish() else {
      abandonUnpublished(ticket, targetCount: targetCount)
      return .publicationRejected
    }

    var initiatingTarget = false
    for position in 0..<targetCount {
      let cpu = unsafe targetScratch[position]
      mailbox(for: cpu).request(ticket)
      if cpu == initiatingCpu { initiatingTarget = true }
    }

    if targetCount == 0 {
      abandonUnpublished(ticket, targetCount: targetCount)
      return .complete(ticket)
    }

    if initiatingTarget {
      performLocal(ticket)
      _ = mailbox(for: initiatingCpu).acknowledge(ticket)
    }

    publishActive(ticket: ticket, targetCount: targetCount)
    for position in 0..<targetCount {
      let cpu = unsafe targetScratch[position]
      guard cpu != initiatingCpu else { continue }
      let requested = mailbox(for: cpu).requestedTicket()
      let completed = mailbox(for: cpu).completedTicket()
      guard requested == ticket, completed < ticket else { continue }
      guard deliver(cpu, ticket) else {
        return .deliveryRefused(ticket: ticket, cpu: cpu)
      }
    }

    switch completion() {
    case .complete: return .complete(ticket)
    case .pending: return .pending(ticket)
    case .idle: return .exhausted
    }
  }

  /// Arrange delivery again for exactly the incomplete targets of the active
  /// generation. Re-delivery is safe because target service is idempotent for
  /// one ticket: it samples the mailbox, performs that ticket's CPU-local
  /// half and acknowledges only the newest exact request. The scan is the
  /// captured target list, never unrelated CPUs.
  // Invariant: active scratch membership belongs to the serialized active
  // generation; captured indexes were validated before copying.
  @_semantics("tarwin.context.any")
  public borrowing func retryDelivery(
    deliver: (UInt32, UInt64) -> Bool
  ) -> KernelCPURendezvousDelivery {
    let ticket = state.loadSeqCst()
    guard ticket & 1 == 1 else { return .idle }
    let count = Int(publishedTargetCount.loadAcquire())
    for position in 0..<count {
      let cpu = unsafe targetScratch[position]
      let requested = mailbox(for: cpu).requestedTicket()
      let completed = mailbox(for: cpu).completedTicket()
      guard requested == ticket, completed < ticket else { continue }
      guard deliver(cpu, ticket) else {
        return .deliveryRefused(ticket: ticket, cpu: cpu)
      }
    }
    switch completion() {
    case .idle: return .idle
    case .pending(let pending): return .pending(pending)
    case .complete(let complete): return .complete(complete)
    }
  }

  /// Outstanding rendezvous ticket for one target CPU, or nil when there is
  /// none or the newest request has already been acknowledged. A target
  /// interrupt or execution context calls this before performing its local
  /// half. Repeating stale delivery is harmless: the ticket either remains
  /// the same idempotent generation or has advanced beyond the completed one.
  // Invariant: `cpu` is bounds checked before the dense mailbox subscript.
  @_semantics("tarwin.context.any")
  public borrowing func requested(on cpu: UInt32) -> UInt64? {
    let cpuCount = unsafe mailboxes.count
    guard cpu < UInt32(cpuCount) else { return nil }
    let ticket = mailbox(for: cpu).requestedTicket()
    let completed = mailbox(for: cpu).completedTicket()
    guard ticket & 1 == 1, completed < ticket else { return nil }
    return ticket
  }

  /// Acknowledge `ticket` after the target CPU's complete local half. False
  /// is exact evidence that the ticket is not the CPU's newest request —
  /// malformed, stale or superseded by a repair generation.
  // Invariant: `cpu` is bounds checked before the dense mailbox subscript;
  // the mailbox performs the atomic publication.
  @_semantics("tarwin.context.any")
  @discardableResult
  public borrowing func acknowledge(on cpu: UInt32, ticket: UInt64) -> Bool {
    let cpuCount = unsafe mailboxes.count
    guard cpu < UInt32(cpuCount) else { return false }
    return mailbox(for: cpu).acknowledge(ticket)
  }

  /// Service the newest outstanding request in `cpu`'s mailbox. The closure
  /// performs the complete CPU-local half for the sampled ticket and must be
  /// idempotent for repeated delivery of that same ticket. Acknowledgment is
  /// attempted only after the closure returns true, so a target cannot turn
  /// accepted delivery or partial local work into completion evidence. If
  /// cancellation or a repair generation races the acknowledgment, the exact
  /// mailbox validation refuses it and the outcome is `superseded` rather
  /// than evidence for either generation.
  // Invariant: `cpu` is bounds checked before the dense mailbox subscript;
  // the mailbox performs all atomic publication after the local closure.
  @_semantics("tarwin.context.any")
  public borrowing func serve(
    on cpu: UInt32,
    perform: (UInt64) -> Bool
  ) -> KernelCPURendezvousService {
    let cpuCount = unsafe mailboxes.count
    guard cpu < UInt32(cpuCount) else { return .invalid }
    guard let ticket = requested(on: cpu) else { return .none }
    guard perform(ticket) else { return .localRefused(ticket: ticket) }
    if mailbox(for: cpu).acknowledge(ticket) {
      return .acknowledged(ticket: ticket)
    }
    return .superseded(ticket: ticket)
  }

  /// Abandon the active generation when machine ownership has decided that
  /// waiting for a captured target is no longer useful. This never rewinds
  /// the machine publication and never pretends the rendezvous completed. It
  /// first takes a completion snapshot: if every captured target had already
  /// acknowledged, the generation finishes normally. Otherwise active state
  /// is withdrawn and every outstanding exact mailbox request is cancelled
  /// while the reservation is still held, so a repair generation cannot
  /// interleave with half-withdrawn mailboxes. The returned count is the
  /// pre-withdrawal snapshot; acknowledgments that race later cannot turn the
  /// abandoned generation into completion evidence.
  // Invariant: active scratch membership belongs to the serialized active
  // generation; cancellation writes only exact ticket transitions in the
  // pinned per-CPU mailboxes.
  @_semantics("tarwin.context.any")
  public borrowing func abandon() -> KernelCPURendezvousAbandonment {
    let ticket = state.loadSeqCst()
    guard ticket & 1 == 1 else { return .idle }
    let count = Int(publishedTargetCount.loadAcquire())

    var unacknowledged = 0
    for position in 0..<count {
      let cpu = unsafe targetScratch[position]
      if mailbox(for: cpu).completedTicket() < ticket {
        unacknowledged += 1
      }
    }
    if unacknowledged == 0 {
      if finishActive(ticket) { return .complete(ticket) }
      return .idle
    }

    guard state.compareExchangeSeqCst(
      expected: ticket, desired: ticket + 1
    ).exchanged else { return .idle }
    for position in 0..<count {
      let cpu = unsafe targetScratch[position]
      mailbox(for: cpu).cancelRequest(ticket)
    }
    releaseReservation(ticket)
    return .abandoned(ticket: ticket, unacknowledged: unacknowledged)
  }

  /// Return exact diagnostic progress for the sampled active generation, or
  /// nil while no generation is active. The scan is a snapshot-shaped count of
  /// captured entries at their individual mailbox observations; it is evidence
  /// for operator diagnosis and deadline policy only. In particular it never
  /// performs the terminal completion transition, so callers that need the
  /// generation retired must still use `completion` or `abandon`.
  // Invariant: active scratch membership belongs to the serialized active
  // generation; captured indexes were validated before copying.
  @_semantics("tarwin.context.any")
  public borrowing func progress() -> KernelCPURendezvousProgress? {
    let ticket = state.loadSeqCst()
    guard ticket & 1 == 1 else { return nil }
    let count = Int(publishedTargetCount.loadAcquire())
    var acknowledged = 0
    var incomplete = 0
    for position in 0..<count {
      let cpu = unsafe targetScratch[position]
      let requested = mailbox(for: cpu).requestedTicket()
      let completed = mailbox(for: cpu).completedTicket()
      if requested == ticket && completed < ticket {
        incomplete += 1
      } else {
        acknowledged += 1
      }
    }
    return KernelCPURendezvousProgress(
      ticket: ticket, targetCount: count,
      acknowledgedTargets: acknowledged, incompleteTargets: incomplete)
  }

  /// Poll the active generation. Completion becomes true exactly once every
  /// captured target entry's mailbox has acknowledged the active ticket; the
  /// terminal transition then admits the next generation. The scan visits
  /// captured targets only.
  // Invariant: active scratch membership belongs to the serialized active
  // generation; captured indexes were validated before copying.
  @_semantics("tarwin.context.any")
  public borrowing func completion() -> KernelCPURendezvousCompletion {
    let ticket = state.loadSeqCst()
    guard ticket & 1 == 1 else { return .idle }
    let count = Int(publishedTargetCount.loadAcquire())
    var incomplete = false
    for position in 0..<count {
      let cpu = unsafe targetScratch[position]
      let requested = mailbox(for: cpu).requestedTicket()
      let completed = mailbox(for: cpu).completedTicket()
      if requested == ticket && completed < ticket {
        incomplete = true
        break
      }
    }
    guard !incomplete else { return .pending(ticket) }
    if finishActive(ticket) { return .complete(ticket) }
    // Coordinator operations are externally serialized, so a failed final
    // compare can only come from an incorrect concurrent poller. The
    // generation is complete either way once another poller won that single
    // transition.
    return .complete(ticket)
  }
}
