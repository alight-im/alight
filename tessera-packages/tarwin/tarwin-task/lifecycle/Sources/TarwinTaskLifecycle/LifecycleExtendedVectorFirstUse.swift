import TarwinArchAarch64
import TarwinArchX64
import TarwinSched
import TarwinTaskCore

/// Result of composing one lazy extended-vector first-use trap across the
/// task execution registry and the CPU scheduler. The two owners are
/// deliberately separate: the scheduler owns the migration/switch mask and
/// machine enable, while the execution registry owns exact thread-generation
/// truth. This outcome preserves their agreement or disagreement rather than
/// collapsing both into a Boolean.
public enum LifecycleExtendedVectorFirstUseOutcome: Equatable, Sendable {
  /// The scheduler machine enabled the unit and this exact thread generation
  /// recorded its first use. The associated value preserves whether the
  /// architectural first-use mechanism was XFD; the trapped instruction is
  /// executed again after the machine frame returns toward user execution.
  case enabled(ExtendedFirstUse)
  /// Both owners already contained the unit. This was not a first use: the
  /// machine was not enabled again and neither mask changed. The distinct
  /// outcome lets the trap boundary apply its architecture policy for
  /// idempotent or contradictory trap evidence instead of repeating the
  /// storage allocation and enable edge.
  case alreadyEnabled
  /// The scheduler machine could not give the thread the unit (for example
  /// its pinned lazy-state storage was unavailable). Neither owner changed
  /// its mask.
  case refused
  /// Scheduler CPU evidence says the named thread is not the executing user
  /// thread. Neither owner changed its mask.
  case notRunning
  /// The token, scheduler thread koid, ISA or execution state cannot be the
  /// evidence of one user first-use trap. No scheduler or registry mutation
  /// was attempted.
  case invalidExecutionEvidence
  /// The scheduler and execution-registry ownership truths diverged, or the
  /// machine enable succeeded and exact-generation recording then failed.
  /// Correct composition never produces this case; it must fail closed
  /// rather than normalize one owner's mask into the other after the fact.
  case inconsistentMachineState
}

/// Comparison of the two owners' lazy-save masks immediately before a
/// dispatch or migration proof. `ThreadRuntimeState` and the scheduler's
/// migration state are separate authoritative copies by design; this outcome
/// makes their comparison explicit instead of letting either owner silently
/// become the mask used for every purpose.
public enum LifecycleExtendedVectorSwitchMaskAgreement: Equatable, Sendable {
  /// Both masks contain exactly the same SVE, SME and AMX ownership bits.
  case consistent
  /// The scheduler has no lazy-vector row for a thread whose execution
  /// registry generation is still live. Correct dispatch composition therefore
  /// cannot use the pair as migration evidence.
  case notScheduled
  /// Both owners know the thread but their unit ownership differs, or the
  /// scheduler mask contains ownership outside the architectural units the
  /// task runtime can represent.
  case inconsistentMachineState
  /// The execution token does not name a live execution generation whose
  /// lazy-save ownership the scheduler may still carry.
  case invalidExecutionEvidence
}

extension ProcessExecutionLifecycle {
  /// Compare the exact generation's task-owned lazy save ownership with the
  /// scheduler-owned mask used for context switch and migration. This is an
  /// ownership comparison, not dispatch authority: a created-not-started
  /// generation consistently has an empty mask, and a blocked or
  /// kill-stopping generation still owns the mask its earlier user execution
  /// created. The translation is explicit even though the two packages currently assign
  /// the same bit positions: neither enum's raw layout is evidence for the
  /// other owner. `nil` scheduler input is distinct from a zero mask because
  /// zero is meaningful ownership state for a scheduled thread that has never
  /// used an extended unit.
  @_semantics("tarwin.context.any")
  public func extendedVectorSwitchMaskAgreement(
    of token: ThreadExecutionToken,
    schedulerMask: UInt8?
  ) -> LifecycleExtendedVectorSwitchMaskAgreement {
    guard let snapshot = threadSnapshot(of: token),
      snapshot.phase == .suspended || snapshot.phase == .running || snapshot.phase == .stopping,
      let sve = usesExtendedVector(.sve, of: token),
      let sme = usesExtendedVector(.sme, of: token),
      let amx = usesExtendedVector(.amx, of: token)
    else { return .invalidExecutionEvidence }

    var taskMask: UInt8 = 0
    if sve { taskMask |= TarwinSched.ExtendedVectorUnit.sve.bit }
    if sme { taskMask |= TarwinSched.ExtendedVectorUnit.sme.bit }
    if amx { taskMask |= TarwinSched.ExtendedVectorUnit.amx.bit }
    guard let schedulerMask else { return .notScheduled }
    return schedulerMask == taskMask ? .consistent : .inconsistentMachineState
  }

  /// Validate one scheduler migration snapshot against the exact execution
  /// generation before the snapshot is exported. The migration value is
  /// scheduler-owned run-queue state, but its lazy mask is user-execution
  /// ownership of this thread generation rather than transferable queue
  /// metadata. A snapshot naming a different thread identity or a different
  /// job is invalid evidence here even if its mask happens to compare equal;
  /// equality of the mask alone is never proof of migration ownership.
  @_semantics("tarwin.context.any")
  public func extendedVectorMigrationAgreement(
    of token: ThreadExecutionToken,
    migration: BootstrapCPU.Migration
  ) -> LifecycleExtendedVectorSwitchMaskAgreement {
    guard migration.thread == token.id, migration.job == job
    else { return .invalidExecutionEvidence }
    return extendedVectorSwitchMaskAgreement(
      of: token, schedulerMask: migration.extendedVectorSaveMask)
  }

  /// Shared exact-generation/scheduler composition. The scheduler edge runs
  /// first because it is the only edge that can refuse before mutation for
  /// lack of machine storage. Once it reports `.enabled`, execution-registry
  /// recording is expected to be infallible for the already proved running
  /// generation; anything else is machine-composition corruption, not a
  /// user-space outcome.
  ///
  /// The scheduler closure must be the current CPU's serialized first-use
  /// edge (normally `KernelScheduler.extendedVectorFirstUse`, which takes
  /// the run-queue lock and timestamp itself) and must not reenter this
  /// lifecycle object. `threadKoid` is the scheduler's identity
  /// for the same thread generation as `token`; passing independent values
  /// that merely happen to agree at runtime is outside the contract.
  // Invariant: the scheduler closure is non-escaping at the call site and
  // runs with the CPU lane serialization required by SchedulerHeart.
  @_semantics("tarwin.context.any")
  private mutating func extendedVectorFirstUse(
    taskUnit: TarwinTaskCore.ExtendedVectorUnit,
    schedulerUnit: TarwinSched.ExtendedVectorUnit,
    isa: TaskISA,
    of token: ThreadExecutionToken,
    threadKoid: UInt64,
    scheduler: (TarwinSched.ExtendedVectorUnit, UInt64) -> SchedulerExtendedVectorTrap
  ) -> LifecycleExtendedVectorFirstUseOutcome {
    guard token.id == threadKoid,
      let snapshot = threadSnapshot(of: token),
      snapshot.isa == isa,
      snapshot.phase == .running,
      snapshot.visibleState == .running,
      let alreadyUsed = usesExtendedVector(taskUnit, of: token)
    else { return .invalidExecutionEvidence }

    switch scheduler(schedulerUnit, threadKoid) {
    case .enabled:
      guard !alreadyUsed,
        let firstUse = firstUse(taskUnit, of: token)
      else { return .inconsistentMachineState }
      switch firstUse {
      case .trapOnceAndEnable, .trapOnceAndEnableXFD:
        return .enabled(firstUse)
      case .alreadyEnabled, .unsupported:
        return .inconsistentMachineState
      }
    case .alreadyEnabled:
      return alreadyUsed ? .alreadyEnabled : .inconsistentMachineState
    case .refused:
      return alreadyUsed ? .inconsistentMachineState : .refused
    case .notRunning:
      return .notRunning
    }
  }

  /// Compose one aarch64 SVE or SME first-use trap for the exact thread
  /// generation executing on the current CPU. The architecture dispatcher's
  /// trap evidence selects the unit; this boundary never infers a unit from
  /// a syndrome a second time. A successful result means the scheduler
  /// machine enabled the architectural unit before the execution registry
  /// recorded permanent ownership, so migration and later switches carry one
  /// consistent lazy-save mask.
  @_semantics("tarwin.context.any")
  public mutating func aarch64ExtendedVectorFirstUse(
    _ trap: ArmExtendedVectorTrap,
    of token: ThreadExecutionToken,
    threadKoid: UInt64,
    scheduler: (TarwinSched.ExtendedVectorUnit, UInt64) -> SchedulerExtendedVectorTrap
  ) -> LifecycleExtendedVectorFirstUseOutcome {
    let taskUnit: TarwinTaskCore.ExtendedVectorUnit
    let schedulerUnit: TarwinSched.ExtendedVectorUnit
    switch trap {
    case .sve:
      taskUnit = .sve
      schedulerUnit = .sve
    case .sme:
      taskUnit = .sme
      schedulerUnit = .sme
    }
    return extendedVectorFirstUse(
      taskUnit: taskUnit,
      schedulerUnit: schedulerUnit,
      isa: .aarch64,
      of: token,
      threadKoid: threadKoid,
      scheduler: scheduler)
  }

  /// Compose one x64 AMX first-use XFD trap for the exact thread generation
  /// executing on the current CPU. The machine-enable/storage half is the
  /// scheduler edge; the execution registry records permanent ownership only
  /// after that edge succeeds, and the result preserves the XFD form of the
  /// first use for the trap boundary.
  @_semantics("tarwin.context.any")
  public mutating func x64ExtendedVectorFirstUse(
    _ trap: X64ExtendedVectorTrap,
    of token: ThreadExecutionToken,
    threadKoid: UInt64,
    scheduler: (TarwinSched.ExtendedVectorUnit, UInt64) -> SchedulerExtendedVectorTrap
  ) -> LifecycleExtendedVectorFirstUseOutcome {
    let taskUnit: TarwinTaskCore.ExtendedVectorUnit
    let schedulerUnit: TarwinSched.ExtendedVectorUnit
    switch trap {
    case .amx:
      taskUnit = .amx
      schedulerUnit = .amx
    }
    return extendedVectorFirstUse(
      taskUnit: taskUnit,
      schedulerUnit: schedulerUnit,
      isa: .x64,
      of: token,
      threadKoid: threadKoid,
      scheduler: scheduler)
  }

  /// Consume the aarch64 trap-entry composition's exact classification and
  /// run the lazy-vector ownership edge only when that evidence is an SVE or
  /// SME first-use trap. Nil means the classified trap is independent work —
  /// a system call, interrupt, memory fault, probe, copy fixup, user fault
  /// or kernel outcome — and no scheduler/lifecycle ownership query was made.
  /// Keeping this boundary after trap composition preserves the architecture
  /// package's memory-fault and frame-evidence precedence: a vector unit is
  /// never inferred from a scalar syndrome a second time, and malformed frame
  /// evidence cannot become machine-enable authority here.
  @_semantics("tarwin.context.any")
  public mutating func aarch64ExtendedVectorFirstUse(
    classified outcome: LifecycleArchitectureTrapComposition.Aarch64Outcome,
    of token: ThreadExecutionToken,
    threadKoid: UInt64,
    scheduler: (TarwinSched.ExtendedVectorUnit, UInt64) -> SchedulerExtendedVectorTrap
  ) -> LifecycleExtendedVectorFirstUseOutcome? {
    guard case .enableExtendedVector(let trap) = outcome else { return nil }
    return aarch64ExtendedVectorFirstUse(
      trap, of: token, threadKoid: threadKoid, scheduler: scheduler)
  }

  /// Consume the x64 trap-entry composition's exact classification and run
  /// the AMX/XFD ownership edge only for its extended-vector case. As on
  /// aarch64, nil is not a vector refusal: it means the trap was classified
  /// as independent architecture or user-exception evidence.
  @_semantics("tarwin.context.any")
  public mutating func x64ExtendedVectorFirstUse(
    classified outcome: LifecycleArchitectureTrapComposition.X64Outcome,
    of token: ThreadExecutionToken,
    threadKoid: UInt64,
    scheduler: (TarwinSched.ExtendedVectorUnit, UInt64) -> SchedulerExtendedVectorTrap
  ) -> LifecycleExtendedVectorFirstUseOutcome? {
    guard case .enableExtendedVector(let trap) = outcome else { return nil }
    return x64ExtendedVectorFirstUse(
      trap, of: token, threadKoid: threadKoid, scheduler: scheduler)
  }
}
