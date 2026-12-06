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

  /// Immutable process/job membership used by policy admission. Job-tree
  /// object lifetime and ancestor accounting remain in `JobTable`; this value
  /// is only the exact job identity whose per-process width limits thread
  /// creation here.
  public let job: UInt64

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
  /// later Manage-authorized process resume.
  @unsafe public init?(
    threadStorage: UnsafeMutableBufferPointer<ThreadExecutionSlot>,
    process: UInt64,
    job: UInt64,
    mainThreadID: UInt64,
    mainThreadContract: ThreadCreateContract,
    mainThreadRuntime: ThreadRuntimeState,
    mainThreadQoS: UInt8 = 2,
    initiallySuspended: Bool = false
  ) {
    guard process != 0, job != 0 else { return nil }
    var registry = ProcessThreadRegistry(storage: threadStorage)
    guard case .admitted(let token) = registry.admit(
      id: mainThreadID, contract: mainThreadContract, runtime: mainThreadRuntime,
      qos: mainThreadQoS),
      let termination = ProcessTerminationContract(process: process, initialThreads: 1)
    else { return nil }
    threads = consume registry
    self.termination = termination
    self.job = job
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
    _ token: ThreadExecutionToken, process: ProcessLaunchContract
  ) -> ProcessExecutionStartOutcome {
    guard !termination.isTerminated else { return .processTerminated }
    switch threads.start(token, process: process) {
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
    for token: ThreadExecutionToken, process: ProcessLaunchContract
  ) -> MachineContextRestoreContract? {
    guard !isSuspended else { return nil }
    return threads.restoreContract(for: token, process: process)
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
    threads.setRequestedQoS(qos, of: token)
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
    resources: ProcessResourceSummary
  ) -> ProcessExecutionThreadEndOutcome {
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
    _ token: ThreadExecutionToken, code: Int64, resources: ProcessResourceSummary
  ) -> ProcessExecutionThreadEndOutcome {
    let alreadyTerminated = termination.isTerminated
    switch threads.threadExited(token, code: code) {
    case .ended(let processEmpty):
      return accountForEndedThread(
        processEmpty: processEmpty,
        processAlreadyTerminated: alreadyTerminated,
        exitCode: code,
        resources: resources)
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
    _ token: ThreadExecutionToken, resources: ProcessResourceSummary
  ) -> ProcessExecutionThreadEndOutcome {
    let alreadyTerminated = termination.isTerminated
    switch threads.endAtException(token) {
    case .ended(let processEmpty):
      return accountForEndedThread(
        processEmpty: processEmpty,
        processAlreadyTerminated: alreadyTerminated,
        exitCode: 0,
        resources: resources)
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
        resources: resources)
      {
      case .ended(let empty, let termination):
        return .stoppedBeforeStart(processEmpty: empty, termination: termination)
      case .inconsistentThreadAccounting:
        return .inconsistentThreadAccounting
      case .invalidToken, .badState, .alreadyStopping, .alreadyEnded:
        return .inconsistentThreadAccounting
      }
    case .stoppedAtSafePoint(let processEmpty):
      switch accountForEndedThread(
        processEmpty: processEmpty,
        processAlreadyTerminated: alreadyTerminated,
        exitCode: 0,
        resources: resources)
      {
      case .ended(let empty, let termination):
        return .stoppedAtSafePoint(processEmpty: empty, termination: termination)
      case .inconsistentThreadAccounting:
        return .inconsistentThreadAccounting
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
    _ token: ThreadExecutionToken, resources: ProcessResourceSummary
  ) -> ProcessExecutionThreadEndOutcome {
    let alreadyTerminated = termination.isTerminated
    switch threads.completeStop(token) {
    case .ended(let processEmpty):
      return accountForEndedThread(
        processEmpty: processEmpty,
        processAlreadyTerminated: alreadyTerminated,
        exitCode: 0,
        resources: resources)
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
  public mutating func discardBeforeStart(_ token: ThreadExecutionToken) -> ThreadEndOutcome {
    switch threads.discardBeforeStart(token) {
    case .ended(let processEmpty):
      _ = termination.threadCreationRolledBack()
      return .ended(processEmpty: processEmpty)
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
    switch termination.commitTermination(
      closeHandles: closeHandles,
      releaseMemory: releaseMemory,
      notifyObservers: notifyObservers,
      updateJobAccounting: updateJobAccounting)
    {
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
