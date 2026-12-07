import TarwinTime

// Section 17.1 boot on a section 23.7 x64 paravirtual machine: starting the
// kernel clock from registered lane evidence rather than calibration. The
// architectural clock-start composition measures a counter whose frequency
// is unknown; a paravirtual guest must not calibrate at all, because the
// host's scaling record is exact rational evidence and the synthetic
// one-nanosecond counter is already the machine's clock domain. This file
// joins the lane/wall-clock ownership of `ParavirtualClockLanes` with the
// deep boot-clock currency: registration evidence enters as bound memory,
// and the result carries the same `SystemClocks` plus counter-domain facts
// every downstream composition (time page, tickless lanes, comparator
// adapter) consumes. Exact failure outcomes are preserved instead of the
// bootstrap's nil, because a boot that cannot read time must know whether
// the evidence was missing, per-CPU only, torn or corrupt.

/// The paravirtual machine's boot clock in the synthetic one-nanosecond
/// counter domain. `originCounter` is the synthetic word of the exact
/// scale/counter snapshot the clock epoch starts at, so time spent in boot
/// before the start never enters the published epoch. `lane` keeps the CPU
/// ownership of the scaling record beside the clock: later comparator and
/// refresh compositions must consume time through the same registered memory
/// the start proved, not through an independently supplied record pointer.
public struct DeepParavirtualClockStart {
  /// The synthetic counter frequency; one tick is one nanosecond.
  public let frequency: UInt64
  /// Counter period in nanoseconds. The synthetic tick is exactly one
  /// nanosecond, so the resolution introduces no rounding at all.
  public let resolution: UInt64
  /// The synthetic counter word at the proven origin snapshot.
  public let originCounter: UInt64
  /// The kernel clock state bootstrapped at `originCounter`.
  public let clocks: SystemClocks
  /// The exact unchanged-scale snapshot the epoch starts at.
  public let snapshot: ParavirtualCounterSnapshot
  /// The boot virtual CPU's registered scaling-record lane.
  public let lane: X64ParavirtualClockLane
  /// Whether authorized UTC evidence was installed at the same snapshot.
  public let utcSeeded: Bool

  /// Construct the start evidence. Construction revalidates the invariants
  /// the composition relies on: the snapshot must be machine-stable, the
  /// synthetic origin word must be representable and the clock must accept
  /// the exact synthetic domain. This is not a second validation pass over
  /// caller-supplied pieces; it is what makes a start impossible to assemble
  /// from a per-CPU sample or an unrepresentable counter by hand.
  @_semantics("tarwin.context.any")
  public init?(
    snapshot: ParavirtualCounterSnapshot, lane: X64ParavirtualClockLane, utc: UInt64?
  ) {
    guard snapshot.machineStable,
      let originCounter = ParavirtualSyntheticClock.syntheticCounter(
        forSystemTime: snapshot.systemTime),
      let clocks = SystemClocks(
        frequency: ParavirtualSyntheticClock.frequency, counter: originCounter, utc: utc)
    else { return nil }
    frequency = ParavirtualSyntheticClock.frequency
    resolution = 1
    self.originCounter = originCounter
    self.clocks = clocks
    self.snapshot = snapshot
    self.lane = lane
    utcSeeded = utc != nil
  }
}

/// Why paravirtual clock evidence did not become the kernel clock. Every
/// case is pre-publication: no clock state exists before the start succeeds,
/// so a failure changes nothing and the exact reason decides whether the
/// caller retries (a torn read is transient) or refuses the machine (a
/// per-CPU-only clock can never be machine evidence).
public enum DeepParavirtualClockStartFailure: Error, Equatable, Sendable {
  /// The hypervisor evidence does not prove the paravirtual clock feature.
  case noClockEvidence
  /// The unchanged-scale rendezvous failed: a torn copy, a scale replaced
  /// across the counter sample or a backwards architectural counter.
  case scaleUnreadable
  /// The sample is consistent but lacks either stability bit, so it is
  /// evidence only for the virtual CPU that read it and cannot define one
  /// machine clock.
  case machineUnstable
  /// The host's system time is the one value the synthetic domain cannot
  /// represent, because every valid synthetic word is system time plus one.
  case counterUnrepresentable
  /// The bound wall-clock record is unpublished, mid-update or corrupt.
  /// This is exact refusal rather than a silent UTC-absent boot: when the
  /// composition expected wall-clock evidence, dropping it would pair a
  /// correct Monotonic/Boot epoch with a missing wall clock the machine was
  /// registered to have.
  case wallClockUnreadable
  /// The wall-clock base plus the snapshot system time overflowed.
  case utcEvidenceOverflow
  /// The synthetic clock domain itself was refused. No valid paravirtual
  /// snapshot can reach this case; it exists so refusal stays total if the
  /// clock invariant is ever tightened.
  case clockInvalid
}

/// Sample the boot lane and construct the kernel clock in one serialized
/// rendezvous. Exactly two architectural counter samples are taken, both
/// inside the lane's unchanged-scale proof; no later independent sample is
/// paired with the origin. Use this form when the machine boots UTC-absent
/// by intention — the time service steps UTC through the Clock resource
/// later — rather than because wall-clock evidence was lost.
@_semantics("tarwin.context.any")
public func deepParavirtualClockStart(
  lane: X64ParavirtualClockLane, hypervisor: ParavirtualHypervisor?,
  counter: () -> UInt64, barrier: () -> Void
) -> Result<DeepParavirtualClockStart, DeepParavirtualClockStartFailure> {
  guard hypervisor?.clock == true else { return .failure(.noClockEvidence) }
  guard let snapshot = lane.snapshot(hypervisor: hypervisor, counter: counter, barrier: barrier)
  else { return .failure(.scaleUnreadable) }
  guard snapshot.machineStable else { return .failure(.machineUnstable) }
  guard ParavirtualSyntheticClock.syntheticCounter(forSystemTime: snapshot.systemTime) != nil
  else { return .failure(.counterUnrepresentable) }
  guard let start = DeepParavirtualClockStart(snapshot: snapshot, lane: lane, utc: nil)
  else { return .failure(.clockInvalid) }
  return .success(start)
}

/// Sample the boot lane, read UTC evidence from the bound wall-clock record
/// at exactly that snapshot and construct the UTC-bearing kernel clock. The
/// wall-clock binding must be the registration's own record: passing memory
/// other than the host publication the boot lane was registered beside would
/// pair the clock origin with foreign UTC evidence. The seed and the clock
/// origin name the same counter instant by construction, so no correction
/// for elapsed boot time is invented anywhere in the composition.
@_semantics("tarwin.context.any")
public func deepParavirtualClockStart(
  lane: X64ParavirtualClockLane, wallClock: X64ParavirtualWallClockBinding,
  hypervisor: ParavirtualHypervisor?,
  counter: () -> UInt64, barrier: () -> Void
) -> Result<DeepParavirtualClockStart, DeepParavirtualClockStartFailure> {
  guard hypervisor?.clock == true else { return .failure(.noClockEvidence) }
  guard let snapshot = lane.snapshot(hypervisor: hypervisor, counter: counter, barrier: barrier)
  else { return .failure(.scaleUnreadable) }
  guard snapshot.machineStable else { return .failure(.machineUnstable) }
  guard ParavirtualSyntheticClock.syntheticCounter(forSystemTime: snapshot.systemTime) != nil
  else { return .failure(.counterUnrepresentable) }
  guard let wallSample = wallClock.read(barrier: barrier)
  else { return .failure(.wallClockUnreadable) }
  guard let seed = ParavirtualUTCSeed(wallClock: wallSample, snapshot: snapshot)
  else { return .failure(.utcEvidenceOverflow) }
  guard let start = DeepParavirtualClockStart(snapshot: snapshot, lane: lane, utc: seed.utc)
  else { return .failure(.clockInvalid) }
  return .success(start)
}

/// Start the kernel clock directly from the complete boot-CPU registration
/// binding. This is the preferred boot composition: the wall publication and
/// scaling lane enter as one ownership result, so the clock cannot be
/// assembled from one registration's wall record and another's scaling
/// record. Evidence ordering inside is unchanged: the scale/counter
/// rendezvous completes before the wall record is read, and the wall sample
/// is composed against that exact snapshot.
@_semantics("tarwin.context.any")
public func deepParavirtualBootClockStart(
  binding: X64ParavirtualClockBinding, hypervisor: ParavirtualHypervisor?,
  counter: () -> UInt64, barrier: () -> Void
) -> Result<DeepParavirtualClockStart, DeepParavirtualClockStartFailure> {
  deepParavirtualClockStart(
    lane: binding.lane, wallClock: binding.wallClock, hypervisor: hypervisor,
    counter: counter, barrier: barrier)
}

/// Why a secondary virtual CPU's lane did or did not join the machine clock.
/// `.admitted` carries the lane's proven snapshot as the admission evidence.
public enum DeepParavirtualAdmissionOutcome: Equatable, Sendable {
  case admitted(ParavirtualCounterSnapshot)
  case noClockEvidence
  case scaleUnreadable
  case machineUnstable
}

/// Admit one secondary virtual CPU to the paravirtual machine clock. The
/// architectural admission rendezvous compares raw counter samples because
/// independent oscillators have no shared epoch until measured; on a
/// paravirtual machine the raw counters of different virtual CPUs are
/// host-controlled values with no oscillator meaning at all, so the
/// rendezvous must not be run on them. The host's own stability contract is
/// the epoch evidence instead: the stable-clock feature and the record's
/// stable-counter bit together prove that every lane's scaling record
/// converts to the same system-time epoch. Admission therefore requires a
/// machine-stable snapshot through the secondary CPU's own lane — per-CPU
/// evidence cannot be promoted by the boot CPU's stability, and a CPU whose
/// record is torn or replaced mid-sample is not admitted. Comparator
/// ownership is unchanged: the lane remains CPU-local and cross-CPU timer
/// mutation still uses the remote-kick evidence.
@_semantics("tarwin.context.any")
public func deepParavirtualAdmitSecondary(
  lane: X64ParavirtualClockLane, hypervisor: ParavirtualHypervisor?,
  counter: () -> UInt64, barrier: () -> Void
) -> DeepParavirtualAdmissionOutcome {
  guard hypervisor?.clock == true else { return .noClockEvidence }
  guard let snapshot = lane.snapshot(hypervisor: hypervisor, counter: counter, barrier: barrier)
  else { return .scaleUnreadable }
  guard snapshot.machineStable else { return .machineUnstable }
  return .admitted(snapshot)
}

/// Admit one secondary virtual CPU and record successful membership in the
/// machine clock-epoch table as one operation. This is the paravirtual form
/// of the joined bare-metal admission composition: epoch-driven clock
/// refresh consumes the same table on every machine, while the evidence that
/// creates membership remains architecture-correct. No raw-counter rendezvous
/// is run across virtual CPUs.
///
/// Failure outcomes are returned exactly. Missing clock evidence is machine
/// construction evidence and writes no per-CPU state; a torn scaling copy and
/// missing machine stability are recorded as distinct refused CPU evidence
/// because both were measured through this vCPU's own lane. Successful
/// admission is stable membership in the epoch and must be impossible to
/// lose, so the table recording result is returned beside every measured
/// outcome. `.cpuOutOfRange` means the lane's vCPU identity does not fit the
/// table's dense index space; `.foreignEpoch` means the table is not the
/// synthetic one-nanosecond clock epoch this proof belongs to.
@_semantics("tarwin.context.any")
public func deepParavirtualAdmitSecondary(
  into table: borrowing DeepMachineClockAdmission,
  lane: X64ParavirtualClockLane, hypervisor: ParavirtualHypervisor?,
  counter: () -> UInt64, barrier: () -> Void
) -> (outcome: DeepParavirtualAdmissionOutcome, recording: DeepClockAdmissionRecordRefusal?) {
  let outcome = deepParavirtualAdmitSecondary(
    lane: lane, hypervisor: hypervisor, counter: counter, barrier: barrier)
  if outcome == .noClockEvidence {
    // Missing clock-feature evidence is construction evidence for the whole
    // machine, not measurement evidence about this vCPU. There is no exact
    // per-CPU refusal to write.
    return (outcome, nil)
  }
  guard let cpu = Int(exactly: lane.cpu) else { return (outcome, .cpuOutOfRange) }
  let recordingOutcome: DeepClockAdmissionOutcome
  switch outcome {
  case .admitted(let snapshot):
    guard let proof = DeepCounterEpochProof.paravirtual(
      cpu: cpu, frequency: ParavirtualSyntheticClock.frequency, snapshot: snapshot)
    else { return (.machineUnstable, nil) }
    recordingOutcome = .admitted(proof)
  case .scaleUnreadable:
    recordingOutcome = .scalePublicationUnreadable
  case .machineUnstable:
    recordingOutcome = .hostMachineUnstable
  case .noClockEvidence:
    return (outcome, nil)
  }
  return (outcome, table.record(cpu: cpu, outcome: recordingOutcome))
}
