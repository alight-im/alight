/// Admission through the composed execution-lifecycle and freeze owners.
/// Ordinary execution refusals retain their exact cause; freeze capacity and
/// ownership divergence are distinct because their remediation is different.
public enum FreezeExecutionAdmissionOutcome: Equatable, Sendable {
  case admitted(ThreadExecutionToken)
  case processTerminated
  case jobLimitExceeded
  case qosCeilingExceeded
  case invalidThread
  case invalidQoS
  case inconsistentMachineState
  case duplicateIdentifier
  case executionCapacityExhausted
  /// The memory owner did not prove the user-supplied initial stack/control
  /// ownership before freeze or execution membership was consumed.
  case unownedMemory
  case freezeCapacityExhausted
  case inconsistentFreezeState
}

/// Result of the architecture's return-to-user boundary when freeze and kill
/// safe points share that boundary. A thread already condemned by `Thread.kill`
/// or process termination completes its owed stop before freeze policy is
/// evaluated; an otherwise runnable thread is the only one freeze may stop.
public enum FreezeUserReturnOutcome: Equatable, Sendable {
  case resumed
  /// Process suspension held the boundary before job-freeze policy was
  /// evaluated. This stop is process-local level state: it neither creates
  /// nor erases a freeze-stopped registration and cannot be released by thaw.
  case heldByProcessSuspension
  case stoppedByFreeze
  /// Terminal job standing, rather than freeze policy, committed the thread
  /// at the user-return boundary. Thaw can never release this stop.
  case stoppedByTermination
  case stopNotificationFailed
  case stopCompleted(processEmpty: Bool, termination: ProcessTerminationEffects?)
  case invalidToken
  case badState
  case alreadyEnded
  case inconsistentFreezeState
  case inconsistentThreadAccounting
}

extension ProcessExecutionLifecycle {
  /// Register the main thread with the freeze controller while the process is
  /// still unpublished. Process creation uses this immediately after the
  /// execution owner is initialized and before any handle, scheduler or user
  /// state can escape. If it returns false, creation must fail and the whole
  /// unpublished execution owner must be discarded; there is no user-visible
  /// thread lifetime to terminate.
  @discardableResult
  public func registerMainThreadWithFreeze(
    freeze: inout JobFreezeController, jobs: inout JobTable
  ) -> Bool {
    freeze.addThread(mainThread.id, to: job, in: jobs)
  }

  /// Admit an additional thread atomically across execution membership and
  /// freeze ownership. Freeze capacity and duplicate ownership are validated
  /// before the execution member is installed. The freeze registration is
  /// then rolled back if execution admission refuses, so neither owner can
  /// publish a thread the other owner rejected.
  public mutating func admitThreadWithFreeze(
    id: UInt64,
    contract: ThreadCreateContract,
    runtime: ThreadRuntimeState,
    jobs: inout JobTable,
    freeze: inout JobFreezeController,
    qos: UInt8 = 2,
    scheduling: ThreadSchedulingContract = .default
  ) -> FreezeExecutionAdmissionOutcome {
    guard id != 0 else { return .invalidThread }
    guard !freeze.containsThread(id) else { return .inconsistentFreezeState }
    guard freeze.hasFreeSlot else { return .freezeCapacityExhausted }
    guard freeze.addThread(id, to: job, in: jobs) else { return .inconsistentFreezeState }
    switch admitThread(
      id: id, contract: contract, runtime: runtime, jobs: &jobs, qos: qos,
      scheduling: scheduling
    ) {
    case .admitted(let token):
      return .admitted(token)
    case .processTerminated:
      _ = freeze.removeThread(id)
      return .processTerminated
    case .jobLimitExceeded:
      _ = freeze.removeThread(id)
      return .jobLimitExceeded
    case .qosCeilingExceeded:
      _ = freeze.removeThread(id)
      return .qosCeilingExceeded
    case .invalidThread:
      _ = freeze.removeThread(id)
      return .invalidThread
    case .invalidQoS:
      _ = freeze.removeThread(id)
      return .invalidQoS
    case .inconsistentMachineState:
      _ = freeze.removeThread(id)
      return .inconsistentMachineState
    case .duplicateIdentifier:
      _ = freeze.removeThread(id)
      return .duplicateIdentifier
    case .capacityExhausted:
      _ = freeze.removeThread(id)
      return .executionCapacityExhausted
    case .unownedMemory:
      _ = freeze.removeThread(id)
      return .unownedMemory
    }
  }

  /// Admit a user-memory-backed thread atomically across memory ownership,
  /// execution membership and freeze ownership. The memory proof runs before
  /// either membership owner consumes state, so `.unownedMemory` leaves freeze
  /// capacity and process width untouched. Fused kernel-created reservations
  /// use `admitThreadWithFreeze` after their machine owner has established the
  /// equivalent ownership by construction.
  public mutating func admitThreadWithFreezeAndMemoryOwnership(
    id: UInt64,
    contract: ThreadCreateContract,
    runtime: ThreadRuntimeState,
    jobs: inout JobTable,
    freeze: inout JobFreezeController,
    qos: UInt8 = 2,
    scheduling: ThreadSchedulingContract = .default,
    memoryOwnsGuardedUserStack: (UInt64, UInt64, UInt64) -> Bool,
    memoryOwnsWritableControlBlock: (UInt64) -> Bool
  ) -> FreezeExecutionAdmissionOutcome {
    guard memoryOwnsGuardedUserStack(
      contract.userStackBase, contract.userStackBytes, contract.userGuardBytes),
      memoryOwnsWritableControlBlock(contract.tcb)
    else { return .unownedMemory }
    return admitThreadWithFreeze(
      id: id, contract: contract, runtime: runtime, jobs: &jobs, freeze: &freeze, qos: qos,
      scheduling: scheduling)
  }

  /// Accept public direct-kill authority while treating a member committed
  /// to a freeze user-return stop as already at the architectural safe point.
  /// Such a thread cannot execute another user instruction, so it ends and
  /// debits process membership immediately instead of being scheduled merely
  /// to rediscover the boundary. Its stopped freeze registration is erased in
  /// the same edge so thaw cannot release an ended thread. A thread anywhere
  /// else keeps the ordinary stopping/completion protocol. As with the
  /// unfrozen direct-kill edge, created-not-started, already-stopping, ended
  /// and process-exiting generations are refused before mutation.
  public mutating func requestDirectThreadKillWithFreeze(
    _ token: ThreadExecutionToken,
    resources: ProcessResourceSummary,
    jobs: inout JobTable,
    freeze: inout JobFreezeController
  ) -> ProcessExecutionDirectKillOutcome {
    requestDirectThreadKill(
      token, resources: resources, jobs: &jobs,
      alreadyAtSafePoint: { candidate in
        let location = freeze.location(of: candidate.id)
        guard location == .stoppedAtUserReturn || location == .stoppedAtTerminalUserReturn else {
          return false
        }
        // An ended thread must never be released by a later thaw or dispatched
        // again after terminal standing. Ownership is erased in the same edge;
        // drain removal remains idempotent.
        _ = freeze.removeThread(candidate.id)
        return true
      })
  }

  /// Evaluate the exact boundary immediately before user execution resumes.
  /// Kill/process-termination authority has precedence: a thread in
  /// `stopping` is already at an architecture-approved safe point here, so it
  /// ends rather than entering the freeze controller's stopped set. Only a
  /// thread still runnable may be frozen at this boundary.
  public mutating func returnToUserWithFreeze(
    _ token: ThreadExecutionToken,
    resources: ProcessResourceSummary,
    freeze: inout JobFreezeController,
    jobs: inout JobTable,
    installStop: (UInt64) -> Bool
  ) -> FreezeUserReturnOutcome {
    guard let snapshot = threadSnapshot(of: token) else { return .invalidToken }
    switch snapshot.phase {
    case .stopping:
      switch completeThreadStop(token, resources: resources, jobs: &jobs) {
      case .ended(let processEmpty, let termination):
        return .stopCompleted(processEmpty: processEmpty, termination: termination)
      case .invalidToken:
        return .invalidToken
      case .badState:
        return .badState
      case .alreadyStopping:
        return .inconsistentThreadAccounting
      case .alreadyEnded:
        return .alreadyEnded
      case .inconsistentProcessMembership:
        return .inconsistentThreadAccounting
      case .inconsistentThreadAccounting:
        return .inconsistentThreadAccounting
      case .inconsistentRealtimeAccounting:
        return .inconsistentThreadAccounting
      }
    case .running:
      // Terminal job standing is irreversible death-adjacent evidence and
      // must win even over process suspension. Ordinary freeze policy does
      // not need a registration while the process-local veto already prevents
      // dispatch; if the job is still frozen when resume later reaches this
      // same boundary, the freeze owner commits its stop then.
      if isSuspended, !jobs.isTerminal(job) {
        return .heldByProcessSuspension
      }
      switch freeze.returnToUser(token.id, in: jobs, installStop: installStop) {
      case .resumed:
        return .resumed
      case .stoppedByFreeze:
        return .stoppedByFreeze
      case .stoppedByTermination:
        return .stoppedByTermination
      case .stopNotificationFailed:
        return .stopNotificationFailed
      case .invalid:
        return .inconsistentFreezeState
      }
    case .suspended:
      return .badState
    case .ended:
      return .alreadyEnded
    }
  }

  /// Claim process death while treating every member committed to a freeze
  /// user-return stop as already at its safe point. Such a thread cannot
  /// execute another user instruction, so condemning it must not send it back
  /// through the scheduler merely to rediscover the same boundary. Ending it
  /// also erases the stopped registration, preventing a later thaw from
  /// releasing dead execution state. Other running members keep the ordinary
  /// stopping safe-point protocol.
  public mutating func terminateWithFreeze(
    _ cause: ProcessTerminationReason,
    terminationCode: Int64,
    authorizedWithManage: Bool = true,
    resources: ProcessResourceSummary,
    jobs: inout JobTable,
    freeze: inout JobFreezeController
  ) -> ProcessExecutionTerminationClaim {
    terminate(
      cause, terminationCode: terminationCode,
      authorizedWithManage: authorizedWithManage, resources: resources, jobs: &jobs,
      alreadyAtSafePoint: { token in
        let location = freeze.location(of: token.id)
        guard location == .stoppedAtUserReturn || location == .stoppedAtTerminalUserReturn else {
          return false
        }
        // Removal is part of the same serialized end edge: a later thaw or
        // terminal gate must never release a thread that process termination
        // has already ended.
        _ = freeze.removeThread(token.id)
        return true
      })
  }

  /// Drain machine-resource teardown and erase any remaining freeze ownership
  /// for every slot that successfully retires. A thread ended directly from
  /// `stoppedAtUserReturn` has already been removed so thaw cannot release it;
  /// this drain covers every other end path and is deliberately after the
  /// caller's teardown commit and before registry retirement in the same
  /// serialized edge. Successful retirement cannot leave a stale kernel-global
  /// identifier that would block or poison a later thread's admission. If the
  /// record is already absent, removal is idempotent because the required
  /// terminal state — no freeze ownership — is already true.
  @discardableResult
  public mutating func drainEndedThreadsWithFreeze(
    maximum: Int,
    freeze: inout JobFreezeController,
    teardown: (ThreadExecutionToken) -> Bool
  ) -> ThreadRetirementDrain {
    drainEndedThreads(maximum: maximum) { token in
      guard teardown(token) else { return false }
      _ = freeze.removeThread(token.id)
      return true
    }
  }

  /// Drain ended members with exact resource-class progress while erasing
  /// freeze registrations as part of the kernel-resource commit edge. Freeze
  /// ownership is scheduler/kernel execution state, never user memory, so it
  /// is removed after `releaseKernelResources` commits and before any user
  /// stack/TLS edge. Removal is idempotent: an end path that already erased
  /// the registration has reached the same required terminal state. The
  /// end-cause user-memory rule is unchanged — cooperative exit and creation
  /// rollback can reclaim per-thread user resources, while noncooperative
  /// death retains them for process address-space teardown.
  @discardableResult
  public mutating func drainEndedThreadResourcesWithFreeze(
    maximum: Int,
    freeze: inout JobFreezeController,
    releaseKernelResources: (ThreadExecutionToken) -> Bool,
    releaseUserResources: (ThreadExecutionToken) -> Bool
  ) -> ThreadResourceTeardownDrain {
    drainEndedThreadResources(
      maximum: maximum,
      releaseKernelResources: { token in
        guard releaseKernelResources(token) else { return false }
        _ = freeze.removeThread(token.id)
        return true
      },
      releaseUserResources: releaseUserResources)
  }
}
