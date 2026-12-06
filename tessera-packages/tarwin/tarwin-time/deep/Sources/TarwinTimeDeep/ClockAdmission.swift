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
  /// Whether the rendezvous was the evidence (secondary) or the epoch
  /// definition was (boot CPU). Zero when no admission concluded.
  public fileprivate(set) var state: UInt8
  /// Whether the recorded membership or refusal came from the epoch-
  /// defining boot CPU. Meaningful only beside `admittedState`.
  public fileprivate(set) var isEpochDefinition: Bool
  /// The frequency the concluded admission was measured in.
  public fileprivate(set) var frequency: UInt64
  /// The first round of the rendezvous that admitted the CPU. Zero when the
  /// CPU is not admitted or was admitted by epoch definition.
  public fileprivate(set) var firstRound: UInt64

  @_semantics("tarwin.context.any")
  public init() {
    state = 0
    isEpochDefinition = false
    frequency = 0
    firstRound = 0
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
      guard proof.frequency == frequency else { return .foreignEpoch }
      guard unsafe slots[cpu].state != DeepClockAdmissionSlot.admittedState
      else { return .alreadyAdmitted }
      guard case .rendezvous(let firstRound) = proof.evidence else {
        // Epoch-definition membership enters the table through the binding
        // initializer alone; a rendezvous-less proof here means the caller
        // constructed boot evidence for a non-boot CPU.
        return .foreignEpoch
      }
      unsafe slots[cpu].state = DeepClockAdmissionSlot.admittedState
      unsafe slots[cpu].isEpochDefinition = false
      unsafe slots[cpu].frequency = proof.frequency
      unsafe slots[cpu].firstRound = firstRound
      return nil
    case .noAnswer:
      return recordRefusal(cpu: cpu, state: DeepClockAdmissionSlot.refusedNoAnswer)
    case .outsideBracket:
      return recordRefusal(cpu: cpu, state: DeepClockAdmissionSlot.refusedOutsideBracket)
    case .notAdvancing:
      return recordRefusal(cpu: cpu, state: DeepClockAdmissionSlot.refusedNotAdvancing)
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
    unsafe slots[cpu].frequency = frequency
    unsafe slots[cpu].firstRound = 0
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
    let evidence: DeepCounterEpochEvidence = slot.isEpochDefinition
      ? .clockDefinition : .rendezvous(firstRound: slot.firstRound)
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
