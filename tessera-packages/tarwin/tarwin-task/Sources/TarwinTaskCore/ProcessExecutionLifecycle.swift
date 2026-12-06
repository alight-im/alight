/// Admission of one additional thread to a live process. Job policy,
/// fixed backing capacity, machine-state consistency and process death all
/// have distinct outcomes because their owning remediation is different.
public enum ProcessExecutionAdmissionOutcome: Equatable, Sendable {
  case admitted(ThreadExecutionToken)
  case processTerminated
  case jobLimitExceeded
  case invalidThread
  case invalidQoS
  case inconsistentMachineState
  case duplicateIdentifier
  case capacityExhausted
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
  case alreadyStopping
  case alreadyEnded
  case invalidToken
  case inconsistentThreadAccounting
  /// As with thread end, this means the execution and job reservation
  /// ledgers diverged after a stop that ended immediately at a safe point.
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

/// First-cause process-death claim and the member-thread condemnation sweep
/// owed by that claim. The sweep is part of the outcome because termination
/// cannot be considered propagated while any member remains outside the
/// stopping or ended state.
public enum ProcessExecutionTerminationClaim: Equatable, Sendable {
  case claimed(effects: ProcessTerminationEffects, sweep: ThreadStopSweep)
  case alreadyTerminated
  case unauthorized
  case invalidCause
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

  /// Immutable Launcher identity and creation-time object information facts.
  public let isMain: Bool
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

  /// Create the process execution owner together with its suspended main
  /// thread. `threadStorage` is pinned for the life of this value and is not
  /// used elsewhere. Creation is atomic at this boundary: either the main
  /// thread is valid execution state and the process has one live member, or
  /// initialization fails before a process object can be published.
  /// `mainThreadQoS` is part of that validation because the first thread's
  /// user-visible policy must be exact before publication, not patched in
  /// through a later mutable edge. `initiallySuspended` is launch control
  /// state, not a thread phase: the main thread remains a valid suspended
  /// execution member, but no user-dispatch restore proof is issued until a
  /// later Manage-authorized process resume. `startTime` is the Boottime
  /// creation instant and the initial memory values are the memory owner's
  /// exact loaded-image publication; all three are required inputs because a
  /// process object cannot be published with invented identity or accounting.
  @unsafe public init?(
    threadStorage: UnsafeMutableBufferPointer<ThreadExecutionSlot>,
    launch: ProcessLaunchContract,
    job: UInt64,
    isMain: Bool,
    startTime: UInt64,
    initialResidentBytes: UInt64,
    initialMappedBytes: UInt64,
    mainThreadID: UInt64,
    mainThreadContract: ThreadCreateContract,
    mainThreadRuntime: ThreadRuntimeState,
    mainThreadQoS: UInt8 = 2,
    initiallySuspended: Bool = false
  ) {
    guard job != 0,
      mainThreadContract.isa == launch.isa,
      mainThreadRuntime.isa == launch.isa
    else { return nil }
    var registry = ProcessThreadRegistry(storage: threadStorage)
    guard case .admitted(let token) = registry.admit(
      id: mainThreadID, contract: mainThreadContract, runtime: mainThreadRuntime,
      qos: mainThreadQoS),
      let termination = ProcessTerminationContract(
        process: launch.identity.process, initialThreads: 1)
    else { return nil }
    threads = consume registry
    self.termination = termination
    self.launch = launch
    self.job = job
    self.isMain = isMain
    self.startTime = startTime
    publishedResidentBytes = initialResidentBytes
    publishedMappedBytes = initialMappedBytes
    isSuspended = initiallySuspended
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
  /// a process lifetime slot or trip the job's width ceiling later.
  public mutating func admitThread(
    id: UInt64,
    contract: ThreadCreateContract,
    runtime: ThreadRuntimeState,
    jobs: inout JobTable,
    qos: UInt8 = 2
  ) -> ProcessExecutionAdmissionOutcome {
    guard termination.canCreateThread else { return .processTerminated }
    guard contract.isa == launch.isa, runtime.isa == launch.isa else {
      return .inconsistentMachineState
    }
    let activeWidth = activeThreadCount >= Int(UInt32.max) ? UInt32.max : UInt32(activeThreadCount)
    guard jobs.canCreateThread(in: job, existingThreadsInProcess: activeWidth) else {
      return .jobLimitExceeded
    }
    guard termination.threadCreated() else { return .processTerminated }
    switch threads.admit(id: id, contract: contract, runtime: runtime, qos: qos) {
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

  /// Start one suspended thread while the process is live. The machine-restore
  /// proof is composed before the runnable edge exactly as in the underlying
  /// execution registry; death first means no new user execution can begin.
  public mutating func startThread(
    _ token: ThreadExecutionToken
  ) -> ProcessExecutionStartOutcome {
    guard !termination.isTerminated else { return .processTerminated }
    switch threads.start(token, process: launch) {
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
    for token: ThreadExecutionToken
  ) -> MachineContextRestoreContract? {
    guard !isSuspended else { return nil }
    return threads.restoreContract(for: token, process: launch)
  }

  /// Diagnostic snapshot of one exact generationed execution token.
  public func threadSnapshot(of token: ThreadExecutionToken) -> ThreadExecutionSnapshot? {
    threads.snapshot(of: token)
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

  /// Mark one exact generation blocked or unblocked at a scheduler wait/wake
  /// boundary. Process death does not erase this evidence while a condemned
  /// thread is still executing toward its safe point: the state remains real
  /// execution truth until the generation ends, after which the registry
  /// itself refuses every further transition.
  @discardableResult
  public mutating func setThreadBlocked(_ blocked: Bool, of token: ThreadExecutionToken) -> Bool {
    threads.setBlocked(blocked, of: token)
  }

  /// Replace one exact generation's requested QoS while that thread can still
  /// execute. Ceiling and entitlement decisions remain with the job/object
  /// owners that call this composition; the execution registry is the exact
  /// stopping/end boundary.
  @discardableResult
  public mutating func setThreadRequestedQoS(_ qos: UInt8, of token: ThreadExecutionToken) -> Bool {
    // A deadline reservation owns the scheduling class until its execution
    // generation ends. There is no partial transition in which the thread
    // keeps reserved bandwidth while an independent QoS mutation erases the
    // deadline class; refusing here keeps reservation and scheduler domain in
    // one ownership edge.
    guard threadSnapshot(of: token)?.realtime == nil else { return false }
    return threads.setRequestedQoS(qos, of: token)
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
    let old = snapshot.realtime?.reservationPpb
    let accepted: Bool
    if let old {
      accepted = jobs.replaceRealtime(in: job, old: old, with: contract.reservationPpb)
    } else {
      accepted = jobs.reserveRealtime(in: job, request: contract.reservationPpb)
    }
    guard accepted else { return .jobLimitExceeded }
    guard threads.installRealtime(contract, of: token) else {
      // The prevalidation above is serialized with installation, so this is
      // impossible in a correct composition. If memory corruption or a
      // contract violation still reaches it, reverse the job-side edge before
      // reporting corruption; do not leave one ledger charged for state the
      // other ledger rejected.
      if let old {
        _ = jobs.replaceRealtime(in: job, old: contract.reservationPpb, with: old)
      } else {
        _ = jobs.releaseRealtime(in: job, request: contract.reservationPpb)
      }
      return .inconsistentRealtimeAccounting
    }
    return .installed(contract)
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
      guard jobs.releaseRealtime(in: job, request: reservationPpb) else {
        return .inconsistentRealtimeAccounting
      }
      return .revoked(reservationPpb: reservationPpb)
    case .invalidToken: return .invalidToken
    case .noReservation: return .noReservation
    case .badState: return .badState
    }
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

  /// Charge scheduler-measured CPU nanoseconds to one exact generation. A
  /// process-death claim does not erase CPU genuinely consumed while a
  /// condemned thread reaches its safe point; the exact end edge, rather than
  /// the earlier process claim, is the boundary after which charging must be
  /// impossible.
  @discardableResult
  public mutating func chargeThreadCPU(_ nanoseconds: UInt64, to token: ThreadExecutionToken) -> Bool {
    // Validate the process-wide overflow edge before touching the thread
    // generation. The registry then either accepts the complete charge or
    // leaves its own counter unchanged, making the two totals one atomic
    // accounting edge rather than independently repairable copies.
    guard nanoseconds <= UInt64.max - processCPUTime,
      threads.chargeCPU(nanoseconds, to: token)
    else { return false }
    processCPUTime += nanoseconds
    return true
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

  /// Accept `Thread.kill` authority for one member. A running member merely
  /// enters `stopping`; only its later safe point debits process membership.
  /// A suspended member ends immediately and is debited here because no user
  /// instruction or kernel boundary can still be in flight.
  public mutating func requestThreadStop(
    _ token: ThreadExecutionToken,
    resources: ProcessResourceSummary,
    jobs: inout JobTable,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false }
  ) -> ProcessExecutionStopRequestOutcome {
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
      case .invalidToken, .badState, .alreadyStopping, .alreadyEnded:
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
      case .invalidToken, .badState, .alreadyStopping, .alreadyEnded:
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

  /// Complete the architecture/scheduler safe point owed after kill authority
  /// or process condemnation. This is the edge at which the thread actually
  /// leaves live membership; the earlier request was only authority to stop.
  public mutating func completeThreadStop(
    _ token: ThreadExecutionToken, resources: ProcessResourceSummary,
    jobs: inout JobTable
  ) -> ProcessExecutionThreadEndOutcome {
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
  /// `terminationCode` is part of the first claimant, not a later accounting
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

}
