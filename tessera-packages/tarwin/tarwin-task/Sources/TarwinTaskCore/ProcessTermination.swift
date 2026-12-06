public enum ProcessTerminationReason: UInt8, Equatable, Sendable {
  case lastThreadExited
  case processExit
  case killedWithManage
  case crashed
  case jobKilled
  case jetsam
}

public struct ProcessResourceSummary: Equatable, Sendable {
  public let handlesToClose: UInt32
  public let memoryBytesToRelease: UInt64
  public let observersToNotify: UInt32
  public let job: UInt64

  public init?(handlesToClose: UInt32, memoryBytesToRelease: UInt64, observersToNotify: UInt32, job: UInt64) {
    guard job != 0 else { return nil }
    self.handlesToClose = handlesToClose
    self.memoryBytesToRelease = memoryBytesToRelease
    self.observersToNotify = observersToNotify
    self.job = job
  }
}

public struct ProcessTerminationEffects: Equatable, Sendable {
  public let reason: ProcessTerminationReason
  /// The exact user-visible termination code published with the process's
  /// terminal state. A voluntary last-thread exit carries that thread's code;
  /// `Process.exit` carries its caller's code; a crash carries the runtime
  /// fault code. Kills and jetsam use zero because no user exit ran.
  public let exitCode: Int64
  public let handlesClosed: UInt32
  public let memoryBytesReleased: UInt64
  public let observersTerminated: UInt32
  public let jobAccountingUpdatedFor: UInt64

  public init(reason: ProcessTerminationReason, exitCode: Int64, resources: ProcessResourceSummary) {
    self.reason = reason
    self.exitCode = exitCode
    handlesClosed = resources.handlesToClose
    memoryBytesReleased = resources.memoryBytesToRelease
    observersTerminated = resources.observersToNotify
    jobAccountingUpdatedFor = resources.job
  }
}


/// One externally visible termination-effect step. The kernel object owner
/// performs these effects in declaration order; no later effect may run while
/// an earlier one is still uncommitted.
public enum ProcessTerminationStep: UInt8, Equatable, Sendable {
  case closeHandles
  case releaseMemory
  case notifyObservers
  case updateJobAccounting
}

public enum ProcessTerminationCommitResult: Equatable, Sendable {
  case notTerminated
  case pending(ProcessTerminationStep)
  case complete
}

private enum ProcessTerminationCommitProgress: UInt8, Equatable, Sendable {
  case closeHandles
  case releaseMemory
  case notifyObservers
  case updateJobAccounting
  case complete
}

/// Once-only termination state for one live process. Authorization and the
/// mechanism that closes objects are outside this value; the contract does
/// not produce partial effects, repeat TERMINATED, or allow kill without the
/// Manage right.
public enum ThreadExitResult: Equatable, Sendable {
  case invalid
  case stillLive
  case terminated(ProcessTerminationEffects)
}

public struct ProcessTerminationContract: Equatable, Sendable {
  public let process: UInt64
  private var liveThreads: UInt32
  private var effects: ProcessTerminationEffects?
  private var commitProgress: ProcessTerminationCommitProgress = .closeHandles

  public init?(process: UInt64, initialThreads: UInt32) {
    guard process != 0, initialThreads != 0 else { return nil }
    self.process = process
    liveThreads = initialThreads
  }

  public var isTerminated: Bool { effects != nil }
  public var termination: ProcessTerminationEffects? { effects }

  /// Whether the mandated termination effects have all committed. A claimed
  /// process whose close, memory-release, observer or accounting step is still
  /// pending is already dying at the execution boundary, but it is not yet the
  /// fully terminated public state because observers and job accounting have
  /// not necessarily seen the terminal edge.
  public var terminationEffectsCommitted: Bool { commitProgress == .complete }

  /// Number of thread execution slots still counted as live process
  /// membership. A death claim withdraws all remaining membership atomically
  /// even while condemned threads still owe execution safe points; before that
  /// claim, each ended thread is removed here immediately even while its kernel
  /// resources await bounded teardown.
  public var liveThreadCount: UInt32 { liveThreads }

  /// Whether another thread can join the process without overflowing the
  /// fixed accounting width or creating membership after death.
  public var canCreateThread: Bool { effects == nil && liveThreads != .max }

  private mutating func finish(
    _ reason: ProcessTerminationReason, exitCode: Int64, resources: ProcessResourceSummary
  ) -> ProcessTerminationEffects? {
    guard effects == nil else { return nil }
    let value = ProcessTerminationEffects(reason: reason, exitCode: exitCode, resources: resources)
    effects = value
    liveThreads = 0
    return value
  }

  public mutating func threadCreated() -> Bool {
    guard canCreateThread else { return false }
    liveThreads += 1
    return true
  }

  /// Undo a still-unpublished creation increment after the execution-registry
  /// half of thread creation refuses the thread. This is composition-internal
  /// atomic rollback, not thread death: no termination cause is created and no
  /// observer can have seen the unpublished thread.
  @discardableResult
  mutating func threadCreationRolledBack() -> Bool {
    guard effects == nil, liveThreads != 0 else { return false }
    liveThreads -= 1
    return true
  }

  /// One live thread execution slot has ended before any external process
  /// death claim. When this was the process's last live thread the process
  /// itself terminates; an earlier end is successful but produces no
  /// termination effects. `exitCode` is the ended thread's terminal code:
  /// exact for voluntary `Thread.exit` and zero for a kill or another end
  /// that ran no user exit path.
  @discardableResult
  public mutating func threadEnded(
    exitCode: Int64, resources: ProcessResourceSummary
  ) -> ThreadExitResult {
    guard effects == nil, liveThreads != 0 else { return .invalid }
    liveThreads -= 1
    if liveThreads != 0 { return .stillLive }
    guard let value = finish(.lastThreadExited, exitCode: exitCode, resources: resources) else {
      return .invalid
    }
    return .terminated(value)
  }

  /// The last voluntarily exiting thread terminates the process with that
  /// thread's exact exit code. This is the voluntary-exit spelling of the
  /// exact thread-end accounting edge; killed and safe-point-ended threads
  /// use `threadEnded` through their owning execution composition.
  @discardableResult
  public mutating func threadExited(
    code: Int64, resources: ProcessResourceSummary
  ) -> ThreadExitResult {
    threadEnded(exitCode: code, resources: resources)
  }

  /// `Process.exit` claims death with the exact caller-supplied code. The
  /// code is immutable once the first claimant wins; a racing later cause
  /// cannot rewrite it.
  public mutating func exit(code: Int64, resources: ProcessResourceSummary) -> ProcessTerminationEffects? {
    finish(.processExit, exitCode: code, resources: resources)
  }

  public mutating func kill(authorizedWithManage: Bool, resources: ProcessResourceSummary) -> ProcessTerminationEffects? {
    guard authorizedWithManage else { return nil }
    return finish(.killedWithManage, exitCode: 0, resources: resources)
  }

  /// An unhandled exception claims the process with the TIR runtime code or
  /// other exact fault code carried by the crash report. As with every
  /// termination cause there is no priority ordering: only the first claimant
  /// publishes effects, and a later exit, kill, job kill or jetsam changes
  /// neither the cause nor its code.
  public mutating func crash(code: Int64, resources: ProcessResourceSummary) -> ProcessTerminationEffects? {
    finish(.crashed, exitCode: code, resources: resources)
  }

  /// A job kill that reaches a still-live process claims it. Job membership
  /// and kick delivery are outside this value; this is the once-only death
  /// attribution edge those mechanisms use after winning the race. No user
  /// exit ran, so the published exit code is zero.
  public mutating func jobKilled(resources: ProcessResourceSummary) -> ProcessTerminationEffects? {
    finish(.jobKilled, exitCode: 0, resources: resources)
  }

  public mutating func jetsam(resources: ProcessResourceSummary) -> ProcessTerminationEffects? {
    finish(.jetsam, exitCode: 0, resources: resources)
  }

  /// Commit the mandated termination effects in section 11.5 order: close
  /// handles, release memory, notify observers with TERMINATED, then update
  /// the job's accounting. Each closure performs that effect for the count
  /// recorded at termination and returns whether it committed. A refusal
  /// stops the sequence before every later effect; retrying resumes at the
  /// refused step instead of repeating or skipping earlier effects.
  @discardableResult
  public mutating func commitTermination(
    closeHandles: (UInt32) -> Bool,
    releaseMemory: (UInt64) -> Bool,
    notifyObservers: (UInt32) -> Bool,
    updateJobAccounting: (UInt64) -> Bool
  ) -> ProcessTerminationCommitResult {
    guard let effects else { return .notTerminated }
    if commitProgress == .closeHandles {
      guard closeHandles(effects.handlesClosed) else { return .pending(.closeHandles) }
      commitProgress = .releaseMemory
    }
    if commitProgress == .releaseMemory {
      guard releaseMemory(effects.memoryBytesReleased) else { return .pending(.releaseMemory) }
      commitProgress = .notifyObservers
    }
    if commitProgress == .notifyObservers {
      guard notifyObservers(effects.observersTerminated) else { return .pending(.notifyObservers) }
      commitProgress = .updateJobAccounting
    }
    if commitProgress == .updateJobAccounting {
      guard updateJobAccounting(effects.jobAccountingUpdatedFor) else {
        return .pending(.updateJobAccounting)
      }
      commitProgress = .complete
    }
    return .complete
  }
}
