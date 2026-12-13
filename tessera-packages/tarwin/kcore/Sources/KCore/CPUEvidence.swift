/// Machine-independent exact-generation evidence collection from running
/// CPUs.
///
/// Several platform operations have the same shape: one CPU needs a bounded
/// sample of machine state that exists only inside other processors — clock
/// skew evidence, performance-counter reaping, cache or translation-diagnostic
/// capture — and the sample is exact only when every captured CPU wrote its
/// own evidence for exactly one generation. `KernelRemoteCallFanout` proves
/// that routines ran but carries nothing back, `KernelCPURendezvous` orders a
/// machine-visible transition but deliberately owns no payload, and the CPU
/// stop board captures payloads only from processors that have stopped.
/// kcore owns the missing observation algebra in fixed storage; the
/// composition owns what is sampled, how delivery is signalled and how long
/// it chooses to wait.
///
/// Collection is pure observation: nothing machine-visible is published, so
/// every failure shape is exact rollback rather than uncertainty. A failed
/// sampler or a refused delivery withdraws every exact mailbox request before
/// the reservation is released, and no evidence byte is ever half-generation
/// evidence: a per-CPU payload is valid only behind an exact completed-ticket
/// publication, never behind accepted delivery or a sampler whose completion
/// publication did not land. The completion word advancing at all is itself
/// proof that the sample finished before the generation was withdrawn,
/// because publication is ordered after the sampler and after the validation
/// that the request was still outstanding.
///
/// The collection is not a sleeping barrier. It never waits for completion,
/// blocks a thread, allocates, masks interrupts or writes another CPU's
/// machine state. A target observes its mailbox in interrupt or ordinary
/// context, writes its complete sample into its own pinned payload bytes and
/// only then acknowledges. Completion is exact per-mailbox evidence, never
/// the fact that delivery was accepted.
@safe
public struct KernelCPUEvidenceMailbox: ~Copyable, Sendable {
  private let requested = KernelAtomicUInt64(0)
  private let completed = KernelAtomicUInt64(0)

  @_semantics("tarwin.context.any")
  public init() {}

  /// Publish `value` when it is newer than the current word. Tickets are a
  /// monotone space, so a maximum update cannot move mailbox evidence back
  /// across cancellation or a newer generation.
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

  /// Newest completed collection ticket in this mailbox.
  @_semantics("tarwin.context.any")
  public borrowing func completedTicket() -> UInt64 {
    completed.loadAcquire()
  }

  /// Record that this CPU completed `ticket` after writing its whole sample.
  /// Exact equality prevents a target that sampled an abandoned generation
  /// from turning that stale service into evidence for a newer generation.
  /// The release compare-exchange is what orders the payload bytes the
  /// sampler wrote before the acknowledgment a reader validates. The second
  /// request sample is the acknowledgment's linearization with cancellation
  /// or supersession: the stale completion word is harmless, but it is never
  /// reported as accepted evidence.
  // Invariant: both words are initialized atomic storage of this mailbox;
  // completion is published after the sampler's payload stores in program
  // order and before the validation sample whose result the caller receives.
  @_semantics("tarwin.context.any")
  @discardableResult
  public borrowing func acknowledge(_ ticket: UInt64) -> Bool {
    guard ticket & 1 == 1, ticket == requested.loadAcquire() else { return false }
    Self.publishMaximum(completed, ticket)
    return ticket == requested.loadSeqCst()
  }
}

/// A stable reference to one per-CPU evidence mailbox. The referenced state
/// is normally a per-CPU variable or another pinned allocation whose lifetime
/// covers the collection. Unchecked sendability is that raw per-CPU lifetime
/// boundary; the mailbox contents themselves are atomic.
@safe
public struct KernelCPUEvidenceMailboxReference: @unchecked Sendable {
  public let mailbox: UnsafePointer<KernelCPUEvidenceMailbox>

  // Invariant: the caller of this `@unsafe` initializer vouches that
  // `mailbox` is initialized, pinned and live for every collection that
  // carries this reference.
  @_semantics("tarwin.context.any")
  @unsafe public init(_ mailbox: UnsafePointer<KernelCPUEvidenceMailbox>) {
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

/// Start of one collection generation. Because collection publishes nothing
/// machine-visible, there is no irreversible form: a refused sampler or
/// delivery retires the generation by withdrawing every exact mailbox request
/// before the reservation is released, and `.failed` is exact evidence that
/// no target can still turn the generation into completion evidence.
public enum KernelCPUEvidenceStart: Equatable, Sendable {
  /// Every captured target has already acknowledged `ticket`.
  case complete(UInt64)
  /// The generation is active and at least one acknowledgment is owed.
  case pending(UInt64)
  /// Another generation has not completed or been abandoned.
  case busy
  /// The initiating CPU or explicit target list is outside the machine.
  case malformed
  /// A sampler or initial delivery was refused. Every exact mailbox request
  /// was withdrawn before the reservation was released.
  case failed
  /// The finite ticket space is exhausted before a generation exists.
  case exhausted
}

/// Result of arranging delivery for incomplete targets of an active
/// generation. Delivery acceptance is never completion evidence.
public enum KernelCPUEvidenceDelivery: Equatable, Sendable {
  case idle
  case complete(UInt64)
  case pending(UInt64)
  case deliveryRefused(ticket: UInt64, cpu: UInt32)
}

public enum KernelCPUEvidenceCompletion: Equatable, Sendable {
  case idle
  case pending(UInt64)
  case complete(UInt64)
}

/// Result of servicing the newest outstanding request in one target CPU's
/// mailbox. `superseded` means the sampler ran but cancellation or a newer
/// generation withdrew exact acknowledgment permission before the
/// acknowledgment published. The completion publication itself is ordered:
/// wherever it did land, the sample is exact pre-withdrawal evidence because
/// the sampler returns before the validation that proved the request still
/// outstanding, so copy-out's per-mailbox validation remains the honest
/// arbiter of whether those bytes are evidence.
public enum KernelCPUEvidenceService: Equatable, Sendable {
  case none
  case invalid
  case sampleRefused(ticket: UInt64)
  case acknowledged(ticket: UInt64)
  case superseded(ticket: UInt64)
}

/// Result of copying one target CPU's evidence bytes. `copied` is exact:
/// the mailbox completed exactly the presented ticket, the CPU was a captured
/// target of that generation and the bytes did not race a newer generation.
/// Every other case copied nothing.
public enum KernelCPUEvidenceCopy: Equatable, Sendable {
  case copied
  /// The CPU is outside the machine or the output buffer is short.
  case malformed
  /// The CPU was not a captured target of the presented generation.
  case notTarget
  /// The mailbox has not completed exactly the presented ticket.
  case incomplete
  /// The evidence generation has been superseded; the bytes may belong to a
  /// newer or an in-flight sample.
  case stale
}

/// Bounded diagnostic progress for one active generation. Counts are captured
/// target entries rather than unique CPUs because duplicate explicit entries
/// were delivered separately. The scan never completes, cancels or otherwise
/// changes the generation.
public struct KernelCPUEvidenceProgress: Equatable, Sendable {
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

/// Outcome of explicitly abandoning an active generation. The pre-withdrawal
/// snapshot is exact: `complete` means every captured target had already
/// acknowledged, while `abandoned` counts the captured entries that had not.
/// Already acknowledged per-CPU evidence stays valid after abandonment; a
/// sample whose acknowledgment was never accepted never becomes evidence.
public enum KernelCPUEvidenceAbandonment: Equatable, Sendable {
  case idle
  case complete(UInt64)
  case abandoned(ticket: UInt64, unacknowledged: Int)
}

/// Fixed-storage exact-generation evidence collection over explicit CPU
/// targets.
///
/// Formation takes a dense table of unique mailbox references, normally one
/// per logical CPU, caller-pinned scratch able to hold one target index for
/// every CPU, and one caller-pinned payload region holding exactly
/// `payloadBytes` bytes per logical CPU in dense CPU order. The payload
/// region is fixed-size evidence storage, never a sample buffer the
/// collection allocates or sizes: the composition picks the byte count one
/// sample needs and the same count serves every generation. A nonzero byte
/// count is required because collection without evidence is the rendezvous's
/// shape, not this primitive's.
///
/// Coordinator operations (`begin`, `retryDelivery`, `progress`, `abandon`,
/// `completion` and `copyEvidence`) are externally serialized by the
/// composition's machine-observation serialization. That serialization is
/// what makes copy-out exact: a newer generation cannot begin while a copy
/// of the completed generation is in flight, and a target never rewrites its
/// payload except while servicing a requested newer ticket. Target-side
/// `requested` and `serve` operations run concurrently and touch only atomic
/// mailbox state plus the target CPU's own payload bytes. The mailbox is
/// evidence rather than a service-in-progress mutex: the composition owes
/// non-reentrant delivery on one CPU, or a sampler that is explicitly safe
/// under the concurrency its delivery path permits, because two in-flight
/// services of one ticket on one CPU could interleave payload bytes.
///
/// The sampler closure is homogeneous evidence policy: the composition must
/// pass a sampler of the same meaning for every service of one generation,
/// because bytes written by different samplers cannot be one exact sample of
/// machine state. The closure receives the target CPU index, the exact
/// generation ticket and the CPU's whole payload byte slice, writes the
/// complete sample and returns whether sampling succeeded. A refused sampler
/// publishes nothing: acknowledgment is attempted only after the closure
/// returns true.
///
/// The explicit target list is validated and copied into generation scratch
/// before any mailbox request and need not outlive the begin call. Starting,
/// polling, retry, progress, abandonment and copy-out cost the captured
/// target count, never unrelated CPUs or machine history. The list may
/// contain a CPU more than once: duplicates cost redundant delivery attempts,
/// but they cannot impersonate another CPU because completion still reads the
/// mailbox named by each captured entry.
@safe
public struct KernelCPUEvidenceCollection: ~Copyable, @unchecked Sendable {
  /// Maximum logical CPUs in the fixed machine CPU-index space. This is the
  /// section 32 machine bound also used by kcore's other CPU-control planes.
  public static let maximumCPUCount = 4096

  // Bit zero: generation in flight. The odd value itself is its ticket. In
  // this pure-observation algebra the word is published only after every
  // mailbox request and accepted delivery is visible, so a poller never sees
  // an empty active generation.
  private let state = KernelAtomicUInt64(0)
  // Same ticket space, used only to serialize preparation. A refused or
  // failed start skips a ticket rather than exposing it as active evidence.
  private let reservation = KernelAtomicUInt64(0)
  private let publishedTargetCount = KernelAtomicUInt64(0)
  // Copy-out gate, written only under coordinator serialization. `attempted`
  // is the ticket whose targets the scratch currently describes, published at
  // every begin before the first mailbox request; `activated` is the ticket
  // whose generation actually activated. Copy-out is exact only when both
  // name the presented ticket: a failed begin therefore closes the copy
  // window of the generation it superseded without ever opening its own.
  private let attempted = KernelAtomicUInt64(0)
  private let activated = KernelAtomicUInt64(0)
  private let mailboxes: UnsafeBufferPointer<KernelCPUEvidenceMailboxReference>
  private let targetScratch: UnsafeMutableBufferPointer<UInt32>
  private let payload: UnsafeMutableBufferPointer<UInt8>
  private let payloadBytesPerCPU: Int

  // Invariant: the caller of this `@unsafe` initializer vouches that all
  // three regions are initialized, pinned and live for the whole collection;
  // the collection only reads the mailbox table, writes target indexes below
  // the count of a generation it owns and reads or writes payload bytes only
  // inside the exact CPU stride of a live generation.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    mailboxes: UnsafeBufferPointer<KernelCPUEvidenceMailboxReference>,
    targetScratch: UnsafeMutableBufferPointer<UInt32>,
    payload: UnsafeMutableBufferPointer<UInt8>,
    payloadBytes: Int
  ) {
    let cpuCount = mailboxes.count
    // Exact division avoids a wrapped multiplication ever validating a
    // payload region smaller than one stride per logical CPU.
    guard cpuCount > 0, cpuCount <= Self.maximumCPUCount,
      targetScratch.count >= cpuCount,
      payloadBytes > 0,
      payload.count / cpuCount >= payloadBytes
    else { return nil }
    // Duplicate mailboxes would let one CPU's acknowledgment stand for two
    // different targets. The dense table is fixed at boot, so this exact
    // quadratic validation runs once and allocates nothing.
    for first in mailboxes.indices {
      let firstReference = unsafe mailboxes[first]
      for second in (first + 1)..<cpuCount {
        let secondReference = unsafe mailboxes[second]
        if unsafe firstReference.mailbox == secondReference.mailbox { return nil }
      }
    }
    unsafe self.mailboxes = mailboxes
    unsafe self.targetScratch = targetScratch
    unsafe self.payload = payload
    self.payloadBytesPerCPU = payloadBytes
  }

  /// Number of logical CPU indexes in the dense mailbox table.
  // Invariant: reads only the buffer count, never memory behind it.
  @_semantics("tarwin.context.any")
  public borrowing func cpuCount() -> Int {
    unsafe mailboxes.count
  }

  /// Fixed per-CPU evidence byte count bound at formation.
  // Invariant: reads only the immutable formation property.
  @_semantics("tarwin.context.any")
  public borrowing func payloadBytes() -> Int {
    payloadBytesPerCPU
  }

  private enum TicketReservation {
    case reserved(UInt64)
    case busy
    case exhausted
  }

  // Invariant: the reservation word is initialized atomic state of this
  // pinned collection; the compare-exchange is the only transition.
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

  // Invariant: `state` is initialized atomic state of this pinned
  // collection; completion has exactly one terminal compare-exchange
  // transition.
  @_semantics("tarwin.context.any")
  @discardableResult
  private func finishActive(_ ticket: UInt64) -> Bool {
    guard state.compareExchangeSeqCst(
      expected: ticket, desired: ticket + 1
    ).exchanged else { return false }
    releaseReservation(ticket)
    return true
  }

  // Invariant: the ticket was never published in `state`; scratch entries
  // are still stable because the reservation has not been released.
  // Cancellation touches only exact-ticket atomic mailbox words in pinned
  // storage.
  @_semantics("tarwin.context.any")
  private func withdrawUnpublished(_ ticket: UInt64, targetCount: Int) {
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
    activated.storeRelease(ticket)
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
  private borrowing func mailbox(
    for cpu: UInt32
  ) -> KernelCPUEvidenceMailboxReference {
    unsafe mailboxes[Int(cpu)]
  }

  /// The whole fixed evidence byte slice belonging to `cpu`. The target CPU
  /// writes exactly this slice during service and a completed-generation
  /// copy-out reads exactly this slice; no other access exists.
  // Invariant: `cpu` is bounds checked by every caller before indexing; the
  // multiplication cannot overflow because formation proved
  // `payload.count >= cpuCount * payloadBytes` in Int arithmetic.
  @_semantics("tarwin.context.any")
  @unsafe private borrowing func payloadSlice(
    for cpu: UInt32
  ) -> UnsafeMutableBufferPointer<UInt8> {
    let start = Int(cpu) * payloadBytesPerCPU
    guard let base = unsafe payload.baseAddress else {
      return unsafe UnsafeMutableBufferPointer(start: nil, count: 0)
    }
    return unsafe UnsafeMutableBufferPointer(
      start: base + start, count: payloadBytesPerCPU)
  }

  /// Begin one exact evidence-collection generation over the captured target
  /// CPUs. Closure contracts:
  /// - `sample` writes the complete sample of one CPU into that CPU's whole
  ///   payload slice and returns whether sampling succeeded. It must be of
  ///   the same meaning for every target of this generation.
  /// - `deliver` arranges for the target CPU to observe its mailbox and
  ///   service the ticket; true means delivery was accepted, not that the
  ///   target has completed.
  ///
  /// Ordering is the observation ordering: capture and validate targets,
  /// request every captured mailbox, sample the initiating CPU's own evidence
  /// synchronously when it is a target, arrange remote delivery and only then
  /// activate the generation. Because nothing machine-visible is ever
  /// published, a refused sampler or delivery is exact rollback rather than
  /// uncertainty: before the reservation is released, every captured
  /// mailbox's exact request is withdrawn with the following even value. A
  /// target already inside its sampler can still finish those CPU-local
  /// writes, but its stale acknowledgment is never completion evidence for
  /// this or a later generation and its bytes never satisfy copy-out.
  @_semantics("tarwin.context.any")
  @unsafe public borrowing func begin(
    initiatingCpu: UInt32,
    targets: UnsafeBufferPointer<UInt32>,
    sample: (UInt32, UInt64, UnsafeMutableBufferPointer<UInt8>) -> Bool,
    deliver: (UInt32, UInt64) -> Bool
  ) -> KernelCPUEvidenceStart {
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
    // From this publication on the scratch describes exactly this ticket,
    // which closes the copy-out window of every older generation whether or
    // not this one ever activates.
    attempted.storeRelease(ticket)

    var initiatingTarget = false
    for position in 0..<targetCount {
      let cpu = unsafe targetScratch[position]
      mailbox(for: cpu).request(ticket)
      if cpu == initiatingCpu { initiatingTarget = true }
    }

    if targetCount == 0 {
      withdrawUnpublished(ticket, targetCount: targetCount)
      return .complete(ticket)
    }

    if initiatingTarget {
      guard unsafe sample(initiatingCpu, ticket, payloadSlice(for: initiatingCpu))
      else {
        withdrawUnpublished(ticket, targetCount: targetCount)
        return .failed
      }
      // The mailbox was already requested, so this acknowledgment cannot be
      // mistaken for a stray or future one.
      _ = mailbox(for: initiatingCpu).acknowledge(ticket)
    }

    for position in 0..<targetCount {
      let cpu = unsafe targetScratch[position]
      guard cpu != initiatingCpu else { continue }
      guard deliver(cpu, ticket) else {
        withdrawUnpublished(ticket, targetCount: targetCount)
        return .failed
      }
    }

    publishActive(ticket: ticket, targetCount: targetCount)
    switch completion() {
    case .complete: return .complete(ticket)
    case .pending: return .pending(ticket)
    case .idle: return .failed
    }
  }

  /// Arrange delivery again for exactly the incomplete targets of the active
  /// generation. Re-delivery is safe because target service is idempotent for
  /// one ticket: it samples the mailbox, writes that ticket's payload and
  /// acknowledges only the newest exact request. The scan is the captured
  /// target list, never unrelated CPUs.
  // Invariant: active scratch membership belongs to the serialized active
  // generation; captured indexes were validated before copying.
  @_semantics("tarwin.context.any")
  public borrowing func retryDelivery(
    deliver: (UInt32, UInt64) -> Bool
  ) -> KernelCPUEvidenceDelivery {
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

  /// Outstanding collection ticket for one target CPU, or nil when there is
  /// none or the newest request has already been acknowledged. A target
  /// interrupt or execution context calls this before sampling. Repeating
  /// stale delivery is harmless: the ticket either remains the same
  /// idempotent generation or has advanced beyond the completed one.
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

  /// Service the newest outstanding request in `cpu`'s mailbox. The closure
  /// writes the complete sample for the sampled ticket into the CPU's pinned
  /// payload slice and must be idempotent for repeated delivery of that same
  /// ticket. Acknowledgment is attempted only after the closure returns true,
  /// so a target cannot turn accepted delivery, a refused sampler or partial
  /// bytes into completion evidence. If cancellation or a newer generation
  /// races the acknowledgment, the exact mailbox validation refuses it and
  /// the outcome is `superseded` rather than evidence for either generation.
  // Invariant: `cpu` is bounds checked before the dense mailbox subscript;
  // the payload slice is exactly this CPU's stride and the mailbox performs
  // all atomic publication after the sampler returns.
  @_semantics("tarwin.context.any")
  public borrowing func serve(
    on cpu: UInt32,
    sample: (UInt32, UInt64, UnsafeMutableBufferPointer<UInt8>) -> Bool
  ) -> KernelCPUEvidenceService {
    let cpuCount = unsafe mailboxes.count
    guard cpu < UInt32(cpuCount) else { return .invalid }
    guard let ticket = requested(on: cpu) else { return .none }
    guard unsafe sample(cpu, ticket, payloadSlice(for: cpu)) else {
      return .sampleRefused(ticket: ticket)
    }
    if mailbox(for: cpu).acknowledge(ticket) {
      return .acknowledged(ticket: ticket)
    }
    return .superseded(ticket: ticket)
  }

  /// Copy exactly one captured target's evidence bytes for a completed
  /// generation. Exactness is per-mailbox evidence, never generation
  /// membership alone: the copy is refused unless the presented ticket is
  /// the generation the scratch currently describes and that generation
  /// actually activated, the mailbox completed exactly `ticket`, the CPU is
  /// a captured target of that generation and no newer generation has moved
  /// the mailbox. A failed or never activated begin therefore has no
  /// copyable evidence even where its initiating CPU's local sample already
  /// reached a mailbox, because those bytes were retired with the rollback.
  /// A copy of an abandoned generation's already acknowledged target is
  /// valid evidence of the machine state when that CPU sampled; a copy of
  /// any other mailbox is refused rather than returning bytes whose write
  /// may have raced a superseded or in-flight sampler. Coordinator
  /// serialization is part of the exactness contract: while it is held no
  /// newer generation can begin, so the double validation below cannot be
  /// crossed by a newer request, only reported by it.
  // Invariant: the output buffer is caller storage of at least
  // `payloadBytesPerCPU` bytes; the payload read is exactly the CPU's stride
  // and every subscript on either side is bounds checked before use.
  @_semantics("tarwin.context.any")
  @unsafe public borrowing func copyEvidence(
    on cpu: UInt32,
    ticket: UInt64,
    into output: UnsafeMutableBufferPointer<UInt8>
  ) -> KernelCPUEvidenceCopy {
    let cpuCount = unsafe mailboxes.count
    guard cpu < UInt32(cpuCount), output.count >= payloadBytesPerCPU,
      unsafe output.baseAddress != nil
    else { return .malformed }
    guard ticket & 1 == 1 else { return .incomplete }

    // The scratch describes exactly one generation while coordinator
    // serialization is held: the generation of the newest begin attempt.
    // Copy-out is exact only for that generation and only once it activated;
    // a rolled-back begin publishes its attempt without activation, so its
    // tickets and every older ticket are exact staleness refusal.
    guard attempted.loadAcquire() == ticket, activated.loadAcquire() == ticket
    else { return .stale }
    let count = Int(publishedTargetCount.loadAcquire())
    var captured = false
    for position in 0..<count {
      if unsafe targetScratch[position] == cpu {
        captured = true
        break
      }
    }
    guard captured else { return .notTarget }

    let reference = mailbox(for: cpu)
    guard reference.completedTicket() == ticket else {
      if reference.completedTicket() > ticket || reference.requestedTicket() > ticket + 1 {
        return .stale
      }
      return .incomplete
    }
    guard reference.requestedTicket() <= ticket + 1 else { return .stale }

    let source = unsafe payloadSlice(for: cpu)
    guard let sourceBase = source.baseAddress, let outputBase = output.baseAddress
    else { return .malformed }
    for byte in 0..<payloadBytesPerCPU {
      unsafe outputBase[byte] = unsafe sourceBase[byte]
    }

    // The second validation is the copy's linearization with a newer
    // generation's target service. Coordinator serialization already excludes
    // a newer begin; a completed word that moved anyway means the bytes above
    // cannot be presented as one exact sample.
    guard reference.completedTicket() == ticket,
      reference.requestedTicket() <= ticket + 1
    else { return .stale }
    return .copied
  }

  /// Abandon the active generation when machine ownership has decided that
  /// waiting for a captured target is no longer useful. This never pretends
  /// the collection completed and never invalidates evidence already exact:
  /// it first takes a completion snapshot, and if every captured target had
  /// already acknowledged the generation finishes normally. Otherwise active
  /// state is withdrawn and every outstanding exact mailbox request is
  /// cancelled while the reservation is still held, so a newer generation
  /// cannot interleave with half-withdrawn mailboxes. The returned count is
  /// the pre-withdrawal snapshot. A sampler that first observes its request
  /// after withdrawal never writes at all, while one already inside its
  /// sample can still finish those CPU-local writes; the exact mailbox
  /// acknowledgment algebra then decides per CPU whether those bytes are
  /// pre-withdrawal evidence or never become it, because completion can only
  /// have been published before the validation that proved the request still
  /// outstanding.
  // Invariant: active scratch membership belongs to the serialized active
  // generation; cancellation writes only exact ticket transitions in the
  // pinned per-CPU mailboxes.
  @_semantics("tarwin.context.any")
  public borrowing func abandon() -> KernelCPUEvidenceAbandonment {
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
  /// nil while no generation is active. The scan is a snapshot-shaped count
  /// of captured entries at their individual mailbox observations; it is
  /// evidence for operator diagnosis and deadline policy only. In particular
  /// it never performs the terminal completion transition, so callers that
  /// need the generation retired must still use `completion` or `abandon`.
  // Invariant: active scratch membership belongs to the serialized active
  // generation; captured indexes were validated before copying.
  @_semantics("tarwin.context.any")
  public borrowing func progress() -> KernelCPUEvidenceProgress? {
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
    return KernelCPUEvidenceProgress(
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
  public borrowing func completion() -> KernelCPUEvidenceCompletion {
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
