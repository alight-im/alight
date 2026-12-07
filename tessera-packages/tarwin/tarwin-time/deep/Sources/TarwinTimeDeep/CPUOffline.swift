import TarwinTime

// Section 17.2 makes deadline ownership per CPU, while CPU offline must not
// cancel and re-arm those deadlines as a side effect. The lower lane type
// already moves individual timers exactly, but exact movement alone is not
// the machine operation: a caller could disarm nothing, migrate into a CPU
// outside the clock epoch, discover a full destination after destructive
// export had begun, leave external projections on the offline lane, or
// withhold clock-refresh participation before knowing whether evacuation
// succeeded. This file owns the two-phase package boundary. The source CPU
// first produces quiesce evidence by disarming its own comparator; the
// destination CPU then validates epoch participation and complete migration
// capacity before any timer moves, runs external-owner evacuation in the
// same serialization, programs its comparator, and only then withholds the
// source from future clock refreshes.

/// Proof that one CPU's deep timer lane reached the quiesced state CPU
/// offline requires. The token can be constructed only by
/// `deepQuiesceTimerLaneForCPUOffline`; it binds the admitted CPU, the clock
/// epoch frequency and the lane's kernel-private identities to the comparator
/// disarm evidence. It is ordering evidence, not execution-placement proof:
/// as with clock admission, the CPU-hotplug serializer remains responsible
/// for running the operation on the named CPU.
public struct DeepTimerLaneOfflineQuiesceProof: Equatable, Sendable {
  /// CPU whose lane and architectural comparator were quiesced.
  public let cpu: Int
  /// Counter-epoch frequency in which the CPU was admitted.
  public let frequency: UInt64
  /// Identities of the lane that was quiesced.
  public let identities: DeepTimerLaneIdentities
  /// Whether the lane believed hardware had a comparator program to cancel.
  /// False is not failure: an already idle one-shot comparator is the same
  /// safe offline state.
  public let comparatorDisarmed: Bool

  fileprivate init(
    cpu: Int, frequency: UInt64, identities: DeepTimerLaneIdentities,
    comparatorDisarmed: Bool
  ) {
    self.cpu = cpu
    self.frequency = frequency
    self.identities = identities
    self.comparatorDisarmed = comparatorDisarmed
  }
}

/// Outcome of the source-CPU half of CPU-offline timer evacuation.
public enum DeepTimerLaneOfflineQuiesceOutcome: Equatable, Sendable {
  /// The CPU is epoch-proven and its lane comparator has been disarmed.
  case quiesced(DeepTimerLaneOfflineQuiesceProof)
  /// The CPU identity lies outside the machine admission table.
  case cpuOutOfRange
  /// The CPU has no proof of membership in this counter epoch. Its lane is
  /// not part of the machine clock and cannot be evacuated as though it were.
  case unproven
}

/// Evidence of a complete CPU-offline timer evacuation. `moved` counts the
/// lane-owned Monotonic and Boot timers whose keys were written to the
/// caller's migration output. External-owner evidence remains with the
/// owner-specific closure; this package-level evidence covers the lane, the
/// comparator and machine clock participation.
public struct DeepCPUOfflineTimerEvacuation: Equatable, Sendable {
  public let moved: Int
  /// Whether quiescing the source cancelled a previously armed compare.
  public let sourceComparatorDisarmed: Bool
  /// Destination comparator state after the whole migration and external
  /// evacuation completed.
  public let destinationComparator: DeepTicklessUpdate
  /// Exact participation mutation for the source CPU. `.withheld` is the
  /// first offline transition; `.alreadyWithheld` is exact continuation
  /// evidence when the offline sequence is retried after an earlier partial
  /// machine failure.
  public let withholding: DeepClockRefreshWithholding

  @_semantics("tarwin.context.any")
  public init(
    moved: Int, sourceComparatorDisarmed: Bool,
    destinationComparator: DeepTicklessUpdate,
    withholding: DeepClockRefreshWithholding
  ) {
    self.moved = moved
    self.sourceComparatorDisarmed = sourceComparatorDisarmed
    self.destinationComparator = destinationComparator
    self.withholding = withholding
  }
}

/// Outcome of the destination-CPU half of CPU-offline timer evacuation.
/// Every refusal before migration is pre-mutation exact. Refusals after
/// movement carry the moved count and the comparator repair performed in the
/// same serialized operation; they are machine-offline failures, never lost
/// timer ownership. The migration output always contains the key evidence
/// for every timer counted as moved.
public enum DeepCPUOfflineTimerEvacuationOutcome: Equatable, Sendable {
  /// Every lane-owned timer moved, every external owner completed its
  /// evacuation, the destination comparator was repaired, and the source CPU
  /// was withheld from future clock-refresh captures.
  case complete(DeepCPUOfflineTimerEvacuation)
  /// The quiesce proof was made for different lane identities than the
  /// source passed to evacuation. Nothing was mutated.
  case proofLaneMismatch
  /// The quiesce proof belongs to a different counter-epoch frequency than
  /// the machine admission table. Nothing was mutated.
  case proofForeignEpoch
  /// The source CPU identity lies outside the admission table.
  case sourceCPUOutOfRange
  /// The source CPU has no epoch membership proof.
  case sourceCPUUnproven
  /// The destination CPU identity lies outside the admission table.
  case destinationCPUOutOfRange
  /// The destination CPU has no epoch membership proof.
  case destinationCPUUnproven
  /// The destination is admitted but withheld from clock refresh, so it is
  /// not currently executing the lane repair ownership that live timers need.
  case destinationCPUUnavailable
  /// Source and destination are the same CPU. Migration is ownership
  /// transfer, not a copy within one lane.
  case sameCPU
  /// Caller output cannot hold evidence for every currently live lane-owned
  /// timer. Nothing was mutated; supply storage for the exact required count.
  case outputTooSmall(required: Int, available: Int)
  /// Destination queues cannot accept the complete source occupancy because
  /// of clock binding, free slots, generation space or wake capability.
  /// Nothing was mutated.
  case destinationCannotAccept
  /// An external deadline owner could not prove complete evacuation capacity
  /// or registration compatibility before migration. Nothing was mutated;
  /// CPU offline must not discover that refusal after lane-owned export has
  /// begun because the external owner's timers are equally owned deadline
  /// state.
  case externalPreflightRefused
  /// The time-page owner could not supply the kernel clock snapshot.
  case snapshotUnavailable
  /// Queue migration refused after preflight. This is internal state
  /// corruption evidence rather than ordinary capacity failure; moved key
  /// evidence remains exact and the destination comparator was still repaired.
  case migrationRefused(moved: Int, remaining: Int, comparator: DeepTicklessUpdate)
  /// Migration stopped without moving every timer even though the output had
  /// the exact occupancy capacity required before mutation. As above, the
  /// partial key evidence is exact and the comparator was repaired.
  case incompleteMigration(moved: Int, remaining: Int, comparator: DeepTicklessUpdate)
  /// Lane-owned migration completed but an external deadline owner refused or
  /// failed its part of evacuation. The moved lane timers remain correctly
  /// owned by the destination, the comparator was repaired, and the source is
  /// still a refresh participant because CPU offline cannot complete.
  case externalEvacuationRefused(moved: Int, comparator: DeepTicklessUpdate)
  /// Migration and external evacuation completed but participation mutation
  /// failed, indicating broken CPU-hotplug serialization or a foreign table.
  case withholdingRefused(
    moved: Int, comparator: DeepTicklessUpdate,
    refusal: DeepClockRefreshWithholding)
}

/// External deadline-owner preflight for CPU-offline evacuation. The closure
/// runs after CPU, output and lane-owned destination validation but before
/// the first destructive export. It must prove, without mutating either lane
/// or any owner queue, that every external deadline source on the source lane
/// can be migrated or withdrawn completely. False refuses CPU offline before
/// ownership movement begins.
///
/// The closure receives the same source/destination lane pair that evacuation
/// will use so registration keys can be validated against their exact centers.
/// It runs inside the evacuation serialization and therefore must be bounded
/// and nonblocking.
@available(macOS 15, *)
public typealias DeepCPUOfflineExternalPreflight =
  (borrowing DeepTimerLane, borrowing DeepTimerLane) -> Bool

/// External deadline-owner half of CPU-offline evacuation. The closure runs
/// after the lane-owned Monotonic/Boot migration and before the destination
/// comparator repair. It receives the source and destination lanes, the exact
/// kernel clock snapshot and counter sample used by the whole operation, and
/// must migrate or withdraw every external registration it owns on the
/// source lane. True means every such owner completed; false refuses CPU
/// offline without hiding the already exact lane-migration evidence.
///
/// UTC queues, scheduler sleep sources and accounting projections use this
/// hook because `DeepTimerLane` cannot know which object owns a registered
/// center source. The closure executes inside the same serialization as the
/// rest of evacuation, so its owner-specific mutations must use forms valid
/// in that context.
@available(macOS 15, *)
public typealias DeepCPUOfflineExternalEvacuation =
  (inout DeepTimerLane, inout DeepTimerLane, SystemClocks, UInt64) -> Bool

/// Quiesce one epoch-proven CPU's timer lane for CPU offline. Execute on the
/// CPU named `cpu` under the hotplug serialization that also prevents new
/// arming and clock-transition capture. The operation validates epoch
/// membership, disarms the lane's architectural comparator and returns proof
/// bound to the lane identities. It does not migrate or withdraw timers:
/// destructive ownership movement happens only after the destination has
/// proved it can accept the complete lane.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepQuiesceTimerLaneForCPUOffline<Hardware: DeepDeadlineTimerHardware>(
  cpu: Int, admission: borrowing DeepMachineClockAdmission,
  lane: inout DeepTimerLane, hardware: inout Hardware
) -> DeepTimerLaneOfflineQuiesceOutcome {
  switch admission.refreshParticipation(forCPU: cpu) {
  case .outOfRange: return .cpuOutOfRange
  case .unproven: return .unproven
  case .participating, .withheld: break
  }
  let disarmed = lane.disarmComparator(hardware: &hardware)
  return .quiesced(DeepTimerLaneOfflineQuiesceProof(
    cpu: cpu, frequency: admission.frequency, identities: lane.identities,
    comparatorDisarmed: disarmed))
}

// Invariant: `output` is fully writable and the lanes are distinct, pinned
// and serialized together. The caller executes on the destination CPU while
// the source CPU remains quiesced under hotplug serialization.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe private func deepEvacuateOfflineTimerLaneImpl<Hardware: DeepDeadlineTimerHardware>(
  proof: DeepTimerLaneOfflineQuiesceProof,
  source: inout DeepTimerLane, destination: inout DeepTimerLane,
  admission: borrowing DeepMachineClockAdmission, destinationCPU: Int,
  clock: borrowing DeepTimePageClock, destinationHardware: inout Hardware,
  output: UnsafeMutableBufferPointer<DeepTimerMigrationEntry>,
  preflightExternal: DeepCPUOfflineExternalPreflight,
  evacuateExternal: DeepCPUOfflineExternalEvacuation
) -> DeepCPUOfflineTimerEvacuationOutcome {
  guard proof.identities == source.identities else { return .proofLaneMismatch }
  guard proof.frequency == admission.frequency else { return .proofForeignEpoch }
  guard proof.cpu != destinationCPU else { return .sameCPU }

  switch admission.refreshParticipation(forCPU: proof.cpu) {
  case .outOfRange: return .sourceCPUOutOfRange
  case .unproven: return .sourceCPUUnproven
  case .participating, .withheld: break
  }
  switch admission.refreshParticipation(forCPU: destinationCPU) {
  case .outOfRange: return .destinationCPUOutOfRange
  case .unproven: return .destinationCPUUnproven
  case .withheld: return .destinationCPUUnavailable
  case .participating: break
  }

  let required = source.timerCount
  guard output.count >= required else {
    return .outputTooSmall(required: required, available: output.count)
  }
  guard destination.canAcceptAllTimersForCPUOffline(from: source) else {
    return .destinationCannotAccept
  }
  guard preflightExternal(source, destination) else { return .externalPreflightRefused }

  let counter = destinationHardware.readCounter()
  let snapshotOutcome = clock.withKernelClocks(counter: counter) { clocks, sample in
    let batch = unsafe destination.migrateTimers(
      from: &source, clock: clocks, counter: sample, into: output)
    var externalComplete = false
    if batch.complete {
      externalComplete = evacuateExternal(&source, &destination, clocks, sample)
    }
    let update = destination.replanComparator(clock: clocks, hardware: &destinationHardware)

    if batch.refused {
      return DeepCPUOfflineTimerEvacuationOutcome.migrationRefused(
        moved: batch.moved, remaining: batch.remaining, comparator: update)
    }
    guard batch.complete else {
      return DeepCPUOfflineTimerEvacuationOutcome.incompleteMigration(
        moved: batch.moved, remaining: batch.remaining, comparator: update)
    }
    guard externalComplete else {
      return DeepCPUOfflineTimerEvacuationOutcome.externalEvacuationRefused(
        moved: batch.moved, comparator: update)
    }

    let withholding = admission.withholdRefreshParticipant(cpu: proof.cpu)
    switch withholding {
    case .withheld, .alreadyWithheld:
      return DeepCPUOfflineTimerEvacuationOutcome.complete(
        DeepCPUOfflineTimerEvacuation(
          moved: batch.moved,
          sourceComparatorDisarmed: proof.comparatorDisarmed,
          destinationComparator: update,
          withholding: withholding))
    case .cpuOutOfRange, .unproven:
      return DeepCPUOfflineTimerEvacuationOutcome.withholdingRefused(
        moved: batch.moved, comparator: update, refusal: withholding)
    }
  }
  guard let outcome = snapshotOutcome else { return .snapshotUnavailable }
  return outcome
}

/// Move every lane-owned timer away from a quiesced offline CPU, join the
/// external-owner evacuation, repair the destination comparator, and only
/// then withhold the source CPU from future machine clock refreshes. Execute
/// on the destination CPU; its architectural comparator is programmed here.
/// The source CPU must already have produced `proof` on its own CPU, and the
/// hotplug serializer must keep it quiesced for the whole operation.
///
/// `output.count` must be at least the source lane's live timer count. This
/// is deliberately stronger than the lower-level bounded batch contract: CPU
/// offline is not complete until ownership transfer is complete, and making
/// the whole remap evidence visible in one caller-provided buffer prevents a
/// small batch buffer from turning into ambiguous owner state after partial
/// movement. Lane-owned capacity, generation, wake-capability and
/// clock-binding validation happens before the first destructive export, and
/// `preflightExternal` then proves the same complete-evacuation fact for
/// owner-specific UTC, scheduler or accounting sources. No timer ownership is
/// exported when either half cannot be proven.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe public func deepEvacuateOfflineTimerLane<Hardware: DeepDeadlineTimerHardware>(
  proof: DeepTimerLaneOfflineQuiesceProof,
  source: inout DeepTimerLane, destination: inout DeepTimerLane,
  admission: borrowing DeepMachineClockAdmission, destinationCPU: Int,
  clock: borrowing DeepTimePageClock, destinationHardware: inout Hardware,
  output: UnsafeMutableBufferPointer<DeepTimerMigrationEntry>,
  preflightExternal: DeepCPUOfflineExternalPreflight = { _, _ in true },
  evacuateExternal: DeepCPUOfflineExternalEvacuation = { _, _, _, _ in true }
) -> DeepCPUOfflineTimerEvacuationOutcome {
  unsafe deepEvacuateOfflineTimerLaneImpl(
    proof: proof, source: &source, destination: &destination,
    admission: admission, destinationCPU: destinationCPU,
    clock: clock, destinationHardware: &destinationHardware,
    output: output, preflightExternal: preflightExternal,
    evacuateExternal: evacuateExternal)
}

/// Interrupt-safe form of `deepEvacuateOfflineTimerLane`. The caller's mask
/// is taken before the first hardware or lane mutation and the exact token is
/// restored after migration, external evacuation, comparator repair and the
/// participation mutation, including on every refusal. CPU hotplug remains
/// the cross-CPU serialization; this form closes same-CPU thread/interrupt
/// interference on the destination.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe public func deepEvacuateOfflineTimerLaneInterrupts<Hardware: DeepDeadlineTimerHardware>(
  proof: DeepTimerLaneOfflineQuiesceProof,
  source: inout DeepTimerLane, destination: inout DeepTimerLane,
  admission: borrowing DeepMachineClockAdmission, destinationCPU: Int,
  clock: borrowing DeepTimePageClock, destinationHardware: inout Hardware,
  output: UnsafeMutableBufferPointer<DeepTimerMigrationEntry>,
  preflightExternal: DeepCPUOfflineExternalPreflight = { _, _ in true },
  evacuateExternal: DeepCPUOfflineExternalEvacuation = { _, _, _, _ in true },
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepCPUOfflineTimerEvacuationOutcome {
  let ticket = mask()
  defer { restore(ticket) }
  return unsafe deepEvacuateOfflineTimerLaneImpl(
    proof: proof, source: &source, destination: &destination,
    admission: admission, destinationCPU: destinationCPU,
    clock: clock, destinationHardware: &destinationHardware,
    output: output, preflightExternal: preflightExternal,
    evacuateExternal: evacuateExternal)
}
