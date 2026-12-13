/// Admission of one additional thread to a live process. Job policy,
/// fixed backing capacity, machine-state consistency and process death all
/// have distinct outcomes because their owning remediation is different.
public enum ProcessExecutionAdmissionOutcome: Equatable, Sendable {
  case admitted(ThreadExecutionToken)
  case processTerminated
  case jobLimitExceeded
  case qosCeilingExceeded
  case invalidThread
  case invalidQoS
  case inconsistentMachineState
  case duplicateIdentifier
  case capacityExhausted
  /// The memory owner did not prove the user-supplied guarded stack mapping
  /// or writable thread-control storage. Nothing was consumed.
  case unownedMemory
}

/// Result of the immediate `Thread.spawn` composition. Unlike bare
/// create-then-start, success is atomic from the caller's perspective: either
/// the admitted generation crosses its first-start edge in the same operation,
/// or that generation is rolled back before the refusal becomes visible.
/// `spawnedButSuspended` is still successful creation because the process-wide
/// suspension level is an independent user-dispatch veto, not evidence that
/// the thread failed to start.
public enum ProcessExecutionSpawnOutcome: Equatable, Sendable {
  case spawned(ThreadExecutionToken, MachineContextRestoreContract)
  case spawnedButSuspended(ThreadExecutionToken)
  case processTerminated
  case jobLimitExceeded
  case qosCeilingExceeded
  case invalidThread
  case invalidQoS
  case inconsistentMachineState
  case duplicateIdentifier
  case capacityExhausted
  /// The memory owner did not prove the user-supplied guarded stack mapping
  /// or writable thread-control storage before membership was consumed.
  case unownedMemory
  /// Object/handle publication refused after execution admission but before
  /// first start. The never-started generation was rolled back, so the user
  /// cannot observe a thread whose object authority is missing.
  case publicationRefused
  /// The target-CPU or machine-state proof did not admit the first start.
  /// The newly admitted generation was rolled back and no process member was
  /// consumed, so the caller cannot observe a half-spawned suspended thread.
  case startRefused
  /// The start failure itself was rolled back inconsistently. This is
  /// machine-integrity evidence rather than user input: the generation had
  /// not run, so creation rollback is the exact inverse edge.
  case inconsistentRollback
}

/// Outcome of replacing requested QoS as one execution/scheduler
/// transaction. Validation refusals mean the scheduler mutation was never
/// entered. `mutationRefused` carries the scheduler's own evidence after the
/// generationed execution value was staged and then restored bit-for-bit;
/// `committed` is the only outcome in which either owner's new class remains
/// visible. `inconsistentExecutionState` is machine-integrity evidence rather
/// than user input: exact-generation validation and compensation cannot fail
/// in a correct serialized composition.
public enum ProcessQoSTransactionOutcome<Result> {
  case committed(result: Result, qos: UInt8)
  case mutationRefused(Result)
  case invalidQoS
  case qosCeilingExceeded
  case notEntitled
  case missingRealtimeReservation
  case realtimeOwned
  case processTerminated
  case invalidToken
  case badState
  case inconsistentJobMembership
  case inconsistentExecutionState
}

/// Outcome of replacing relative priority and requested slice as one
/// execution/scheduler transaction. Validation refusals mean the scheduler
/// mutation was never entered. `mutationRefused` carries the scheduler's own
/// evidence after execution state was staged and then restored bit-for-bit;
/// `committed` is the only outcome in which either owner's new state remains
/// visible. `inconsistentExecutionState` is machine-integrity evidence rather
/// than user input: the serialized generation validation and compensation
/// edges cannot fail in a correct composition.
public enum ProcessSchedulingTransactionOutcome<Result> {
  case committed(result: Result, contract: ThreadSchedulingContract)
  case mutationRefused(Result)
  case invalidScheduling(ThreadSchedulingIssue)
  case processTerminated
  case invalidToken
  case badState
  case inconsistentExecutionState
}

/// First-start outcome for a thread owned by a process execution lifecycle.
/// A terminated process can never gain a newly runnable thread, even if the
/// execution slot itself is still suspended while teardown is pending.
public enum ProcessExecutionStartOutcome: Equatable, Sendable {
  case started(MachineContextRestoreContract)
  /// The thread did make its created-to-runnable transition, but the process
  /// suspension level was already set, so no machine-restore proof is handed
  /// out for immediate dispatch. Once resume clears the level the scheduler
  /// reacquires proof through `restoreContract` at the dispatch boundary.
  case startedButSuspended
  case processTerminated
  case invalidToken
  case badState
}

/// Result of changing the process-wide suspension level. The Manage-right
/// check is explicit input because this package owns execution truth rather
/// than handle rights; the object/syscall boundary must prove that right
/// before requesting the transition. Repeating the current level is exact
/// success but not a new edge.
public enum ProcessSuspensionControlOutcome: Equatable, Sendable {
  case suspended
  case resumed
  case alreadySuspended
  case alreadyResumed
  case unauthorized
  case processTerminated
}

/// The process state exposed to execution information owners. The raw values
/// match LibTessera `ProcessInfo.state`. A process that has a death claimant
/// but whose ordered termination effects have not all committed is still
/// transitional execution and therefore reports running; only completion of
/// observer and job-accounting publication is the terminated public edge.
public enum ProcessExecutionVisibleState: UInt8, Equatable, Sendable {
  case created = 0
  case running = 1
  case suspended = 2
  case terminated = 3
}

/// The termination-reason values of version-one LibTessera `ProcessInfo`.
/// These are public object-information values rather than the richer internal
/// first-claimant enumeration: both voluntary process exit and the final
/// thread's exit are `.exited`, and jetsam is exposed as `.outOfMemory`.
public enum ProcessInformationTerminationReason: UInt8, Equatable, Sendable {
  case exited = 0
  case killed = 1
  case crashed = 2
  case jobKilled = 3
  case outOfMemory = 4
}

/// One consistent semantic snapshot behind LibTessera `ProcessInfo`.
/// Identity, state, exit code, CPU time and live-thread population are derived
/// from this execution owner. Handle count is the object owner's latest exact
/// publication; resident and mapped bytes are the memory owner's latest exact
/// publication. Those two publication edges are level state rather than
/// independently reconstructable copies: every mutation of the owning table
/// or address space must publish its new count before the information record
/// is read as current.
public struct ProcessInformation: Equatable, Sendable {
  public let processId: UInt64
  public let jobId: UInt64
  public let appId: UInt64
  public let state: ProcessExecutionVisibleState
  /// Whether the Launcher made this the application main process. This is
  /// immutable identity evidence from the Startup message, not execution state.
  public let isMain: Bool
  /// Zero while live. Once a death claimant wins this is exactly that first
  /// claimant's terminal code and cannot be rewritten by a later claimant.
  public let exitCode: Int64
  /// Boottime instant at which process creation was admitted.
  public let startTime: UInt64
  /// Cumulative CPU nanoseconds charged to every generation of the process.
  public let cpuTime: UInt64
  /// Execution slots that have not ended. Stopping members still count because
  /// they remain threads with live machine state; ended slots awaiting
  /// machine-resource teardown do not.
  public let threadCount: UInt32
  /// Current handle-table population as published by the object owner.
  public let handleCount: UInt32
  /// Current resident and mapped memory as published by the memory owner.
  public let residentBytes: UInt64
  public let mappedBytes: UInt64
  /// nil while the process is live. The version-one wire format encodes this
  /// absence as zero because its zero value is also `.exited`; readers use
  /// `state` to decide whether the reason field is meaningful.
  public let terminationReason: ProcessInformationTerminationReason?

  public init(
    processId: UInt64, jobId: UInt64, appId: UInt64,
    state: ProcessExecutionVisibleState, isMain: Bool, exitCode: Int64,
    startTime: UInt64, cpuTime: UInt64, threadCount: UInt32, handleCount: UInt32,
    residentBytes: UInt64, mappedBytes: UInt64,
    terminationReason: ProcessInformationTerminationReason?
  ) {
    self.processId = processId
    self.jobId = jobId
    self.appId = appId
    self.state = state
    self.isMain = isMain
    self.exitCode = exitCode
    self.startTime = startTime
    self.cpuTime = cpuTime
    self.threadCount = threadCount
    self.handleCount = handleCount
    self.residentBytes = residentBytes
    self.mappedBytes = mappedBytes
    self.terminationReason = terminationReason
  }
}

/// End of one thread execution slot. `termination` is present only when this
/// end also made the process's last live thread disappear and therefore won
/// the process death claim as `.lastThreadExited`; when a process-exit, kill,
/// crash, job-kill or jetsam claim already exists, the thread end is only
/// quiescence evidence for that earlier claim.
public enum ProcessExecutionThreadEndOutcome: Equatable, Sendable {
  case ended(processEmpty: Bool, termination: ProcessTerminationEffects?)
  case invalidToken
  case badState
  /// The resource summary names a job other than the immutable job this
  /// process execution lifecycle was constructed for. Accepting it would
  /// publish process-death accounting to the wrong job.
  case inconsistentProcessMembership
  case alreadyStopping
  case alreadyEnded
  /// The two fixed owners diverged. This outcome is machine-integrity
  /// evidence rather than a user error: every public mutation of the
  /// composition is serialized through one owner and should keep the counts
  /// exact, so reaching it means memory corruption or a contract violation by
  /// the composition itself.
  case inconsistentThreadAccounting
  /// The execution end succeeded but the matching realtime-reservation
  /// release could not be debited from the job. This is composition
  /// corruption, never user input: a reservation admitted through this
  /// lifecycle must still be present in the job-side aggregate at that end.
  case inconsistentRealtimeAccounting
}

/// Result of accepting kill authority for one thread of the process. As in
/// the underlying execution registry, a running thread owes a safe-point
/// completion unless architecture or freeze evidence proves it is already
/// committed to that boundary; a still-suspended thread can end inside the
/// request because it never executed a user instruction.
public enum ProcessExecutionStopRequestOutcome: Equatable, Sendable {
  case stopRequested
  case stoppedBeforeStart(processEmpty: Bool, termination: ProcessTerminationEffects?)
  case stoppedAtSafePoint(processEmpty: Bool, termination: ProcessTerminationEffects?)
  /// The resource summary names another job. No stop end is allowed to turn
  /// that input into death accounting for the wrong job.
  case inconsistentProcessMembership
  case alreadyStopping
  case alreadyEnded
  case invalidToken
  case inconsistentThreadAccounting
  /// As with thread end, this means the execution and job reservation
  /// ledgers diverged after a stop that ended immediately at a safe point.
  case inconsistentRealtimeAccounting
}

/// Result of the public `Thread.kill` operation. Unlike the lower-level stop
/// request used by process termination, direct kill is accepted exactly once
/// and only for a started generation: a created-not-started, already-stopping,
/// ended or process-exiting member is bad state and is not mutated. A running
/// generation either owes one machine safe point or, when architecture/freeze
/// evidence already proves that boundary, ends inside the request.
public enum ProcessExecutionDirectKillOutcome: Equatable, Sendable {
  case stopRequested
  case stoppedAtSafePoint(processEmpty: Bool, termination: ProcessTerminationEffects?)
  case badState
  case invalidToken
  /// The resource summary names another job. No direct kill is allowed to
  /// turn that input into death accounting for the wrong job.
  case inconsistentProcessMembership
  case inconsistentThreadAccounting
  /// The execution and job reservation ledgers diverged after a stop that
  /// ended immediately at a safe point. This is machine-integrity evidence,
  /// never user input.
  case inconsistentRealtimeAccounting
}

/// Outcome of installing or replacing a deadline reservation through the
/// process lifecycle. Job capacity, caller entitlement, execution state and
/// malformed policy are distinct because they are owned and remediated by
/// different layers. Cluster admission remains the scheduler's separate
/// 90%-of-capacity ledger; a successful result is exact proof that the job
/// half and the generationed execution state were installed atomically.
public enum ProcessRealtimePolicyOutcome: Equatable, Sendable {
  case installed(ThreadRealtimeContract)
  case invalidPolicy
  case notEntitled
  case processTerminated
  case invalidToken
  case badState
  case jobLimitExceeded
  case qosCeilingExceeded
  case inconsistentJobMembership
  case inconsistentRealtimeAccounting
}

/// Outcome of the three-owner realtime admission transaction. The task-side
/// validation cases mean the foreign scheduler mutation was never entered.
/// `mutationRefused` carries the scheduler mutation's result after it ran and
/// explicitly declined commit; the execution registry and job ledger were
/// restored to their exact prior state. `committed` means scheduler state,
/// job accounting and generationed execution state all committed in one
/// serialized edge. No outcome represents a partial success.
public enum ProcessRealtimeTransactionOutcome<Result> {
  case committed(result: Result, contract: ThreadRealtimeContract)
  case mutationRefused(Result)
  case invalidPolicy
  case notEntitled
  case processTerminated
  case invalidToken
  case badState
  case jobLimitExceeded
  case qosCeilingExceeded
  case inconsistentJobMembership
  case inconsistentRealtimeAccounting
}

/// Thermal-pressure revocation of one member's deadline reservation. This is
/// the exact inverse installation edge, not an execution end: the thread
/// survives with its generation and machine state, so success is distinguished
/// from a thread that never held a reservation and from one whose kill/end
/// authority already made the end edge the release owner.
public enum ProcessRealtimeRevocationOutcome: Equatable, Sendable {
  case revoked(reservationPpb: UInt64)
  case invalidToken
  case noReservation
  case badState
  case inconsistentJobMembership
  case inconsistentRealtimeAccounting
}

/// Outcome of thermal realtime withdrawal composed across execution state,
/// the job ledger and the scheduler's reservation owner. As with admission,
/// validation refusals occur before the foreign mutation. A mutation that
/// declines commit restores the exact contract and QoS, while a committed
/// mutation leaves deadline state removed, the thread at UserInteractive and
/// the job ancestry debited in the same serialized edge.
public enum ProcessRealtimeRevocationTransactionOutcome<Result> {
  case committed(result: Result, reservationPpb: UInt64)
  case mutationRefused(Result)
  case invalidToken
  case noReservation
  case badState
  case inconsistentJobMembership
  case inconsistentRealtimeAccounting
}

/// First-cause process-death claim and the member-thread condemnation sweep
/// owed by that claim. The sweep is part of the outcome because termination
/// cannot be considered propagated while any member remains outside the
/// stopping or ended state.
public enum ProcessExecutionTerminationClaim: Equatable, Sendable {
  case claimed(effects: ProcessTerminationEffects, sweep: ThreadStopSweep)
  case alreadyTerminated
  case unauthorized
  case invalidCause
  /// The resource summary or job-kill evidence does not belong to this
  /// process's immutable job membership. This is refused before any thread
  /// is condemned because a wrong attribution cannot be repaired afterward.
  case inconsistentProcessMembership
  /// The death claim and condemnation sweep were accepted, but releasing
  /// reservations of members ended inside that sweep exposed divergent job
  /// accounting. This is machine-integrity evidence rather than a refusal
  /// that can make the process live again.
  case inconsistentRealtimeAccounting
}

/// Commit progress for a terminated process. `awaitingThreadStop` is exact
/// pre-close evidence: user memory and handles remain live execution resources
/// until every running member has reached its safe point, so the mandated
/// effect sequence must not even begin while active threads remain.
public enum ProcessExecutionCommitOutcome: Equatable, Sendable {
  case notTerminated
  case awaitingThreadStop(activeThreads: Int)
  case pending(ProcessTerminationStep)
  case complete
}

/// Admission of scheduler execution beneath both a job CPU ceiling and one
/// exact thread generation. A successful result owns the job reservation that
/// must be settled or cancelled at the execution boundary. Refusals mutate no
/// job window, process total or thread total. `threadNotChargeable` covers a
/// stale generation, an ended or suspended-before-start generation, a blocked
/// generation and per-thread counter overflow; those states all mean the
/// scheduler has no legal running interval to admit.
public enum ProcessCPUAdmissionOutcome: ~Copyable, Sendable {
  case admitted(JobCPUAdmission)
  case invalidRuntime
  case processAccountingOverflow
  case threadNotChargeable
  case inconsistentJobMembership
  case jobWindowBusy
  case jobLimitExceeded
  case jobAccountingOverflow
}

/// Exact settlement of scheduler execution admitted through this process.
/// The job reservation, process cumulative total and exact thread generation
/// counter form one serialized accounting edge. `inconsistentThreadAccounting`
/// is machine-integrity evidence for an impossible post-validation mutation
/// failure, not an ordinary scheduler refusal.
public enum ProcessCPUSettlementOutcome: Equatable, Sendable {
  case settled
  case cancelled
  case invalidRuntime
  case inconsistentJobMembership
  case inconsistentReservation
  case jobAccountingOverflow
  case inconsistentThreadAccounting
}

/// The fixed-storage execution lifecycle of one process. This composition is
/// the owner that makes the package's separate thread and death contracts
/// atomic to each other: thread creation simultaneously reserves execution
/// backing and process membership, every pre-claim thread end debits exactly
/// one live member, the last such debit publishes `.lastThreadExited`, and an
/// external process death claim withdraws the remaining membership while it
/// condemns every active member before termination effects may commit.
///
/// The type deliberately does not own object handles, user memory or scheduler
/// queues. Those owners consume the death effects and machine-restore evidence
/// while this owner keeps the exact execution-state ordering that connects
/// them. Storage remains the caller-pinned per-process backing used by
/// `ProcessThreadRegistry`; no operation allocates or scans another process.
public struct ProcessExecutionLifecycle: ~Copyable {
  private var threads: ProcessThreadRegistry
  private var termination: ProcessTerminationContract

  /// Process-wide synchronous-exception lane, zero when absent. Rights and
  /// endpoint lifetime belong to the object and IPC owners; this lifecycle
  /// owns only the lane's attachment to the live process. The lane is erased
  /// by the same first-death-claim edge that condemns the process, so a route
  /// after termination cannot treat the dead process as a handler owner.
  public private(set) var processExceptionChannel: UInt64 = 0

  /// Process-wide suspension level. This is control-flow evidence only: it
  /// prevents new user dispatch while it is set, but it neither ends threads
  /// nor rewinds kernel work already in flight. The level is deliberately one
  /// process-owned bit rather than per-thread copies, so suspension and resume
  /// are constant-time however many threads the process holds.
  public private(set) var isSuspended: Bool

  /// Whether any member has crossed the created-to-runnable edge. Process
  /// information uses this to distinguish a never-started created process
  /// from one that has run even if its current thread population is blocked
  /// or being torn down.
  private var startedUserThread = false

  /// Cumulative CPU nanoseconds consumed by every generation of this process,
  /// including generations that have ended or already retired. This process
  /// total is advanced only by the same successful edge that charges a thread
  /// generation, so object information cannot diverge from scheduler evidence
  /// or lose time when fixed thread backing is reused.
  private var processCPUTime: UInt64 = 0

  /// Immutable validated launch state for this exact process. Keeping it in
  /// the execution owner prevents one lifecycle from composing machine state
  /// for a different process or ISA at each start/restore edge. The object
  /// handles and resources named by the contract remain owned elsewhere.
  public let launch: ProcessLaunchContract

  /// Immutable process/job membership used by policy admission. Job-tree
  /// object lifetime and ancestor accounting remain in `JobTable`; this value
  /// is only the exact job identity whose per-process width limits thread
  /// creation here.
  public let job: UInt64

  /// The never-reused kernel object identity of this exact process. This is
  /// deliberately not the Launcher-visible `launch.identity.process`: launch
  /// identity is user/service evidence, while system-call composition keys
  /// exact image associations by the object owner's koid. Recording both
  /// immutable facts in the execution owner makes a cross-process composition
  /// input invalid evidence instead of silently dispatching for another
  /// process.
  public let processObjectKoid: UInt64

  /// Immutable Launcher identity and creation-time object information facts.
  /// `isMain` is read from the validated launch identity itself rather than a
  /// separate constructor bit that could diverge from it.
  public var isMain: Bool { launch.identity.isMain }
  public let startTime: UInt64

  /// Latest exact object-owner and memory-owner publications. A process is
  /// created with precisely one handle, its bootstrap channel; startup handles
  /// travel in the channel's Startup message and are not preinstalled. Memory
  /// starts at the loaded image's exact initial publication.
  private var publishedHandleCount: UInt32 = 1
  private var publishedResidentBytes: UInt64
  private var publishedMappedBytes: UInt64
  /// Effect-commit facts used to keep object information exact even when the
  /// owning object and memory systems do not publish a final zero themselves.
  private var informationHandlesClosed = false
  private var informationMemoryReleased = false

  /// Token of the main thread admitted when the process execution object was
  /// created. It is generationed like every other token and becomes invalid
  /// only through retirement, never through reuse of its integer identifier.
  public let mainThread: ThreadExecutionToken

  /// Machine evidence of optional extended-vector units shared by every
  /// thread of this process. The main thread establishes the mask at creation;
  /// later members must carry identical evidence because process placement,
  /// not thread preference, determines which units can be saved and executed.
  public let extendedVectorUnits: ExtendedVectorUnits

  /// Create the process execution owner together with its suspended main
  /// thread. `threadStorage` is pinned for the life of this value and is not
  /// used elsewhere. Creation is atomic at this boundary: either the main
  /// thread is valid execution state and the process has one live member, or
  /// initialization fails before a process object can be published.
  ///
  /// `processObjectKoid` is the object owner's nonzero never-reused process
  /// koid, not the Launcher-visible process identity recorded in `launch`.
  /// It is immutable for the same reason as the launch contract: composition
  /// must be unable to slide this execution owner onto another process after
  /// admission.
  ///
  /// `jobs` is read in the same construction edge because the first thread
  /// is not exempt from job policy. The job must be live and nonterminal,
  /// inherited launch denial must permit the process, the launch contract's
  /// entitlements must fit every ancestor ceiling, and the launch contract's
  /// immutable initial main-thread QoS must fit the inherited QoS ceiling before fixed execution backing or process
  /// membership can be published. Job population and memory charging remain
  /// the task-space/job-owner admission edge; this constructor is the exact
  /// execution proof that edge must compose with. The immutable launch
  /// contract's SUSPENDED decision is launch control state, not a thread
  /// phase: the main thread remains a valid suspended execution member, but
  /// no user-dispatch restore proof is issued until a later Manage-authorized
  /// process resume. `startTime` is
  /// the Boottime creation instant and the initial memory values are the
  /// memory owner's exact loaded-image publication; all three are required
  /// inputs because a process object cannot be published with invented
  /// identity or accounting.
  @unsafe public init?(
    threadStorage: UnsafeMutableBufferPointer<ThreadExecutionSlot>,
    launch: ProcessLaunchContract,
    job: UInt64,
    processObjectKoid: UInt64,
    jobs: borrowing JobTable,
    startTime: UInt64,
    initialResidentBytes: UInt64,
    initialMappedBytes: UInt64,
    mainThreadID: UInt64,
    mainThreadContract: ThreadCreateContract,
    mainThreadRuntime: ThreadRuntimeState
  ) {
    guard job != 0, processObjectKoid != 0,
      jobs.contains(job), !jobs.isTerminal(job), jobs.allowsProcessLaunch(in: job),
      jobs.allowsEntitlements(in: job, entitlements: launch.entitlements),
      jobs.allowsQoS(in: job, qos: launch.initialMainThreadQoS),
      mainThreadContract.isa == launch.isa,
      mainThreadRuntime.isa == launch.isa
    else { return nil }
    var registry = ProcessThreadRegistry(storage: threadStorage)
    guard case .admitted(let token) = registry.admit(
      id: mainThreadID, contract: mainThreadContract, runtime: mainThreadRuntime,
      qos: launch.initialMainThreadQoS),
      let termination = ProcessTerminationContract(
        process: launch.identity.process, initialThreads: 1)
    else { return nil }
    threads = consume registry
    self.termination = termination
    self.launch = launch
    self.job = job
    self.processObjectKoid = processObjectKoid
    extendedVectorUnits = mainThreadRuntime.availableUnits
    self.startTime = startTime
    publishedResidentBytes = initialResidentBytes
    publishedMappedBytes = initialMappedBytes
    isSuspended = launch.startSuspended
    mainThread = token
  }

  /// Number of threads that have not reached the ended state. Threads in
  /// `stopping` are still active because user memory and machine state remain
  /// live until their safe point completes.
  public var activeThreadCount: Int { threads.activeCount }

  /// Number of ended execution slots still occupying fixed backing while
  /// machine-resource teardown is pending.
  public var endedThreadCount: Int { threads.endedCount }

  /// Whether any process death claimant has already won. The winner is
  /// inspectable through `terminationEffects`; later claimants are refused.
  public var isTerminated: Bool { termination.isTerminated }

  /// The first and only process death effects, if termination has been
  /// claimed. Deferred thread safe-point completion does not replace or edit
  /// this value.
  public var terminationEffects: ProcessTerminationEffects? { termination.termination }

  /// The exact execution truth behind LibTessera `ProcessInfo.state` at this
  /// package boundary. Suspension is visible only while the process is still
  /// otherwise live: after a death claimant wins, transitional stopping and
  /// cleanup report running, and only the completed ordered effect sequence
  /// reports terminated. Object cleanup can use this value directly when its
  /// own effect-commit edge is the same one committed here.
  public var visibleState: ProcessExecutionVisibleState {
    if termination.isTerminated {
      return termination.terminationEffectsCommitted ? .terminated : .running
    }
    if isSuspended { return .suspended }
    return startedUserThread ? .running : .created
  }

  /// Change the process suspension level. Suspend does not scan or mutate
  /// member threads: running members that are already inside the kernel may
  /// finish that kernel work, but no member may be restored to user execution
  /// while the level is set. Resume merely clears that veto; it does not
  /// override a job freeze, terminal job standing, a scheduler block, a kill
  /// safe point or process death. Authorization input is deliberately part of
  /// the transition so an unprivileged caller cannot even repeat-probe the
  /// control edge through this owner.
  @discardableResult
  public mutating func setSuspended(
    _ suspended: Bool, authorizedWithManage: Bool
  ) -> ProcessSuspensionControlOutcome {
    guard authorizedWithManage else { return .unauthorized }
    guard !termination.isTerminated else { return .processTerminated }
    guard isSuspended != suspended else {
      return suspended ? .alreadySuspended : .alreadyResumed
    }
    isSuspended = suspended
    return suspended ? .suspended : .resumed
  }

  /// Suspend user dispatch process-wide with Manage authority.
  @discardableResult
  public mutating func suspend(authorizedWithManage: Bool) -> ProcessSuspensionControlOutcome {
    setSuspended(true, authorizedWithManage: authorizedWithManage)
  }

  /// Clear the process-wide user-dispatch veto with Manage authority. Other
  /// independent holds remain owned by job freeze, terminal job state,
  /// scheduler blocking and termination.
  @discardableResult
  public mutating func resume(authorizedWithManage: Bool) -> ProcessSuspensionControlOutcome {
    setSuspended(false, authorizedWithManage: authorizedWithManage)
  }

  /// Thread membership counted by process termination. This is exact positive
  /// evidence for tests and diagnostics; mutation remains internal to the
  /// composition so the count cannot diverge from the execution registry.
  public var liveThreadCount: UInt32 { termination.liveThreadCount }

  /// Cumulative process CPU nanoseconds for LibTessera `ProcessInfo`. The
  /// total is monotonic across thread exit, machine-resource teardown and
  /// generationed slot reuse. It includes CPU consumed by condemned members
  /// while they reach their required safe points because that is real CPU
  /// consumption before execution ends.
  public var cpuTime: UInt64 { processCPUTime }

  private var informationTerminationReason: ProcessInformationTerminationReason? {
    guard let reason = termination.termination?.reason else { return nil }
    switch reason {
    case .lastThreadExited, .processExit:
      return .exited
    case .killedWithManage:
      return .killed
    case .crashed:
      return .crashed
    case .jobKilled:
      return .jobKilled
    case .jetsam:
      return .outOfMemory
    }
  }

  /// The complete semantic record behind version-one LibTessera
  /// `ProcessInfo`. Producing it copies only fixed per-process state: it never
  /// scans thread slots, the handle table, memory mappings or job ancestry.
  /// `threadCount` is active execution membership rather than the death
  /// contract's withdrawn live-member accounting, so a condemned process still
  /// truthfully reports its not-yet-ended members while cleanup is running.
  public var information: ProcessInformation {
    ProcessInformation(
      processId: launch.identity.process,
      jobId: job,
      appId: launch.identity.application,
      state: visibleState,
      isMain: isMain,
      exitCode: termination.termination?.exitCode ?? 0,
      startTime: startTime,
      cpuTime: processCPUTime,
      threadCount: UInt32(activeThreadCount),
      handleCount: informationHandlesClosed ? 0 : publishedHandleCount,
      residentBytes: informationMemoryReleased ? 0 : publishedResidentBytes,
      mappedBytes: informationMemoryReleased ? 0 : publishedMappedBytes,
      terminationReason: informationTerminationReason)
  }

  /// Publish the object owner's exact current handle-table population. The
  /// initial value is one because process creation installs exactly the
  /// bootstrap channel. Once the termination close-handles effect has
  /// committed, no later stale publication may resurrect a positive count.
  @discardableResult
  public mutating func publishHandleCount(_ count: UInt32) -> Bool {
    guard !informationHandlesClosed else { return false }
    publishedHandleCount = count
    return true
  }

  /// Publish the memory owner's exact current resident and mapped bytes.
  /// These are independent level-state terms: this execution owner does not
  /// invent a relation between physical residency and virtual mappings. Once
  /// the release-memory effect has committed, no later stale publication may
  /// resurrect memory for the dead process.
  @discardableResult
  public mutating func publishMemoryUse(residentBytes: UInt64, mappedBytes: UInt64) -> Bool {
    guard !informationMemoryReleased else { return false }
    publishedResidentBytes = residentBytes
    publishedMappedBytes = mappedBytes
    return true
  }

  /// Admit a suspended additional thread. The operation is atomic across
  /// three owners represented here: the job policy ceiling is validated, the
  /// process membership count is incremented, and the fixed execution slot is
  /// installed. A registry refusal rolls the membership count back before the
  /// caller observes failure, so a duplicate or malformed thread cannot consume
  /// a process lifetime slot or trip the job's width ceiling later. This entry
  /// point does not prove ownership of user-supplied stack/control memory:
  /// use it only for a fused kernel-created reservation or after the memory
  /// owner has already established that proof; otherwise use
  /// `admitThreadWithMemoryOwnership`.
  public mutating func admitThread(
    id: UInt64,
    contract: ThreadCreateContract,
    runtime: ThreadRuntimeState,
    jobs: inout JobTable,
    qos: UInt8 = 2,
    scheduling: ThreadSchedulingContract = .default
  ) -> ProcessExecutionAdmissionOutcome {
    guard termination.canCreateThread else { return .processTerminated }
    guard contract.isa == launch.isa, runtime.isa == launch.isa,
      runtime.availableUnits == extendedVectorUnits
    else {
      return .inconsistentMachineState
    }
    guard qos <= 5 else { return .invalidQoS }
    // The job ancestry's QoS ceiling is admission policy, not something the
    // execution registry may discover after consuming membership. Validate it
    // in the same serialized edge as width so a refused class leaves every
    // counter untouched.
    guard jobs.allowsQoS(in: job, qos: qos) else { return .qosCeilingExceeded }
    let activeWidth = activeThreadCount >= Int(UInt32.max) ? UInt32.max : UInt32(activeThreadCount)
    guard jobs.canCreateThread(in: job, existingThreadsInProcess: activeWidth) else {
      return .jobLimitExceeded
    }
    guard termination.threadCreated() else { return .processTerminated }
    switch threads.admit(
      id: id, contract: contract, runtime: runtime, qos: qos, scheduling: scheduling
    ) {
    case .admitted(let token):
      return .admitted(token)
    case .invalidThread:
      _ = termination.threadCreationRolledBack()
      return .invalidThread
    case .invalidQoS:
      _ = termination.threadCreationRolledBack()
      return .invalidQoS
    case .inconsistentMachineState:
      _ = termination.threadCreationRolledBack()
      return .inconsistentMachineState
    case .duplicateIdentifier:
      _ = termination.threadCreationRolledBack()
      return .duplicateIdentifier
    case .capacityExhausted:
      _ = termination.threadCreationRolledBack()
      return .capacityExhausted
    }
  }

  /// Admit a suspended thread only after the memory owner proves the exact
  /// user-memory ownership §11.3 requires: `contract`'s user stack is a
  /// readable/writable Memory mapping with its contiguous guard extent, and
  /// the control-block byte lies in writable thread-control storage. Both
  /// predicates are level-state ownership proofs under the caller's memory
  /// serialization; they must not invent ownership after looking at the
  /// execution registry. Validation is deliberately before process membership
  /// and job width are consumed, so a refusal needs no rollback. The existing
  /// unproven entry point remains for fused kernel-created reservations and
  /// machine compositions that have already established the same proof.
  public mutating func admitThreadWithMemoryOwnership(
    id: UInt64,
    contract: ThreadCreateContract,
    runtime: ThreadRuntimeState,
    jobs: inout JobTable,
    qos: UInt8 = 2,
    scheduling: ThreadSchedulingContract = .default,
    memoryOwnsGuardedUserStack: (UInt64, UInt64, UInt64) -> Bool,
    memoryOwnsWritableControlBlock: (UInt64) -> Bool
  ) -> ProcessExecutionAdmissionOutcome {
    guard memoryOwnsGuardedUserStack(
      contract.userStackBase, contract.userStackBytes, contract.userGuardBytes),
      memoryOwnsWritableControlBlock(contract.tcb)
    else { return .unownedMemory }
    return admitThread(
      id: id, contract: contract, runtime: runtime, jobs: &jobs, qos: qos,
      scheduling: scheduling)
  }

  /// Atomically admit and start one user-memory-backed thread after the same
  /// ownership proof. The proof edge occurs before object publication,
  /// membership consumption and first-start composition; as with
  /// `spawnThread`, a later publication or start refusal rolls back the whole
  /// never-started generation rather than exposing a partial spawn.
  public mutating func spawnThreadWithMemoryOwnership(
    id: UInt64,
    contract: ThreadCreateContract,
    runtime: ThreadRuntimeState,
    jobs: inout JobTable,
    qos: UInt8 = 2,
    scheduling: ThreadSchedulingContract = .default,
    cpuIsaFeatures: UInt64 = 0,
    memoryOwnsGuardedUserStack: (UInt64, UInt64, UInt64) -> Bool,
    memoryOwnsWritableControlBlock: (UInt64) -> Bool,
    publishBeforeStart: (ThreadExecutionToken) -> Bool = { _ in true },
    withdrawPublication: (ThreadExecutionToken) -> Void = { _ in }
  ) -> ProcessExecutionSpawnOutcome {
    guard memoryOwnsGuardedUserStack(
      contract.userStackBase, contract.userStackBytes, contract.userGuardBytes),
      memoryOwnsWritableControlBlock(contract.tcb)
    else { return .unownedMemory }
    return spawnThread(
      id: id, contract: contract, runtime: runtime, jobs: &jobs, qos: qos,
      scheduling: scheduling, cpuIsaFeatures: cpuIsaFeatures,
      publishBeforeStart: publishBeforeStart,
      withdrawPublication: withdrawPublication)
  }

  /// Atomically admit and start one thread for the immediate LibTessera
  /// `Thread.spawn` edge. As with `admitThread`, user-supplied memory must
  /// already be proven; callers that have not made that proof use
  /// `spawnThreadWithMemoryOwnership`. `cpuIsaFeatures` is target-CPU evidence chosen by
  /// the scheduler under the process's immutable feature confinement. If the
  /// first-start composition refuses that evidence or any machine-state input,
  /// this method rolls the never-started generation back in the same logical
  /// operation: the public spawn contract has no half-created thread that a
  /// caller must join or kill after a synchronous spawn failure.
  /// `publishBeforeStart` is the object owner's atomic handle/property edge.
  /// It runs after execution admission and before the first-start edge; a
  /// false result means publication did not become complete. `withdrawPublication`
  /// is the exact inverse edge and must tolerate being called for that partial
  /// publication as well as for a complete publication whose first start was
  /// refused; withdrawal is always ordered before execution rollback. A
  /// process suspension veto does not refuse spawn; it only
  /// withholds dispatch proof until the independent Manage-authorized resume
  /// edge.
  public mutating func spawnThread(
    id: UInt64,
    contract: ThreadCreateContract,
    runtime: ThreadRuntimeState,
    jobs: inout JobTable,
    qos: UInt8 = 2,
    scheduling: ThreadSchedulingContract = .default,
    cpuIsaFeatures: UInt64 = 0,
    publishBeforeStart: (ThreadExecutionToken) -> Bool = { _ in true },
    withdrawPublication: (ThreadExecutionToken) -> Void = { _ in }
  ) -> ProcessExecutionSpawnOutcome {
    let token: ThreadExecutionToken
    switch admitThread(
      id: id, contract: contract, runtime: runtime, jobs: &jobs, qos: qos,
      scheduling: scheduling
    ) {
    case .admitted(let admitted):
      token = admitted
    case .processTerminated: return .processTerminated
    case .jobLimitExceeded: return .jobLimitExceeded
    case .qosCeilingExceeded: return .qosCeilingExceeded
    case .invalidThread: return .invalidThread
    case .invalidQoS: return .invalidQoS
    case .inconsistentMachineState: return .inconsistentMachineState
    case .duplicateIdentifier: return .duplicateIdentifier
    case .capacityExhausted: return .capacityExhausted
    case .unownedMemory: return .unownedMemory
    }

    guard publishBeforeStart(token) else {
      withdrawPublication(token)
      switch discardBeforeStart(token, jobs: &jobs) {
      case .ended:
        return .publicationRefused
      case .invalidToken, .badState, .alreadyStopping, .alreadyEnded,
        .inconsistentProcessMembership, .inconsistentThreadAccounting,
        .inconsistentRealtimeAccounting:
        return .inconsistentRollback
      }
    }

    switch startThread(token, cpuIsaFeatures: cpuIsaFeatures) {
    case .started(let restore):
      return .spawned(token, restore)
    case .startedButSuspended:
      return .spawnedButSuspended(token)
    case .processTerminated, .invalidToken, .badState:
      withdrawPublication(token)
      switch discardBeforeStart(token, jobs: &jobs) {
      case .ended:
        return .startRefused
      case .invalidToken, .badState, .alreadyStopping, .alreadyEnded,
        .inconsistentProcessMembership, .inconsistentThreadAccounting,
        .inconsistentRealtimeAccounting:
        return .inconsistentRollback
      }
    }
  }

  /// Compose the kernel half of the LibTessera `Thread.spawn` fast path from
  /// already validated wire options and the memory owner's exact contiguous
  /// reservation. The detached bit and diagnostic name intentionally remain
  /// in `options` for the object/property owner: this execution owner neither
  /// publishes a handle nor copies user bytes a second time, but it does use
  /// the same normalized sizes and QoS class for layout and admission. Invalid
  /// placement or machine evidence fails before membership is consumed; a
  /// first-start refusal is then rolled back by the lower-level atomic spawn.
  public mutating func spawnThread(
    id: UInt64,
    entry: UInt64,
    argument: UInt64,
    regionBase: UInt64,
    options: ThreadSpawnOptionsContract,
    availableUnits: ExtendedVectorUnits,
    jobs: inout JobTable,
    cpuIsaFeatures: UInt64 = 0,
    publishBeforeStart: (ThreadExecutionToken) -> Bool = { _ in true },
    withdrawPublication: (ThreadExecutionToken) -> Void = { _ in }
  ) -> ProcessExecutionSpawnOutcome {
    guard let layout = options.layout(),
      let contract = layout.contract(regionBase: regionBase, entry: entry, argument: argument),
      let runtime = ThreadRuntimeState(
        isa: options.isa, tcb: contract.tcb, availableUnits: availableUnits)
    else { return .invalidThread }
    // The version-one wire options carry no priority or slice fields, so the
    // fused fast path admits with the section 12.2 default scheduling
    // contract; a creation-time replacement remains available through the
    // explicit-contract spawn entry points.
    return spawnThread(
      id: id, contract: contract, runtime: runtime, jobs: &jobs,
      qos: options.qos, cpuIsaFeatures: cpuIsaFeatures,
      publishBeforeStart: publishBeforeStart, withdrawPublication: withdrawPublication)
  }

  /// Start one suspended thread while the process is live. The machine-restore
  /// proof is composed before the runnable edge exactly as in the underlying
  /// execution registry; death first means no new user execution can begin.
  public mutating func startThread(
    _ token: ThreadExecutionToken,
    cpuIsaFeatures: UInt64 = 0
  ) -> ProcessExecutionStartOutcome {
    guard !termination.isTerminated else { return .processTerminated }
    switch threads.start(token, process: launch, cpuIsaFeatures: cpuIsaFeatures) {
    case .started(let restore):
      startedUserThread = true
      // Starting is the lifetime transition, not permission to bypass the
      // process suspension veto. When the veto is already set the scheduler
      // must reacquire restore evidence after resume rather than treating
      // this first-start proof as dispatch authority.
      return isSuspended ? .startedButSuspended : .started(restore)
    case .invalidToken: return .invalidToken
    case .badState: return .badState
    }
  }

  /// Machine-restore evidence for dispatching an exact live thread. Process
  /// suspension is a dynamic veto on this proof: while it is set no member,
  /// including one that was started before the suspend edge, may be restored
  /// to user execution. Terminal job standing, job freeze, blocking and kill
  /// state remain independent vetoes in their own owners; clearing process
  /// suspension never erases them.
  public func restoreContract(
    for token: ThreadExecutionToken,
    cpuIsaFeatures: UInt64 = 0
  ) -> MachineContextRestoreContract? {
    guard !isSuspended else { return nil }
    return threads.restoreContract(
      for: token, process: launch, cpuIsaFeatures: cpuIsaFeatures)
  }

  /// Replace the architectural thread pointer of one exact running member.
  /// The memory-owner closure must prove the whole replacement control-block
  /// extent for the calling runtime; this composition validates execution
  /// identity, lifetime and stack/guard geometry atomically before mutation.
  @discardableResult
  public mutating func replaceThreadPointer(
    of token: ThreadExecutionToken, to newValue: UInt64,
    memoryOwnsWritableControlBlock: (UInt64) -> Bool
  ) -> ThreadPointerReplacementOutcome {
    threads.replaceThreadPointer(
      of: token, to: newValue,
      memoryOwnsWritableControlBlock: memoryOwnsWritableControlBlock)
  }

  /// Diagnostic snapshot of one exact generationed execution token.
  public func threadSnapshot(of token: ThreadExecutionToken) -> ThreadExecutionSnapshot? {
    threads.snapshot(of: token)
  }

  /// Resolve the exact resident generation occupying one stable thread-object
  /// identifier in this process. This is evidence projection for a machine
  /// boundary that already pinned the object: it does not turn a bare user
  /// scalar into a capability, and it does not scan unrelated resident
  /// threads. Nil means no resident generation of this process carries the
  /// object identifier.
  public func threadToken(forObjectID id: UInt64) -> ThreadExecutionToken? {
    threads.token(forObjectID: id)
  }

  /// Whether a memory-owner guard fault names the guarded user-stack mapping
  /// of this exact thread generation. This is execution-geometry evidence,
  /// not a scan of user memory: the immutable creation contract stores the
  /// stack base and the registry validates the token generation before the
  /// comparison. Nil means a stale or foreign token.
  public func isUserStackMappingBase(of token: ThreadExecutionToken, mappingBase: UInt64) -> Bool? {
    threads.isUserStackMappingBase(of: token, mappingBase: mappingBase)
  }

  /// The complete semantic record behind version-one LibTessera
  /// `ThreadInfo` for one exact live generation. The process identifier
  /// comes from immutable launch identity rather than a parallel object-owner
  /// input, while every execution field comes from the generationed registry
  /// snapshot in the same read. A stale or retired token has no information
  /// answer; callers must distinguish that from a valid record for a newer
  /// generation that happens to reuse the integer identifier.
  public func threadInformation(of token: ThreadExecutionToken) -> ThreadInformation? {
    guard let snapshot = threads.snapshot(of: token) else { return nil }
    return ThreadInformation(
      snapshot: snapshot, processId: launch.identity.process)
  }

  /// Install or clear the process-wide exception lane. Zero clears it. A
  /// terminated process is no longer a possible handler owner, so mutation is
  /// refused after the first death claim even while fixed execution backing
  /// remains present for teardown.
  @discardableResult
  public mutating func setProcessExceptionChannel(to channel: UInt64) -> Bool {
    guard !termination.isTerminated else { return false }
    processExceptionChannel = channel
    return true
  }

  /// Install or clear the thread-specific first exception lane for one exact
  /// live generation. Zero clears it. The execution registry refuses stale
  /// tokens and ended threads; this composition additionally refuses mutation
  /// after process death because the whole process has already left the
  /// exception-routing domain.
  @discardableResult
  public mutating func setThreadExceptionChannel(
    of token: ThreadExecutionToken, to channel: UInt64
  ) -> Bool {
    guard !termination.isTerminated else { return false }
    return threads.setExceptionChannel(of: token, to: channel)
  }

  /// The exact thread generation's first exception lane, zero when none is
  /// bound. nil means stale or ended execution identity rather than a live
  /// thread with no lane.
  public func threadExceptionChannel(of token: ThreadExecutionToken) -> UInt64? {
    threads.exceptionChannel(of: token)
  }

  /// Record lazy extended-unit first use through the execution registry.
  /// Death and end-state exclusion remain the registry's machine-state rules.
  public mutating func firstUse(
    _ unit: ExtendedVectorUnit, of token: ThreadExecutionToken
  ) -> ExtendedFirstUse? {
    threads.firstUse(unit, of: token)
  }

  /// Whether the exact generation already owns `unit` in its lazy save
  /// domain, without changing execution state. This query is part of trap
  /// composition: the scheduler owns the migration mask while this registry
  /// owns thread-generation truth, and a first-use boundary must prove the
  /// two agree rather than silently normalizing either one.
  public func usesExtendedVector(
    _ unit: ExtendedVectorUnit, of token: ThreadExecutionToken
  ) -> Bool? {
    threads.usesExtendedVector(unit, of: token)
  }

  /// Mark one exact generation blocked or unblocked at a scheduler wait/wake
  /// boundary. Process death does not erase this evidence while a condemned
  /// thread is still executing toward its safe point: the state remains real
  /// execution truth until the generation ends, after which the registry
  /// itself refuses every further transition.
  @discardableResult
  public mutating func setThreadBlocked(_ blocked: Bool, of token: ThreadExecutionToken) -> Bool {
    threads.setBlocked(blocked, of: token)
  }

  /// Replace one exact generation's requested QoS as a transaction with the
  /// scheduler owner. The public QoS class is live placement state, not a
  /// passive information field: the scheduler must move the thread's exact
  /// run-queue placement from the old class to the new one in the same
  /// cross-owner edge that makes object information and later execution
  /// snapshots report it. This lifecycle validates input, process death,
  /// exact generation state, the inherited job ceiling, class-five
  /// entitlement evidence and deadline-reservation ownership before either
  /// owner mutates, then stages execution truth and invokes
  /// `mutation` exactly once with old and replacement values.
  ///
  /// A declined mutation restores the prior value through a compensation edge
  /// that deliberately bypasses a fresh policy-admission check. That bypass
  /// is required for exactness: job ceilings tighten monotonically, so the
  /// old class of an already admitted thread may be above the current
  /// ceiling, yet a refused scheduler mutation must still return the thread
  /// to the exact state it occupied before the transaction. The mutation runs
  /// beneath the caller's cross-owner serialization, must perform only the
  /// scheduler state change and must not re-enter this lifecycle or job
  /// table. QoS carries no capacity charge, so no job ledger transaction is
  /// needed beyond the ceiling validation above. Deadline ownership is exact:
  /// a lower class cannot replace a live reservation, an entitled class-five
  /// request without one is unsupported rather than a new unreserved realtime
  /// class, and class five with one is a reaffirming scheduler operation whose
  /// old and replacement values are both five.
  public mutating func transactThreadQoS<Result>(
    of token: ThreadExecutionToken,
    qos: UInt8,
    realtimeEntitled: Bool,
    jobs: inout JobTable,
    mutation: (UInt8, UInt8) -> (result: Result, commit: Bool)
  ) -> ProcessQoSTransactionOutcome<Result> {
    guard qos <= 5 else { return .invalidQoS }
    guard !termination.isTerminated else { return .processTerminated }
    guard let snapshot = threadSnapshot(of: token) else { return .invalidToken }
    guard jobs.contains(job) else { return .inconsistentJobMembership }
    guard jobs.allowsQoS(in: job, qos: qos) else { return .qosCeilingExceeded }
    // The job ceiling is the first policy boundary for every class, matching
    // the public operation's denial precedence. Realtime class five then
    // requires executable/job entitlement evidence; lower classes do not.
    guard qos != 5 || realtimeEntitled else { return .notEntitled }
    if snapshot.realtime != nil {
      // Deadline execution owns every lower-class transition. Reaffirming
      // class five remains a scheduler operation because the public contract
      // validates entitlement before asking the scheduling owner; consistency
      // requires execution truth already to carry that class.
      guard qos == 5 else { return .realtimeOwned }
      guard snapshot.requestedQoS == 5 else { return .inconsistentExecutionState }
    } else if qos == 5 {
      // An entitled class-five request is still unsupported until a deadline
      // reservation exists. The reservation is lifecycle-owned execution
      // truth, so this edge refuses before invoking a scheduler mutation that
      // could otherwise publish reserved-class placement without reserved
      // bandwidth.
      return .missingRealtimeReservation
    }
    let old = snapshot.requestedQoS
    guard threads.setRequestedQoS(qos, of: token) else {
      return snapshot.phase == .suspended || snapshot.phase == .running
        ? .inconsistentExecutionState : .badState
    }
    let output = mutation(old, qos)
    if output.commit {
      return .committed(result: output.result, qos: qos)
    }
    guard threads.rollbackRequestedQoS(qos, restoring: old, of: token) else {
      return .inconsistentExecutionState
    }
    return .mutationRefused(output.result)
  }

  /// Replace one exact generation's relative priority and requested slice as
  /// a transaction with the scheduler owner. Section 12.2 makes the mutation
  /// a live scheduling edge, not a passive information update: service already
  /// consumed must close under the old weight, fractional service must survive
  /// exactly, and the next virtual deadline must use the new weight and slice.
  /// This lifecycle cannot perform that queue mutation itself, so it stages
  /// generationed execution truth only after every input and state validation
  /// succeeds, then invokes `mutation` exactly once. A declined mutation
  /// restores the old contract bit-for-bit; a committed mutation leaves the
  /// same replacement visible to execution snapshots, scheduler placement and
  /// any later deadline withdrawal.
  ///
  /// The mutation receives the prior contract first and replacement second so
  /// the scheduler can prove its slot still agrees with execution truth before
  /// closing service. It runs beneath the caller's cross-owner serialization,
  /// must perform only the scheduler state change and must not re-enter this
  /// lifecycle. A false commit is meaningful only when the scheduler has left
  /// its own state exactly at the old contract or restored it before returning;
  /// this lifecycle mirrors that atomicity by restoring execution truth.
  /// Unlike QoS replacement, deadline ownership is not a refusal:
  /// relative priority and slice are orthogonal section 12.2 parameters and
  /// remain the exact QoS-domain state the thread carries if a later thermal
  /// or realtime-release edge removes deadline admission.
  public mutating func transactThreadScheduling<Result>(
    of token: ThreadExecutionToken,
    relativePriority: Int,
    requestedSlice: UInt64,
    mutation: (ThreadSchedulingContract, ThreadSchedulingContract) -> (result: Result, commit: Bool)
  ) -> ProcessSchedulingTransactionOutcome<Result> {
    let contract: ThreadSchedulingContract
    switch ThreadSchedulingContract.assess(
      relativePriority: relativePriority, requestedSlice: requestedSlice)
    {
    case .valid(let assessed):
      contract = assessed
    case .refused(let issue):
      return .invalidScheduling(issue)
    }
    guard !termination.isTerminated else { return .processTerminated }
    guard let snapshot = threadSnapshot(of: token) else { return .invalidToken }
    guard threads.canInstallScheduling(contract, of: token) else { return .badState }
    let old = snapshot.scheduling
    guard threads.installScheduling(contract, of: token) else {
      return .inconsistentExecutionState
    }
    let output = mutation(old, contract)
    if output.commit {
      return .committed(result: output.result, contract: contract)
    }
    guard threads.rollbackSchedulingInstall(contract, restoring: old, of: token) else {
      return .inconsistentExecutionState
    }
    return .mutationRefused(output.result)
  }

  /// Scheduler-facing job admission terms for one exact execution generation.
  /// The scheduler's replacement evidence must match the generation's current
  /// reservation before the job ancestry room is even computed: otherwise the
  /// scheduler and execution registries already disagree and capacity derived
  /// from that stale evidence cannot authorize a new placement. Only suspended
  /// or running generations have a future scheduling domain; stopping and
  /// ended generations release through their execution-end edge instead.
  /// Nil is fail-closed composition evidence and never a loose zero-capacity
  /// answer, because callers must distinguish stale identity from a full job.
  public func realtimeAdmissionTerms(
    for token: ThreadExecutionToken,
    replacing old: UInt64 = 0,
    jobs: borrowing JobTable
  ) -> TaskJobRealtimeTerms? {
    guard let snapshot = threadSnapshot(of: token),
      snapshot.phase == .suspended || snapshot.phase == .running,
      (snapshot.realtime?.reservationPpb ?? 0) == old,
      jobs.contains(job)
    else { return nil }
    return jobs.realtimeAdmissionTerms(in: job, replacing: old)
  }

  /// Install or replace the exact deadline reservation of one thread. The
  /// scheduler still owns cluster admission and budget enforcement; this
  /// composition owns the job-side reservation and its execution lifetime.
  /// Validation and mutation are one serialized edge: entitlement and the
  /// public realtime shape are proved first, the generation must be suspended
  /// or running, and the job ancestry charge is replaced atomically before
  /// the registry installs the contract. A failure leaves both ledgers
  /// unchanged. Successful installation puts the generation in deadline QoS
  /// in the same edge, because deadline scheduling is the meaning of holding
  /// that reservation rather than an independently divergent information bit.
  public mutating func setThreadRealtime(
    of token: ThreadExecutionToken,
    period: UInt64,
    computation: UInt64,
    constraint: UInt64,
    realtimeEntitled: Bool,
    jobs: inout JobTable
  ) -> ProcessRealtimePolicyOutcome {
    guard let contract = ThreadRealtimeContract(
      period: period, computation: computation, constraint: constraint)
    else { return .invalidPolicy }
    guard realtimeEntitled else { return .notEntitled }
    guard !termination.isTerminated else { return .processTerminated }
    guard let snapshot = threadSnapshot(of: token) else { return .invalidToken }
    guard threads.canInstallRealtime(contract, of: token) else { return .badState }
    guard jobs.contains(job) else { return .inconsistentJobMembership }
    // Deadline scheduling is QoS class five as well as a reservation. A job
    // whose inherited ceiling is lower cannot admit the class even when its
    // realtime bandwidth cap itself would allow the charge.
    guard jobs.allowsQoS(in: job, qos: 5) else { return .qosCeilingExceeded }
    let old = snapshot.realtime?.reservationPpb ?? 0
    guard jobs.replaceRealtimeReservation(
      in: job, old: old, with: contract.reservationPpb)
    else { return .jobLimitExceeded }
    guard threads.installRealtime(contract, of: token) else {
      // The prevalidation above is serialized with installation, so this is
      // impossible in a correct composition. If memory corruption or a
      // contract violation still reaches it, reverse the job-side edge before
      // reporting corruption; do not leave one ledger charged for state the
      // other ledger rejected.
      _ = jobs.replaceRealtimeReservation(
        in: job, old: contract.reservationPpb, with: old)
      return .inconsistentRealtimeAccounting
    }
    return .installed(contract)
  }

  /// Install or replace realtime state as one transaction across the exact
  /// execution generation, the job ancestry ledger and the scheduler's own
  /// admission mutation. `old` is the scheduler's replacement evidence; it
  /// must equal the generation's current reservation (zero when none) before
  /// either owner is touched. Validation of the public contract, entitlement,
  /// process state, exact token, QoS ceiling, execution arithmetic and job
  /// room completes first. The registry then stages the contract inside this
  /// serialized edge, the job transaction invokes `mutation` exactly once,
  /// and the job aggregate commits only when the scheduler reports commit.
  /// A declined scheduler mutation restores the prior contract and QoS
  /// bit-for-bit, so no observer can see deadline execution state without
  /// scheduler and job admission or job accounting without execution state.
  ///
  /// The mutation runs beneath the caller's cross-owner serialization and
  /// must perform only the scheduler state change; it must not re-enter this
  /// lifecycle or job table. Its result is preserved in both the committed
  /// and refused outcomes because cluster-admission evidence belongs to the
  /// scheduler, not to this task ledger.
  public mutating func transactThreadRealtime<Result>(
    of token: ThreadExecutionToken,
    replacing old: UInt64,
    period: UInt64,
    computation: UInt64,
    constraint: UInt64,
    realtimeEntitled: Bool,
    jobs: inout JobTable,
    mutation: (ThreadRealtimeContract) -> (result: Result, commit: Bool)
  ) -> ProcessRealtimeTransactionOutcome<Result> {
    guard let contract = ThreadRealtimeContract(
      period: period, computation: computation, constraint: constraint)
    else { return .invalidPolicy }
    guard realtimeEntitled else { return .notEntitled }
    guard !termination.isTerminated else { return .processTerminated }
    guard let snapshot = threadSnapshot(of: token) else { return .invalidToken }
    guard threads.canInstallRealtime(contract, of: token) else { return .badState }
    guard jobs.contains(job) else { return .inconsistentJobMembership }
    guard jobs.allowsQoS(in: job, qos: 5) else { return .qosCeilingExceeded }
    let current = snapshot.realtime?.reservationPpb ?? 0
    guard current == old else { return .inconsistentRealtimeAccounting }
    guard jobs.canReplaceRealtimeReservation(
      in: job, old: old, with: contract.reservationPpb)
    else { return .jobLimitExceeded }

    let oldContract = snapshot.realtime
    let oldQoS = snapshot.requestedQoS
    guard threads.installRealtime(contract, of: token) else {
      return .inconsistentRealtimeAccounting
    }

    let produced = jobs.transactRealtimeReservation(
      in: job, old: old, with: contract.reservationPpb
    ) {
      let output = mutation(contract)
      return (result: output, commit: output.commit)
    }
    guard let output = produced else {
      // The prevalidation above is serialized with this transaction, so a
      // refusal here means the job ledger diverged beneath the composition.
      // Undo the staged execution half before reporting integrity evidence.
      _ = threads.rollbackRealtimeInstall(
        contract, restoring: oldContract, requestedQoS: oldQoS, of: token)
      return .inconsistentRealtimeAccounting
    }
    if output.commit {
      return .committed(result: output.result, contract: contract)
    }
    guard threads.rollbackRealtimeInstall(
      contract, restoring: oldContract, requestedQoS: oldQoS, of: token)
    else { return .inconsistentRealtimeAccounting }
    return .mutationRefused(output.result)
  }

  /// Revoke one member's deadline reservation under thermal pressure.
  /// LibTessera permits the system to withdraw realtime admission when the
  /// machine is thermally constrained; the thread drops to `UserInteractive`
  /// and object information must report exactly that. The power/thermal owner
  /// selects which threads lose admission; this composition owns the exact
  /// edge itself. Validation and mutation are serialized like installation:
  /// the registry removes the generationed contract, moves the thread out of
  /// deadline QoS and returns the exact charge, and the job ancestry debit
  /// commits in the same edge, so no interleaving can observe reserved
  /// bandwidth whose execution state is already ordinary QoS or the reverse.
  /// Revocation is idempotent only in effect: a thread without a reservation
  /// reports `noReservation` rather than success, because repeating a thermal
  /// decision is not new evidence. The thread may later reinstall realtime
  /// through the ordinary entitled admission path; nothing about revocation
  /// is a permanent denial.
  @discardableResult
  public mutating func revokeThreadRealtime(
    of token: ThreadExecutionToken,
    jobs: inout JobTable
  ) -> ProcessRealtimeRevocationOutcome {
    guard jobs.contains(job) else { return .inconsistentJobMembership }
    switch threads.revokeRealtime(of: token) {
    case .revoked(let reservationPpb):
      // The exact charge being released was admitted through this same
      // composition, so a refusal here is ledger divergence rather than a
      // user-visible refusal. The registry edge has already committed; report
      // machine-integrity evidence instead of pretending revocation failed.
      guard jobs.replaceRealtimeReservation(in: job, old: reservationPpb, with: 0) else {
        return .inconsistentRealtimeAccounting
      }
      return .revoked(reservationPpb: reservationPpb)
    case .invalidToken: return .invalidToken
    case .noReservation: return .noReservation
    case .badState: return .badState
    }
  }

  /// Withdraw one member's deadline reservation under thermal pressure as one
  /// transaction across execution state, job accounting and the scheduler's
  /// reservation owner. The execution generation is validated and its exact
  /// contract captured before anything mutates; job release evidence is then
  /// validated before the scheduler mutation is entered. The registry drops
  /// the thread to UserInteractive inside this same serialized edge, but that
  /// staging is compensated bit-for-bit when the scheduler mutation declines
  /// commit. A committed mutation is the only successful outcome and leaves
  /// all three owners with the reservation removed exactly once.
  ///
  /// The mutation must perform only the scheduler's already serialized
  /// removal and must not re-enter this lifecycle or job table. Removal of a
  /// valid reservation cannot ordinarily refuse; a false commit is therefore
  /// scheduler-composition evidence, preserved in `mutationRefused` for the
  /// power owner that chose the victim.
  public mutating func transactThreadRealtimeRevocation<Result>(
    of token: ThreadExecutionToken,
    jobs: inout JobTable,
    mutation: (ThreadRealtimeContract) -> (result: Result, commit: Bool)
  ) -> ProcessRealtimeRevocationTransactionOutcome<Result> {
    guard jobs.contains(job) else { return .inconsistentJobMembership }
    guard let snapshot = threadSnapshot(of: token) else { return .invalidToken }
    guard snapshot.phase == .suspended || snapshot.phase == .running else { return .badState }
    guard let contract = snapshot.realtime else { return .noReservation }
    let reservation = contract.reservationPpb
    guard jobs.canReplaceRealtimeReservation(in: job, old: reservation, with: 0)
    else { return .inconsistentRealtimeAccounting }

    let oldQoS = snapshot.requestedQoS
    switch threads.revokeRealtime(of: token) {
    case .revoked(let amount) where amount == reservation:
      break
    default:
      _ = threads.restoreRevokedRealtime(contract, requestedQoS: oldQoS, of: token)
      return .inconsistentRealtimeAccounting
    }

    let produced = jobs.transactRealtimeReservation(
      in: job, old: reservation, with: 0
    ) {
      let output = mutation(contract)
      return (result: output, commit: output.commit)
    }
    guard let output = produced else {
      _ = threads.restoreRevokedRealtime(contract, requestedQoS: oldQoS, of: token)
      return .inconsistentRealtimeAccounting
    }
    if output.commit {
      return .committed(result: output.result, reservationPpb: reservation)
    }
    guard threads.restoreRevokedRealtime(contract, requestedQoS: oldQoS, of: token)
    else { return .inconsistentRealtimeAccounting }
    return .mutationRefused(output.result)
  }

  /// Debit every realtime reservation whose generation ended in the current
  /// serialized execution mutation. Ending execution and releasing its
  /// reservation are adjacent halves of one lifecycle edge; keeping the total
  /// inside the registry lets a process-wide condemnation sweep release an
  /// exact aggregate without rescanning slots or touching unrelated jobs.
  private mutating func releaseEndedRealtimeReservations(jobs: inout JobTable) -> Bool {
    let amount = threads.takePendingRealtimeReleasePpb()
    guard amount != 0 else { return true }
    return jobs.releaseRealtime(in: job, request: amount)
  }

  /// Reserve scheduler CPU budget for one exact thread generation before it
  /// is dispatched. This is the composition edge required by the job ceiling:
  /// process overflow and exact thread chargeability validate first, then the
  /// job ancestry reserves the budget atomically. A successful ticket is not
  /// CPU consumption and does not alter `ProcessInfo.cpuTime`; it becomes exact
  /// accounting only through `settleThreadCPU` or disappears through
  /// `cancelThreadCPUAdmission`.
  public mutating func admitThreadCPU(
    _ nanoseconds: UInt64,
    for token: ThreadExecutionToken,
    now: UInt64,
    jobs: inout JobTable
  ) -> ProcessCPUAdmissionOutcome {
    guard nanoseconds != 0 else { return .invalidRuntime }
    guard nanoseconds <= UInt64.max - processCPUTime else { return .processAccountingOverflow }
    guard threads.canChargeCPU(nanoseconds, to: token) else { return .threadNotChargeable }
    guard jobs.contains(job) else { return .inconsistentJobMembership }
    switch jobs.admitCPU(in: job, runtime: nanoseconds, now: now) {
    case .admitted(let admission): return .admitted(admission)
    case .invalidRuntime: return .invalidRuntime
    case .missingJob: return .inconsistentJobMembership
    case .windowBusy: return .jobWindowBusy
    case .limitExceeded: return .jobLimitExceeded
    case .accountingOverflow: return .jobAccountingOverflow
    }
  }

  /// Commit the exact measured execution interval represented by one process
  /// CPU admission. The whole job reservation is released first, only the
  /// measured nanoseconds enter job accounting, and the same measured value
  /// then enters the process and generation counters. Zero is exact when the
  /// admitted thread was descheduled before running. The scheduler must call
  /// this at the execution boundary before publishing a thread end or block
  /// edge; violating that ordering is reported as integrity evidence rather
  /// than reinterpreted as ordinary CPU consumption.
  @discardableResult
  public mutating func settleThreadCPU(
    _ admission: consuming JobCPUAdmission,
    consumed nanoseconds: UInt64,
    for token: ThreadExecutionToken,
    jobs: inout JobTable
  ) -> ProcessCPUSettlementOutcome {
    if nanoseconds > admission.reservedNanoseconds {
      _ = jobs.settleCPU(admission, consumed: nanoseconds)
      return .invalidRuntime
    }
    if nanoseconds != 0 {
      guard nanoseconds <= UInt64.max - processCPUTime,
        threads.canChargeCPU(nanoseconds, to: token)
      else {
        _ = jobs.cancelCPUAdmission(admission)
        return .inconsistentThreadAccounting
      }
    }
    switch jobs.settleCPU(admission, consumed: nanoseconds) {
    case .settled:
      if nanoseconds != 0 {
        guard threads.chargeCPU(nanoseconds, to: token) else {
          return .inconsistentThreadAccounting
        }
        processCPUTime += nanoseconds
      }
      return .settled
    case .cancelled:
      return .inconsistentReservation
    case .invalidRuntime:
      return .invalidRuntime
    case .missingJob:
      return .inconsistentJobMembership
    case .inconsistentReservation:
      return .inconsistentReservation
    case .accountingOverflow:
      return .jobAccountingOverflow
    }
  }

  /// Release scheduler CPU budget when the admitted execution never began.
  /// Cancellation cannot charge the process or thread because there is no
  /// measured execution interval.
  @discardableResult
  public mutating func cancelThreadCPUAdmission(
    _ admission: consuming JobCPUAdmission,
    jobs: inout JobTable
  ) -> ProcessCPUSettlementOutcome {
    switch jobs.cancelCPUAdmission(admission) {
    case .settled: return .inconsistentReservation
    case .cancelled: return .cancelled
    case .invalidRuntime: return .invalidRuntime
    case .missingJob: return .inconsistentJobMembership
    case .inconsistentReservation: return .inconsistentReservation
    case .accountingOverflow: return .jobAccountingOverflow
    }
  }

  /// Charge scheduler-measured CPU nanoseconds whose admission and execution
  /// boundary are already the same serialized edge. This convenience composes
  /// the real pre-dispatch reservation and settlement operations, so callers
  /// cannot accidentally update process and thread information while bypassing
  /// inherited job ceilings. Normal dispatch with a measurable interval uses
  /// `admitThreadCPU` before execution and `settleThreadCPU` at its boundary.
  @discardableResult
  public mutating func chargeThreadCPU(
    _ nanoseconds: UInt64,
    to token: ThreadExecutionToken,
    now: UInt64,
    jobs: inout JobTable
  ) -> Bool {
    switch admitThreadCPU(nanoseconds, for: token, now: now, jobs: &jobs) {
    case .admitted(let admission):
      return settleThreadCPU(admission, consumed: nanoseconds, for: token, jobs: &jobs) == .settled
    default:
      return false
    }
  }

  /// Debit one ended thread from process membership when the process itself
  /// is still unclaimed, or validate it as quiescence of an already claimed
  /// process. This is the single accounting edge used by voluntary exit,
  /// direct kill completion, kill-before-start and process termination.
  private mutating func accountForEndedThread(
    processEmpty: Bool,
    processAlreadyTerminated: Bool,
    exitCode: Int64,
    resources: ProcessResourceSummary,
    jobs: inout JobTable
  ) -> ProcessExecutionThreadEndOutcome {
    guard releaseEndedRealtimeReservations(jobs: &jobs) else {
      return .inconsistentRealtimeAccounting
    }
    if processAlreadyTerminated {
      return .ended(processEmpty: processEmpty, termination: nil)
    }
    switch termination.threadEnded(exitCode: exitCode, resources: resources) {
    case .stillLive:
      return processEmpty
        ? .inconsistentThreadAccounting
        : .ended(processEmpty: false, termination: nil)
    case .terminated(let effects):
      // Last-thread-exit is a first process-death claim even though it is
      // derived rather than externally requested. The process lane leaves
      // exception routing in the same edge, exactly as it does for exit,
      // kill, job kill, crash and jetsam claims made through `terminate`.
      processExceptionChannel = 0
      return processEmpty
        ? .ended(processEmpty: true, termination: effects)
        : .inconsistentThreadAccounting
    case .invalid:
      return .inconsistentThreadAccounting
    }
  }

  /// Voluntary terminal `Thread.exit` with the caller's exact code. If kill
  /// authority already won, the exit does not become a second claimant and
  /// its code is not recorded; the safe-point completion owed by that kill
  /// remains the only end edge.
  public mutating func threadExited(
    _ token: ThreadExecutionToken, code: Int64, resources: ProcessResourceSummary,
    jobs: inout JobTable
  ) -> ProcessExecutionThreadEndOutcome {
    guard resources.job == job else { return .inconsistentProcessMembership }
    let alreadyTerminated = termination.isTerminated
    switch threads.threadExited(token, code: code) {
    case .ended(let processEmpty):
      return accountForEndedThread(
        processEmpty: processEmpty,
        processAlreadyTerminated: alreadyTerminated,
        exitCode: code,
        resources: resources,
        jobs: &jobs)
    case .invalidToken: return .invalidToken
    case .badState: return .badState
    case .alreadyStopping: return .alreadyStopping
    case .alreadyEnded: return .alreadyEnded
    }
  }

  /// End the faulting thread after an exception handler chose thread
  /// termination. The trap boundary is already the required execution safe
  /// point, so unlike `Thread.kill` there is no future safe-point completion.
  /// The end still passes through the one membership-accounting edge: if it
  /// removes the last live member before any external claim, process death is
  /// the ordinary `.lastThreadExited` consequence; if process death was
  /// already claimed, it is only quiescence evidence.
  public mutating func endThreadAtException(
    _ token: ThreadExecutionToken, resources: ProcessResourceSummary,
    jobs: inout JobTable
  ) -> ProcessExecutionThreadEndOutcome {
    guard resources.job == job else { return .inconsistentProcessMembership }
    let alreadyTerminated = termination.isTerminated
    switch threads.endAtException(token) {
    case .ended(let processEmpty):
      return accountForEndedThread(
        processEmpty: processEmpty,
        processAlreadyTerminated: alreadyTerminated,
        exitCode: 0,
        resources: resources,
        jobs: &jobs)
    case .invalidToken: return .invalidToken
    case .badState: return .badState
    case .alreadyStopping: return .alreadyStopping
    case .alreadyEnded: return .alreadyEnded
    }
  }

  /// Accept execution-stop authority for one member. This is the lower-level
  /// primitive used by process termination and by the narrower public
  /// direct-kill edge after that edge has proved started-live state. A running
  /// member merely enters `stopping`; only its later safe point debits process
  /// membership. A suspended member ends immediately and is debited here
  /// because no user instruction or kernel boundary can still be in flight.
  public mutating func requestThreadStop(
    _ token: ThreadExecutionToken,
    resources: ProcessResourceSummary,
    jobs: inout JobTable,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false }
  ) -> ProcessExecutionStopRequestOutcome {
    guard resources.job == job else { return .inconsistentProcessMembership }
    let alreadyTerminated = termination.isTerminated
    switch threads.requestStop(token, alreadyAtSafePoint: alreadyAtSafePoint) {
    case .stopRequested:
      return .stopRequested
    case .stoppedBeforeStart(let processEmpty):
      switch accountForEndedThread(
        processEmpty: processEmpty,
        processAlreadyTerminated: alreadyTerminated,
        exitCode: 0,
        resources: resources,
        jobs: &jobs)
      {
      case .ended(let empty, let termination):
        return .stoppedBeforeStart(processEmpty: empty, termination: termination)
      case .inconsistentThreadAccounting:
        return .inconsistentThreadAccounting
      case .inconsistentRealtimeAccounting:
        return .inconsistentRealtimeAccounting
      case .invalidToken, .badState, .inconsistentProcessMembership,
        .alreadyStopping, .alreadyEnded:
        return .inconsistentThreadAccounting
      }
    case .stoppedAtSafePoint(let processEmpty):
      switch accountForEndedThread(
        processEmpty: processEmpty,
        processAlreadyTerminated: alreadyTerminated,
        exitCode: 0,
        resources: resources,
        jobs: &jobs)
      {
      case .ended(let empty, let termination):
        return .stoppedAtSafePoint(processEmpty: empty, termination: termination)
      case .inconsistentThreadAccounting:
        return .inconsistentThreadAccounting
      case .inconsistentRealtimeAccounting:
        return .inconsistentRealtimeAccounting
      case .invalidToken, .badState, .inconsistentProcessMembership,
        .alreadyStopping, .alreadyEnded:
        return .inconsistentThreadAccounting
      }
    case .alreadyStopping:
      return .alreadyStopping
    case .alreadyEnded:
      return .alreadyEnded
    case .invalidToken:
      return .invalidToken
    }
  }

  /// Accept public `Thread.kill` authority for one exact generation. This is
  /// deliberately narrower than `requestThreadStop`: direct kill is a user
  /// operation accepted once for a started thread of a live process, whereas
  /// the lower-level stop request is also the process-termination sweep
  /// primitive and must be able to retire a never-started member. The state
  /// validation and stop mutation happen in this one serialized lifecycle
  /// edge, so a start, exit, process-death claim or prior kill cannot
  /// interpose between them.
  public mutating func requestDirectThreadKill(
    _ token: ThreadExecutionToken,
    resources: ProcessResourceSummary,
    jobs: inout JobTable,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false }
  ) -> ProcessExecutionDirectKillOutcome {
    guard resources.job == job else { return .inconsistentProcessMembership }
    guard let snapshot = threadSnapshot(of: token) else { return .invalidToken }
    guard !termination.isTerminated, snapshot.phase == .running else { return .badState }
    switch requestThreadStop(
      token,
      resources: resources,
      jobs: &jobs,
      alreadyAtSafePoint: alreadyAtSafePoint)
    {
    case .stopRequested:
      return .stopRequested
    case .stoppedAtSafePoint(let processEmpty, let termination):
      return .stoppedAtSafePoint(processEmpty: processEmpty, termination: termination)
    case .inconsistentProcessMembership:
      return .inconsistentProcessMembership
    case .inconsistentThreadAccounting:
      return .inconsistentThreadAccounting
    case .inconsistentRealtimeAccounting:
      return .inconsistentRealtimeAccounting
    case .invalidToken:
      return .invalidToken
    case .stoppedBeforeStart(_, _), .alreadyStopping, .alreadyEnded:
      // The exact generation was proved running above in the same serialized
      // edge. Reaching one of these states means owner corruption or forbidden
      // reentrant mutation, not user-visible thread state.
      return .inconsistentThreadAccounting
    }
  }

  /// Complete the architecture/scheduler safe point owed after kill authority
  /// or process condemnation. This is the edge at which the thread actually
  /// leaves live membership; the earlier request was only authority to stop.
  public mutating func completeThreadStop(
    _ token: ThreadExecutionToken, resources: ProcessResourceSummary,
    jobs: inout JobTable
  ) -> ProcessExecutionThreadEndOutcome {
    guard resources.job == job else { return .inconsistentProcessMembership }
    let alreadyTerminated = termination.isTerminated
    switch threads.completeStop(token) {
    case .ended(let processEmpty):
      return accountForEndedThread(
        processEmpty: processEmpty,
        processAlreadyTerminated: alreadyTerminated,
        exitCode: 0,
        resources: resources,
        jobs: &jobs)
    case .invalidToken: return .invalidToken
    case .badState: return .badState
    case .alreadyStopping: return .alreadyStopping
    case .alreadyEnded: return .alreadyEnded
    }
  }

  /// Roll back a never-started thread whose object creation failed before
  /// publication. This is creation rollback, not a death claimant: the member
  /// count is decremented without manufacturing a process termination even
  /// when it was the last member, because an unpublished process or thread has
  /// no observable lifetime edge. A thread that has started is refused.
  public mutating func discardBeforeStart(
    _ token: ThreadExecutionToken, jobs: inout JobTable
  ) -> ProcessExecutionThreadEndOutcome {
    switch threads.discardBeforeStart(token) {
    case .ended(let processEmpty):
      guard releaseEndedRealtimeReservations(jobs: &jobs) else {
        return .inconsistentRealtimeAccounting
      }
      _ = termination.threadCreationRolledBack()
      return .ended(processEmpty: processEmpty, termination: nil)
    case .invalidToken:
      return .invalidToken
    case .badState:
      return .badState
    case .alreadyStopping:
      return .alreadyStopping
    case .alreadyEnded:
      return .alreadyEnded
    }
  }

  /// Claim process death for an external cause and condemn every active
  /// member in the same serialized mutation. `.lastThreadExited` is not a
  /// valid external claim because it is derived by the thread-end accounting
  /// edge itself. Manage-less kill is refused before any thread is condemned.
  /// `resources` is membership evidence, not a caller-chosen ledger: it must
  /// name this lifecycle's exact job before any member or effect state can
  /// mutate. A `.jobKilled` claim additionally requires that exact job's
  /// terminal standing in `jobs`, so attribution follows the irreversible
  /// job-death evidence rather than a caller assertion. `terminationCode` is
  /// part of the first claimant, not a later accounting
  /// rewrite: `Process.exit` uses the exact caller code, crash uses the
  /// runtime/fault code, and callers pass zero for kills or jetsam because no
  /// user exit ran. `alreadyAtSafePoint` is architecture or freeze evidence
  /// only: it can end a running member in the sweep when that member cannot
  /// execute another user instruction, but it never changes the process death
  /// claimant or code.
  public mutating func terminate(
    _ cause: ProcessTerminationReason,
    terminationCode: Int64,
    authorizedWithManage: Bool = true,
    resources: ProcessResourceSummary,
    jobs: inout JobTable,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false }
  ) -> ProcessExecutionTerminationClaim {
    guard resources.job == job else { return .inconsistentProcessMembership }
    if cause == .jobKilled {
      // A job-kill claimant is not merely a caller assertion. The job table
      // carries the irreversible terminal standing that made this process's
      // exact job unable to survive; without that proof the cause is an
      // invented death attribution.
      guard jobs.isTerminal(job) else { return .inconsistentProcessMembership }
    }
    guard !termination.isTerminated else { return .alreadyTerminated }
    let effects: ProcessTerminationEffects?
    switch cause {
    case .processExit:
      effects = termination.exit(code: terminationCode, resources: resources)
    case .killedWithManage:
      guard authorizedWithManage else { return .unauthorized }
      effects = termination.kill(authorizedWithManage: true, resources: resources)
    case .crashed:
      effects = termination.crash(code: terminationCode, resources: resources)
    case .jobKilled:
      effects = termination.jobKilled(resources: resources)
    case .jetsam:
      effects = termination.jetsam(resources: resources)
    case .lastThreadExited:
      return .invalidCause
    }
    guard let effects else { return .invalidCause }
    // Death removes the process from exception routing in the same claim that
    // condemns its members. Thread lanes are erased by each member's end edge.
    processExceptionChannel = 0
    let sweep = threads.requestStopAll(alreadyAtSafePoint: alreadyAtSafePoint)
    guard releaseEndedRealtimeReservations(jobs: &jobs) else {
      return .inconsistentRealtimeAccounting
    }
    return .claimed(effects: effects, sweep: sweep)
  }

  /// Commit the section 11.5 effects in their mandated order, but only after
  /// every active member has reached a terminal safe point. Returning
  /// `awaitingThreadStop` is not a failed close-handle or memory-release
  /// attempt; no effect closure is invoked while execution can still use the
  /// resources those effects withdraw.
  public mutating func commitTermination(
    closeHandles: (UInt32) -> Bool,
    releaseMemory: (UInt64) -> Bool,
    notifyObservers: (UInt32) -> Bool,
    updateJobAccounting: (UInt64) -> Bool
  ) -> ProcessExecutionCommitOutcome {
    guard termination.isTerminated else { return .notTerminated }
    guard activeThreadCount == 0 else {
      return .awaitingThreadStop(activeThreads: activeThreadCount)
    }
    let result = termination.commitTermination(
      closeHandles: closeHandles,
      releaseMemory: releaseMemory,
      notifyObservers: notifyObservers,
      updateJobAccounting: updateJobAccounting)
    // Keep information exact at the same effect-commit boundary even when the
    // object or memory owner treats successful closure/release as the edge
    // itself and therefore has no later publication. A pending result names
    // the first uncommitted step, so every earlier resource is already gone.
    let closeDidCommit: Bool
    let memoryDidRelease: Bool
    switch result {
    case .complete:
      closeDidCommit = true
      memoryDidRelease = true
    case .pending(let step):
      closeDidCommit = step != .closeHandles
      memoryDidRelease = step == .notifyObservers || step == .updateJobAccounting
    case .notTerminated:
      closeDidCommit = false
      memoryDidRelease = false
    }
    if closeDidCommit { informationHandlesClosed = true }
    if memoryDidRelease { informationMemoryReleased = true }
    switch result {
    case .notTerminated:
      return .notTerminated
    case .pending(let step):
      return .pending(step)
    case .complete:
      return .complete
    }
  }

  /// Visit active members in admission order for scheduler or freeze
  /// composition. The cost remains proportional to live members.
  public func forEachActiveThread(_ body: (ThreadExecutionToken) -> Void) {
    threads.forEachActive(body)
  }

  /// Oldest ended member awaiting machine-resource teardown.
  public func nextEndedThreadForTeardown() -> ThreadExecutionToken? {
    threads.nextEndedForTeardown()
  }

  /// Drain bounded machine-resource teardown after threads have ended. This
  /// is independent of process death attribution: resource retirement can lag
  /// membership debit, but stale generationed tokens can never mutate a slot
  /// reused after a successful teardown.
  @discardableResult
  public mutating func drainEndedThreads(
    maximum: Int, teardown: (ThreadExecutionToken) -> Bool
  ) -> ThreadRetirementDrain {
    threads.drainEnded(maximum: maximum, teardown: teardown)
  }

  /// Drain ended members with LibTessera's user-memory ownership split.
  /// The kernel-resource closure covers the kernel stack, user shadow stack,
  /// machine context and scheduler registration. The user-resource closure is
  /// invoked only for cooperative exit or never-published creation rollback;
  /// noncooperative kills, exception-directed termination and process
  /// condemnation retain the user stack/TLS until process address-space
  /// teardown. The registry records each committed class, so bounded retries
  /// are exact rather than repeating or skipping a partial teardown.
  @discardableResult
  public mutating func drainEndedThreadResources(
    maximum: Int,
    releaseKernelResources: (ThreadExecutionToken) -> Bool,
    releaseUserResources: (ThreadExecutionToken) -> Bool
  ) -> ThreadResourceTeardownDrain {
    threads.drainEndedResources(
      maximum: maximum,
      releaseKernelResources: releaseKernelResources,
      releaseUserResources: releaseUserResources)
  }

}
