import TarwinTime

// Section 17.1: "the architectural counter is one clock on every CPU". The
// boot CPU's clock start defines the machine epoch; every other CPU joins it
// only through cross-CPU rendezvous evidence. Before this composition the
// package owned both halves of that join separately — `CounterExchange` runs
// the two-round protocol and `DeepCounterSynchronization` sizes its windows —
// but round ownership, exact admission evidence and machine-wide per-CPU
// state were caller work. A caller that reused round numbers after a failed
// admission could never be answered again (the answering CPU serves each
// round at most once), and nothing distinguished "this CPU was never
// measured" from "this CPU was measured and refused", so a kernel composing
// secondary startup had no exact evidence for which CPUs share its clock.
// This file closes the join: round pairs are owned by a sequencer that can
// never repeat one, the admission outcome is exact per CPU, and the machine
// table makes unmeasured, refused and admitted states distinct at constant
// cost for every CPU.

/// How one CPU's membership in the machine counter epoch was established.
/// The distinction matters architecturally: the boot CPU defines the epoch
/// by publishing the clock, so it carries no rendezvous evidence, while every
/// other CPU's membership is exactly the two-round exchange it passed.
public enum DeepCounterEpochEvidence: Equatable, Sendable {
  /// The CPU whose clock start defined the epoch. No measurement can
  /// add evidence to membership the definition already establishes.
  case clockDefinition
  /// Membership proven by the two-round `CounterExchange` rendezvous that
  /// began at `firstRound` of the admitting pair's exchange.
  case rendezvous(firstRound: UInt64)
  /// Membership proven by the host's stable paravirtual clock contract at
  /// one unchanged-scale snapshot through the admitted virtual CPU's own
  /// lane. The raw architectural `counter` and converted `systemTime` are
  /// carried as evidence of exactly that admission sample; they are not a
  /// frequency measurement and are never compared across virtual CPUs.
  case paravirtualStability(counter: UInt64, systemTime: UInt64)
}

/// Proof that one CPU shares the machine's one counter epoch. The token
/// exists only through the admission compositions of this file: it cannot be
/// assembled by hand outside the module because its initializer is private
/// to the proof operations. `frequency` binds the proof to the clock epoch
/// it was measured in; a proof can never validly pair with a machine clock
/// of a different frequency, because the rendezvous windows that are its
/// evidence are sized in counter ticks.
///
/// The proof is meaningful only while the machine's counter epoch continues:
/// a clock restart, a recalibration or a counter reset invalidates every
/// token, exactly as it invalidates the lanes and comparator programs built
/// in that epoch. CPU membership is also execution evidence, not firmware
/// advertisement: the rendezvous ran against the answering CPU's live
/// counter reads, so a token never exists for a CPU that was not yet
/// executing.
public struct DeepCounterEpochProof: Equatable, Sendable {
  /// Scheduler/architecture CPU identity whose epoch membership was proven.
  public let cpu: Int
  /// Counter frequency of the epoch the membership was proven in.
  public let frequency: UInt64
  /// How the membership was established.
  public let evidence: DeepCounterEpochEvidence

  fileprivate init(cpu: Int, frequency: UInt64, evidence: DeepCounterEpochEvidence) {
    self.cpu = cpu
    self.frequency = frequency
    self.evidence = evidence
  }

  /// Construct host-stability membership evidence inside the package. The
  /// machine-stable snapshot requirement is part of the token rather than a
  /// caller convention; per-CPU-only paravirtual evidence cannot become
  /// machine-clock membership even inside a composition.
  @_semantics("tarwin.context.any")
  static func paravirtual(
    cpu: Int, frequency: UInt64, snapshot: ParavirtualCounterSnapshot
  ) -> DeepCounterEpochProof? {
    guard snapshot.machineStable else { return nil }
    return DeepCounterEpochProof(
      cpu: cpu, frequency: frequency,
      evidence: .paravirtualStability(
        counter: snapshot.counter, systemTime: snapshot.systemTime))
  }
}

/// Owner of the round-pair space of one `CounterExchange`. The exchange
/// protocol serves each round at most once — the answering CPU answers only
/// rounds after the last one it served — so a round number can never be
/// reused, including when a failed admission is retried on the same
/// exchange. Reuse is not merely wasteful: a retried admission asking a
/// round the peer already served is never answered, and the resulting
/// `noAnswer` would be evidence of nothing. The sequencer makes correct
/// round ownership structural rather than a caller comment.
///
/// One sequencer belongs to exactly one exchange for that exchange's whole
/// lifetime. Admissions of different CPUs through different exchanges use
/// independent sequencers; nothing coordinates round numbers across pairs
/// because nothing in the wire protocol requires it.
public struct DeepCounterRoundSequencer: Equatable, Sendable {
  private var next: UInt64

  /// Start a sequencer whose first allocation is the pair `firstRound`,
  /// `firstRound + 1`. A composition that persists round ownership across a
  /// CPU's offline/online cycle reconstructs the sequencer one pair above
  /// the highest pair it ever allocated. Nil when the pair cannot exist:
  /// rounds must be nonzero and `firstRound + 1` must be a servable round,
  /// which the exchange protocol's `firstRound < .max` bound requires.
  @_semantics("tarwin.context.any")
  public init?(firstRound: UInt64 = 1) {
    guard firstRound != 0, firstRound < UInt64.max - 1 else { return nil }
    next = firstRound
  }

  /// Take ownership of the next round pair. The result is the first round;
  /// the caller runs its check at that round and the following one. Nil is
  /// exact exhaustion evidence: the round space is finite because rounds
  /// must remain servable increasing words, and exhausting it means this
  /// exchange can never carry another admission — evidence the machine
  /// composition records rather than a number that silently wraps into
  /// already-served rounds.
  @_semantics("tarwin.context.any")
  public mutating func allocate() -> UInt64? {
    guard next < UInt64.max - 1 else { return nil }
    let pair = next
    next &+= 2
    return pair
  }

  /// The first round of the pair the next allocation would return. Exact
  /// introspection for admission evidence: a retried admission can prove
  /// its rounds advanced without exposing the sequencer's mutation.
  @_semantics("tarwin.context.any")
  public var nextFirstRound: UInt64 { next }
}

/// The exact outcome of asking one secondary CPU to join the machine clock
/// epoch. `.admitted` carries the proof token; every other case is a
/// distinct failure that machine composition records per CPU. No case is
/// ambiguous: a peer that never answered is not the same machine state as a
/// peer that answered with a counter outside the epoch bracket, and a
/// round-exhausted exchange is not evidence about the peer at all.
public enum DeepClockAdmissionOutcome: Equatable, Sendable {
  /// The peer answered both rounds inside the local brackets and its
  /// counter advanced between them: it shares the machine counter epoch.
  case admitted(DeepCounterEpochProof)
  /// The peer did not answer before the caller's waiting evidence ended.
  /// Transient machine state: the CPU may be late in its boot, and a retry
  /// on fresh rounds is meaningful.
  case noAnswer
  /// The peer's reads fell outside the local bracket or the round trip
  /// exceeded the span the synchronization policy accepts. This is exact
  /// counter-skew evidence: the CPU does not share the epoch and no retry
  /// can change that while the hardware stays as it is.
  case outsideBracket
  /// The two rounds did not advance the peer's counter by the policy's
  /// minimum, or the local counter itself went backwards. Exact evidence of
  /// a counter that is not one clock.
  case notAdvancing
  /// The sequencer could not allocate a round pair. Nothing was asked of
  /// the peer, so this outcome carries no evidence about the peer at all;
  /// the exchange itself is spent.
  case roundsExhausted
  /// The machine clock frequency cannot size a synchronization policy.
  case invalidFrequency
  /// Host scaling evidence was torn while a paravirtual secondary CPU was
  /// being sampled. The CPU is measured only as lacking stable host
  /// publication at that instant; a later retry is meaningful.
  case scalePublicationUnreadable
  /// Host evidence was readable but did not carry the machine-wide stable
  /// clock contract a paravirtual machine clock requires.
  case hostMachineUnstable

  /// The proof token, exactly when admission succeeded.
  @_semantics("tarwin.context.any")
  public var proof: DeepCounterEpochProof? {
    guard case .admitted(let proof) = self else { return nil }
    return proof
  }
}

/// Ask one secondary CPU to join the machine clock epoch and produce exact
/// evidence of the answer. The composition owns everything the exchange
/// protocol leaves to callers: round pairs come from `sequencer` and are
/// never reused, the rendezvous windows are sized from the machine clock's
/// frequency by `DeepCounterSynchronization`, and the verdict becomes a
/// proof token only when both rounds closed inside their brackets with the
/// peer's counter advancing.
///
/// Execute on the asking CPU — normally the boot CPU — while the CPU named
/// `cpu` executes the answering half of the same exchange. The answering
/// half's placement is the caller's execution evidence: this composition
/// measures counter agreement, and a peer that answers for the wrong CPU is
/// outside what a rendezvous can detect. `waiting` bounds both the answer
/// wait and the minimum-separation wait; it must eventually return false or
/// the admission never concludes.
///
/// Admission is a serialized boot/CPU-online operation. It has no
/// interrupt-safe form because it is never an atomic-section operation: the
/// rendezvous spans milliseconds of real waiting on two CPUs, and the
/// correct serialization is the CPU-online sequencer the kernel already
/// runs secondary startup under.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepAdmitSecondaryClockCPU(
  cpu: Int, frequency: UInt64, exchange: borrowing CounterExchange,
  sequencer: inout DeepCounterRoundSequencer,
  counter: () -> UInt64, waiting: () -> Bool
) -> DeepClockAdmissionOutcome {
  guard let synchronization = DeepCounterSynchronization(frequency: frequency)
  else { return .invalidFrequency }
  guard let firstRound = sequencer.allocate() else { return .roundsExhausted }
  let verdict = synchronization.check(
    exchange: exchange, firstRound: firstRound, counter: counter, waiting: waiting)
  switch verdict {
  case .common:
    return .admitted(DeepCounterEpochProof(
      cpu: cpu, frequency: frequency, evidence: .rendezvous(firstRound: firstRound)))
  case .noAnswer: return .noAnswer
  case .outsideBracket: return .outsideBracket
  case .notAdvancing: return .notAdvancing
  }
}

/// Construct the boot CPU's epoch membership proof. The boot CPU is the
/// epoch's definition rather than a measurement subject: admitting it
/// through a rendezvous with itself would measure nothing, so its evidence
/// is `.clockDefinition`. `frequency` must be the published machine clock's
/// frequency — the same word every secondary admission is measured against,
/// so proofs of both kinds bind to one epoch.
@_semantics("tarwin.context.any")
public func deepBootClockCPUProof(cpu: Int, frequency: UInt64) -> DeepCounterEpochProof {
  DeepCounterEpochProof(cpu: cpu, frequency: frequency, evidence: .clockDefinition)
}

/// One CPU's admission state inside `DeepMachineClockAdmission`. A slot
/// records the exact outcome of the most recent concluded admission; a CPU
/// never admitted carries no state word at all.
public struct DeepClockAdmissionSlot: Equatable, Sendable {
  /// The CPU passed its rendezvous or defined the epoch.
  public static let admittedState: UInt8 = 1
  /// The concluded admission's exact failure, matching
  /// `DeepClockAdmissionOutcome`'s non-admitted cases one for one. Round
  /// exhaustion is exchange evidence rather than CPU evidence, so it is
  /// recorded as a distinct state: the CPU remains unmeasured.
  public static let refusedNoAnswer: UInt8 = 2
  public static let refusedOutsideBracket: UInt8 = 3
  public static let refusedNotAdvancing: UInt8 = 4
  /// Paravirtual host scaling publication was torn during the CPU's own
  /// lane sample.
  public static let refusedScalePublicationUnreadable: UInt8 = 5
  /// Readable paravirtual host evidence lacked machine-wide clock stability.
  public static let refusedHostMachineUnstable: UInt8 = 6
  /// Whether the rendezvous was the evidence (secondary) or the epoch
  /// definition was (boot CPU). Zero when no admission concluded.
  public fileprivate(set) var state: UInt8
  /// Whether the recorded membership or refusal came from the epoch-
  /// defining boot CPU. Meaningful only beside `admittedState`.
  public fileprivate(set) var isEpochDefinition: Bool
  /// Whether admitted membership came from host stable-clock evidence rather
  /// than the bare-metal rendezvous. Meaningful only beside `admittedState`.
  public fileprivate(set) var isParavirtualStability: Bool
  /// The frequency the concluded admission was measured in.
  public fileprivate(set) var frequency: UInt64
  /// The first round of the rendezvous that admitted the CPU. Zero when the
  /// CPU is not admitted through rendezvous evidence.
  public fileprivate(set) var firstRound: UInt64
  /// The raw architectural counter sample of host-stability admission. Zero
  /// when the CPU is not admitted through paravirtual evidence.
  public fileprivate(set) var paravirtualCounter: UInt64
  /// The paravirtual system time of host-stability admission. Zero when the
  /// CPU is not admitted through paravirtual evidence.
  public fileprivate(set) var paravirtualSystemTime: UInt64
  /// Whether this admitted CPU is a target of future machine clock-refresh
  /// generations. Membership evidence and participation are deliberately
  /// separate: taking a CPU offline does not erase the epoch proof, but the
  /// offline CPU cannot owe a lane repair it is no longer executing.
  public fileprivate(set) var participatesInRefresh: Bool

  @_semantics("tarwin.context.any")
  public init() {
    state = 0
    isEpochDefinition = false
    isParavirtualStability = false
    frequency = 0
    firstRound = 0
    paravirtualCounter = 0
    paravirtualSystemTime = 0
    participatesInRefresh = false
  }
}

/// Why a CPU's admission outcome was not recorded in the machine table.
/// Recording is exact machine evidence; it is never dropped silently,
/// because a kernel that cannot account for one CPU's clock membership does
/// not know which CPUs its clock covers.
public enum DeepClockAdmissionRecordRefusal: Equatable, Sendable {
  /// The CPU index lies outside the table's fixed capacity.
  case cpuOutOfRange
  /// The outcome's frequency is not the machine clock's frequency, so the
  /// proof or refusal belongs to a different epoch than this table records.
  case foreignEpoch
  /// The admission proof names a different CPU than the table slot it was
  /// presented for. Cross-CPU evidence is never membership evidence: the
  /// slot remains exactly as it was.
  case proofCPUMismatch
  /// The CPU is already admitted in this epoch. Membership in one counter
  /// epoch is stable evidence: a second admission cannot add to it, and
  /// overwriting it would erase the rounds the first one consumed. A CPU
  /// whose earlier admission was refused may be retried and re-recorded;
  /// an admitted CPU is re-admitted only in a new epoch, which is a new
  /// table.
  case alreadyAdmitted
  /// Round exhaustion is not per-CPU evidence and is never recorded as one:
  /// the CPU remains unmeasured, exactly the state its slot already has.
  case unmeasurable
}

/// One CPU's participation in future machine clock-refresh generations.
/// Participation is narrower than epoch membership: an admitted CPU can be
/// temporarily withheld while offline or quiescent, while an unproven CPU can
/// never participate. The distinction is exact because a clock transition must
/// not confuse "does not share this counter epoch" with "shares it but is not
/// currently executing lane repairs".
public enum DeepClockRefreshParticipation: Equatable, Sendable {
  /// The CPU is admitted and future refresh generations must capture it.
  case participating
  /// The CPU is admitted but deliberately absent from future captures. Any
  /// generation already captured before the withholding remains owed by the
  /// offline transition's serialization; withholding is never retroactive
  /// cancellation evidence.
  case withheld
  /// No concluded admission proved this CPU's membership in the epoch.
  case unproven
  /// The CPU identity lies outside the machine table.
  case outOfRange
}

/// Exact outcome of withholding one CPU from future machine clock-refresh
/// generations. The operation is idempotent because CPU-offline composition
/// can be retried after an unrelated refusal, but the first transition and a
/// repeated no-op remain distinct evidence.
public enum DeepClockRefreshWithholding: Equatable, Sendable {
  /// The CPU was participating and is now withheld from future captures.
  case withheld
  /// The CPU was already withheld; nothing changed.
  case alreadyWithheld
  /// The CPU identity lies outside the machine table.
  case cpuOutOfRange
  /// A CPU without epoch proof cannot be given or denied refresh participation.
  case unproven
}

/// Internal evidence produced when a refreshed CPU rejoins future refresh
/// generations. Callers outside the package use
/// `deepAdmitRefreshedClockCPU`, which performs the lane repair before this
/// mutation can exist.
struct DeepClockRefreshAdmissionMutation: Equatable, Sendable {
  let previouslyParticipating: Bool
}

/// Result of selecting the CPUs admitted to a machine clock epoch.
/// `written` is the number of CPU identities placed in the caller's output;
/// `admitted` is the complete number that should have been written. The two
/// are separate so truncation is exact evidence rather than an ambiguous full
/// output buffer.
public struct DeepClockAdmissionSelection: Equatable, Sendable {
  public let written: Int
  public let admitted: Int

  public var truncated: Bool { written != admitted }

  @_semantics("tarwin.context.any")
  public init(written: Int, admitted: Int) {
    self.written = written
    self.admitted = admitted
  }
}

/// Result of selecting admitted CPUs that currently participate in machine
/// clock refreshes. As with admission selection, the complete participant
/// count is carried beside the written count so a short output buffer is
/// exact truncation evidence.
public struct DeepClockRefreshParticipantSelection: Equatable, Sendable {
  public let written: Int
  public let participants: Int

  public var truncated: Bool { written != participants }

  @_semantics("tarwin.context.any")
  public init(written: Int, participants: Int) {
    self.written = written
    self.participants = participants
  }
}

/// Machine-wide exact evidence of which CPUs share the one counter epoch.
/// Fixed capacity, indexed directly by CPU identity: membership of one CPU
/// is a constant-cost read at every machine scale, never a scan of other
/// CPUs. The table belongs to one counter epoch — it is constructed when
/// the machine clock is published and discarded if the epoch is ever
/// restarted, because every proof in it is bound to that epoch's frequency
/// and rendezvous history.
///
/// The composition's serialization is the CPU-online sequence: admissions
/// conclude one at a time under the kernel's secondary-start serialization,
/// so recording is a plain mutation. Readout for clock-refresh target
/// selection happens under the same machine serialization the rendezvous
/// itself requires.
///
/// The table also owns refresh participation, which is narrower than epoch
/// membership. Offline or otherwise quiesced CPUs keep their proof but are
/// withheld from future rendezvous captures; a returning CPU rejoins only
/// through the package composition that refreshes its lane and comparator
/// first. This separation prevents a clock transition either from waiting
/// forever on a CPU that cannot execute or from erasing stable epoch evidence
/// merely because the CPU is temporarily offline.
@safe
public struct DeepMachineClockAdmission: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<DeepClockAdmissionSlot>
  /// The machine clock's frequency; every recorded admission must be
  /// measured in this epoch.
  public let frequency: UInt64
  /// The epoch-defining boot CPU.
  public let bootCPU: Int

  /// Number of CPUs the table can record. CPU identities are dense indices
  /// below this count, exactly as the lane and rendezvous compositions
  /// already treat them.
  @_semantics("tarwin.context.any")
  public var capacity: Int { unsafe slots.count }

  /// Bind the table to its caller-provided fixed storage and record the
  /// boot CPU's epoch definition. Every slot other than the boot CPU's
  /// starts unproven; nil when the storage cannot hold the boot CPU's own
  /// record, because a machine that cannot account for its epoch-defining
  /// CPU has no admission evidence at all.
  // Invariant: `storage` is pinned backing exclusively held for this table
  // for the table's whole lifetime, initialized with `DeepClockAdmissionSlot()`
  // values before or by this binding. The caller of this `@unsafe`
  // initializer vouches for both.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    storage: UnsafeMutableBufferPointer<DeepClockAdmissionSlot>,
    frequency: UInt64, bootCPU: Int
  ) {
    guard frequency != 0, bootCPU >= 0, bootCPU < storage.count else { return nil }
    unsafe self.slots = storage
    self.frequency = frequency
    self.bootCPU = bootCPU
    unsafe slots[bootCPU].state = DeepClockAdmissionSlot.admittedState
    unsafe slots[bootCPU].isEpochDefinition = true
    unsafe slots[bootCPU].frequency = frequency
    // The boot CPU publishes the epoch while executing, so it starts as a
    // refresh participant. A later CPU-offline transition can withhold it
    // without erasing the epoch-definition membership.
    unsafe slots[bootCPU].participatesInRefresh = true
  }

  private func slotInRange(_ cpu: Int) -> Bool {
    let count = unsafe slots.count
    return cpu >= 0 && cpu < count
  }

  /// Record one concluded admission outcome. Refusals are recorded with the
  /// same exactness as admissions: the machine's evidence is per-CPU either
  /// way, and a later retry of a refused CPU overwrites only refusal state,
  /// never admitted state. Returns the refusal reason when nothing was
  /// recorded.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func record(cpu: Int, outcome: DeepClockAdmissionOutcome)
    -> DeepClockAdmissionRecordRefusal?
  {
    guard slotInRange(cpu) else { return .cpuOutOfRange }
    switch outcome {
    case .admitted(let proof):
      guard proof.cpu == cpu else { return .proofCPUMismatch }
      guard proof.frequency == frequency else { return .foreignEpoch }
      guard unsafe slots[cpu].state != DeepClockAdmissionSlot.admittedState
      else { return .alreadyAdmitted }
      var firstRound = UInt64(0)
      var paravirtualCounter = UInt64(0)
      var paravirtualSystemTime = UInt64(0)
      var isParavirtualStability = false
      switch proof.evidence {
      case .rendezvous(let round):
        firstRound = round
      case .paravirtualStability(let counter, let systemTime):
        isParavirtualStability = true
        paravirtualCounter = counter
        paravirtualSystemTime = systemTime
      case .clockDefinition:
        // Epoch-definition membership enters the table through the binding
        // initializer alone; a rendezvous-less proof here means the caller
        // constructed boot evidence for a non-boot CPU.
        return .foreignEpoch
      }
      unsafe slots[cpu].state = DeepClockAdmissionSlot.admittedState
      unsafe slots[cpu].isEpochDefinition = false
      unsafe slots[cpu].isParavirtualStability = isParavirtualStability
      unsafe slots[cpu].frequency = proof.frequency
      unsafe slots[cpu].firstRound = firstRound
      unsafe slots[cpu].paravirtualCounter = paravirtualCounter
      unsafe slots[cpu].paravirtualSystemTime = paravirtualSystemTime
      // A CPU that has just passed the CPU-online rendezvous is executing
      // and joins future refresh generations immediately. If a clock
      // transition was published while it was being admitted, CPU-online
      // serialization cannot interleave the two operations; the catch-up
      // composition covers a CPU returning after having been withheld.
      unsafe slots[cpu].participatesInRefresh = true
      return nil
    case .noAnswer:
      return recordRefusal(cpu: cpu, state: DeepClockAdmissionSlot.refusedNoAnswer)
    case .outsideBracket:
      return recordRefusal(cpu: cpu, state: DeepClockAdmissionSlot.refusedOutsideBracket)
    case .notAdvancing:
      return recordRefusal(cpu: cpu, state: DeepClockAdmissionSlot.refusedNotAdvancing)
    case .scalePublicationUnreadable:
      return recordRefusal(
        cpu: cpu, state: DeepClockAdmissionSlot.refusedScalePublicationUnreadable)
    case .hostMachineUnstable:
      return recordRefusal(cpu: cpu, state: DeepClockAdmissionSlot.refusedHostMachineUnstable)
    case .roundsExhausted:
      return .unmeasurable
    case .invalidFrequency:
      return .foreignEpoch
    }
  }

  private func recordRefusal(cpu: Int, state: UInt8) -> DeepClockAdmissionRecordRefusal? {
    guard unsafe slots[cpu].state != DeepClockAdmissionSlot.admittedState
    else { return .alreadyAdmitted }
    unsafe slots[cpu].state = state
    unsafe slots[cpu].isEpochDefinition = false
    unsafe slots[cpu].isParavirtualStability = false
    unsafe slots[cpu].frequency = frequency
    unsafe slots[cpu].firstRound = 0
    unsafe slots[cpu].paravirtualCounter = 0
    unsafe slots[cpu].paravirtualSystemTime = 0
    unsafe slots[cpu].participatesInRefresh = false
    return nil
  }

  /// One CPU's exact admission state: `.unproven` while no admission has
  /// concluded, the refusal state otherwise, and `.admittedState` only with
  /// the full proof available from `proof(forCPU:)`. Out-of-range CPUs are
  /// reported as nil rather than unproven: no slot exists, so no state is
  /// meaningful.
  @_semantics("tarwin.context.any")
  public func state(forCPU cpu: Int) -> UInt8? {
    guard slotInRange(cpu) else { return nil }
    return unsafe slots[cpu].state
  }

  /// The epoch-membership proof for one admitted CPU, reconstructed from
  /// the exact recorded evidence. Nil for an unproven, refused or
  /// out-of-range CPU. Clock-refresh composition uses this to select
  /// refresh targets: a CPU without a proof does not share the epoch, so
  /// its lane and comparator cannot be repaired against the machine clock
  /// and it must never appear in a rendezvous target list.
  @_semantics("tarwin.context.any")
  public func proof(forCPU cpu: Int) -> DeepCounterEpochProof? {
    guard slotInRange(cpu), unsafe slots[cpu].state == DeepClockAdmissionSlot.admittedState
    else { return nil }
    let slot = unsafe slots[cpu]
    let evidence: DeepCounterEpochEvidence
    if slot.isEpochDefinition {
      evidence = .clockDefinition
    } else if slot.isParavirtualStability {
      evidence = .paravirtualStability(
        counter: slot.paravirtualCounter, systemTime: slot.paravirtualSystemTime)
    } else {
      evidence = .rendezvous(firstRound: slot.firstRound)
    }
    return DeepCounterEpochProof(cpu: cpu, frequency: slot.frequency, evidence: evidence)
  }

  /// The CPUs whose clock membership is proven, written into caller-provided
  /// output storage in increasing CPU order. The result carries both the
  /// written count and the complete admitted count; when the output cannot
  /// hold every admitted CPU, truncation is exact evidence rather than a
  /// partial scan presented as complete. Cost is one pass over the table,
  /// which is the machine's CPU count: selecting refresh targets is
  /// inherently a per-machine operation and is never on a per-timer hot path.
  @_semantics("tarwin.context.any")
  public func admittedCPUs(into output: UnsafeMutableBufferPointer<Int>)
    -> DeepClockAdmissionSelection
  {
    var written = 0
    var admitted = 0
    let count = unsafe slots.count
    for cpu in 0..<count {
      guard unsafe slots[cpu].state == DeepClockAdmissionSlot.admittedState else { continue }
      admitted &+= 1
      guard written < output.count else { continue }
      unsafe output[written] = cpu
      written &+= 1
    }
    return DeepClockAdmissionSelection(written: written, admitted: admitted)
  }

  /// One CPU's exact participation in future machine clock-refresh captures.
  /// This is deliberately a different question from `proof(forCPU:)`: the
  /// proof is epoch membership evidence, while participation says whether the
  /// CPU is currently executing lane repair and therefore may owe a future
  /// rendezvous acknowledgment.
  @_semantics("tarwin.context.any")
  public func refreshParticipation(forCPU cpu: Int) -> DeepClockRefreshParticipation {
    guard slotInRange(cpu) else { return .outOfRange }
    guard unsafe slots[cpu].state == DeepClockAdmissionSlot.admittedState else { return .unproven }
    return unsafe slots[cpu].participatesInRefresh ? .participating : .withheld
  }

  /// Withhold an admitted CPU from future machine clock-refresh captures.
  /// The CPU-offline transition calls this only after the target has handled
  /// or been removed from every already-active generation by the offline
  /// serialization. Withholding is prospective only: it never cancels a
  /// ticket captured before this operation, because rewriting an active
  /// generation would destroy the exact acknowledgment evidence remote CPUs
  /// may already be serving.
  ///
  /// Epoch membership is not erased. When the CPU returns, use
  /// `deepAdmitRefreshedClockCPU` rather than a bare participation mutation:
  /// that composition first refreshes the CPU's lane from the current clock
  /// and only then makes future machine transitions target it.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func withholdRefreshParticipant(cpu: Int) -> DeepClockRefreshWithholding {
    guard slotInRange(cpu) else { return .cpuOutOfRange }
    guard unsafe slots[cpu].state == DeepClockAdmissionSlot.admittedState else { return .unproven }
    guard unsafe slots[cpu].participatesInRefresh else { return .alreadyWithheld }
    unsafe slots[cpu].participatesInRefresh = false
    return .withheld
  }

  /// Admit a proven CPU back into future refresh captures after its lane has
  /// already been refreshed. Internal construction keeps the ordering
  /// structural: package clients cannot set this bit without the catch-up
  /// composition in `ClockTransitions.swift`.
  @_semantics("tarwin.context.any")
  func admitRefreshParticipant(cpu: Int) -> DeepClockRefreshAdmissionMutation? {
    guard slotInRange(cpu), unsafe slots[cpu].state == DeepClockAdmissionSlot.admittedState
    else { return nil }
    let mutation = DeepClockRefreshAdmissionMutation(
      previouslyParticipating: unsafe slots[cpu].participatesInRefresh)
    unsafe slots[cpu].participatesInRefresh = true
    return mutation
  }

  /// The admitted CPUs that currently participate in machine clock refresh,
  /// written in increasing CPU order. This is the target ownership input of
  /// epoch-driven clock transitions. Unmeasured and refused CPUs are absent
  /// because they do not share the epoch; withheld CPUs are absent because
  /// they cannot execute lane repair while offline, not because their epoch
  /// proof disappeared.
  @_semantics("tarwin.context.any")
  public func refreshParticipantCPUs(into output: UnsafeMutableBufferPointer<Int>)
    -> DeepClockRefreshParticipantSelection
  {
    var written = 0
    var participants = 0
    let count = unsafe slots.count
    for cpu in 0..<count {
      let slot = unsafe slots[cpu]
      guard slot.state == DeepClockAdmissionSlot.admittedState, slot.participatesInRefresh
      else { continue }
      participants &+= 1
      guard written < output.count else { continue }
      unsafe output[written] = cpu
      written &+= 1
    }
    return DeepClockRefreshParticipantSelection(written: written, participants: participants)
  }
}

/// Admit one secondary CPU and record the exact outcome in the machine
/// table as one operation. This is the preferred composition: the evidence
/// cannot be produced without being recorded, so the machine never holds a
/// CPU whose admission concluded but was never accounted. Recording refusal
/// is returned beside the outcome rather than replacing it — the admission
/// evidence exists whether or not the table accepted it, and the two
/// failures mean different things.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepAdmitSecondaryClockCPU(
  into table: borrowing DeepMachineClockAdmission, cpu: Int,
  exchange: borrowing CounterExchange, sequencer: inout DeepCounterRoundSequencer,
  counter: () -> UInt64, waiting: () -> Bool
) -> (outcome: DeepClockAdmissionOutcome, recording: DeepClockAdmissionRecordRefusal?) {
  let outcome = deepAdmitSecondaryClockCPU(
    cpu: cpu, frequency: table.frequency, exchange: exchange, sequencer: &sequencer,
    counter: counter, waiting: waiting)
  return (outcome, table.record(cpu: cpu, outcome: outcome))
}
