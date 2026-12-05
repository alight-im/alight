import TarwinABI
import TarwinSyscallExact

/// Why the memory facts supplied for a section 11.3 thread stack are not
/// admissible. All failures are user input failures (`InvalidArgument`) at
/// `Thread.create`; none is a resource failure.
public enum ThreadStackMemoryIssue: Equatable, Sendable {
  case emptyStack
  case guardTooSmall
  case guardAddressUnderflow
  case guardDoesNotEndBelowStack
  case guardOutsideUserRange(UserSpanRefusal)
  case stackOutsideUserRange(UserSpanRefusal)
}

public enum ThreadStackMemoryAssessment: Equatable, Sendable {
  case valid
  case refused(ThreadStackMemoryIssue)
}

/// Validate the edge facts of a thread stack and the guard region below it.
/// `guardEnd` is the first address after the guard mapping. It must not be
/// above `stackBase`; adjacency is a property of the Memory mapping rather
/// than something this validator invents. The guard itself is inaccessible,
/// but it still occupies user addresses, so the whole guard must lie inside
/// the process's user range. The stack is byte-granular here because section
/// 11.3 imposes no alignment beyond what the Memory object and architecture
/// port already impose.
public func assessThreadStackMemory(
  stackBase: UInt64,
  stackByteCount: UInt64,
  guardByteCount: UInt64,
  guardEnd: UInt64,
  userRange: Range<UInt64>
) -> ThreadStackMemoryAssessment {
  guard stackByteCount != 0 else { return .refused(.emptyStack) }
  guard guardByteCount >= 64 * 1024 else { return .refused(.guardTooSmall) }
  guard guardByteCount <= guardEnd else { return .refused(.guardAddressUnderflow) }
  guard guardEnd <= stackBase else { return .refused(.guardDoesNotEndBelowStack) }
  let guardBase = guardEnd - guardByteCount
  switch assessUserByteSpan(
    address: guardBase, byteCount: guardByteCount, userRange: userRange)
  {
  case .valid:
    break
  case .zeroLengthNoAccess:
    // The minimum guard is nonzero, so this cannot describe valid user input.
    return .refused(.guardOutsideUserRange(.emptyUserRange))
  case .refused(let refusal):
    return .refused(.guardOutsideUserRange(refusal))
  }
  switch assessUserByteSpan(
    address: stackBase, byteCount: stackByteCount, userRange: userRange)
  {
  case .valid:
    return .valid
  case .zeroLengthNoAccess:
    return .refused(.emptyStack)
  case .refused(let refusal):
    return .refused(.stackOutsideUserRange(refusal))
  }
}

/// The payload size of a user shadow stack before architecture-page rounding.
/// Section 11.3 requires one eighth of the thread stack, rounded up to whole
/// bytes, with a floor of 16 KiB; guard pages are additional and therefore do
/// not enter this value. The calculation is overflow-free for every u64 stack
/// size.
public func threadShadowStackPayloadByteCount(stackByteCount: UInt64) -> UInt64 {
  let eighth = stackByteCount / 8 + (stackByteCount % 8 == 0 ? 0 : 1)
  return max(eighth, 16 * 1024)
}

/// The lifecycle states relevant to `Thread.start`. Creation always produces
/// `suspended`; the state is a kernel fact, never user-supplied input.
public enum ThreadRunState: Equatable, Sendable {
  case suspended
  case running
  case stopped
  case exited
}

public enum ThreadStartAdmission: Equatable, Sendable {
  case start
  case badState
}

/// `Thread.start` admits exactly the created-suspended edge. Starting a
/// running, stopped or already exited thread is `BadState`: the handle may
/// still name the thread object, but it does not name a thread that can be
/// started again.
public func admitThreadStart(_ state: ThreadRunState) -> ThreadStartAdmission {
  switch state {
  case .suspended:
    .start
  case .running, .stopped, .exited:
    .badState
  }
}

/// The terminal causes section 11.5 names. There is no ordering priority
/// between causes: the first one that successfully claims termination owns
/// the single termination transition.
public enum ProcessTerminationCause: UInt8, Equatable, Sendable {
  case lastThreadExit = 0
  case processExitCall = 1
  case manageKill = 2
  case jetsam = 3
}

public enum ProcessTerminationClaim: Equatable, Sendable {
  case first(ProcessTerminationCause)
  case superseded(first: ProcessTerminationCause, loser: ProcessTerminationCause)
}

/// Exactly-once oracle for process termination. This type is deliberately
/// small and value-like: the production kernel keeps the same bit in its
/// process state, while tests can race every pair of causes without needing
/// process objects. There is no reset; a process never becomes unterminated.
public struct ProcessTerminationOracle: Equatable, Sendable {
  private var winner: ProcessTerminationCause?

  public init() {}

  public mutating func claim(_ cause: ProcessTerminationCause) -> ProcessTerminationClaim {
    if let winner {
      return .superseded(first: winner, loser: cause)
    }
    winner = cause
    return .first(cause)
  }

  public var terminationCause: ProcessTerminationCause? { winner }
  public var isTerminated: Bool { winner != nil }
}

public enum ProcessTerminationStep: UInt8, Equatable, Sendable {
  case closeHandles = 0
  case releaseMemory = 1
  case notifyObservers = 2
  case updateJobAccounting = 3
}

/// The externally visible cleanup order of section 11.5. Observers must not
/// observe `TERMINATED` before the process's handles and memory have already
/// been released, and the job's accounting is the final publication step.
public func processTerminationPlan() -> [ProcessTerminationStep] {
  [.closeHandles, .releaseMemory, .notifyObservers, .updateJobAccounting]
}

/// The return-to-user edge after a syscall or interrupt. Freeze is not a
/// syscall cancellation and does not rewrite the call result: the completed
/// kernel work remains complete, but the thread is held at the freeze gate
/// instead of resuming user execution. Termination is stronger than freeze;
/// a terminating thread has no user result at all.
public enum UserReturnAdmission: Equatable, Sendable {
  case resumeUser
  case holdAtFreezeGate
  case terminateNoUserReturn
}

public func admitReturnToUser(
  processTerminating: Bool, jobFrozen: Bool
) -> UserReturnAdmission {
  if processTerminating { return .terminateNoUserReturn }
  if jobFrozen { return .holdAtFreezeGate }
  return .resumeUser
}

/// Whether a process-exiting thread contributes to last-thread termination.
/// Suspended threads count as threads until they exit or are terminated: a
/// process cannot be kept alive merely by never starting one, nor die early
/// because a running thread temporarily sits in a syscall.
public enum ProcessThreadCountEvent: Equatable, Sendable {
  case created
  case exited
}

public enum ProcessThreadCountEffect: Equatable, Sendable {
  case threadCount(Int)
  case lastThreadExited
  case invalidCountTransition
}

/// Apply one thread-count transition with exact nonnegative arithmetic. The
/// count is a count of live threads, not running threads; freeze, parking and
/// migration do not change it.
public func applyProcessThreadCount(
  _ count: Int, event: ProcessThreadCountEvent
) -> ProcessThreadCountEffect {
  switch event {
  case .created:
    guard count < Int.max else { return .invalidCountTransition }
    return .threadCount(count + 1)
  case .exited:
    if count == 1 { return .lastThreadExited }
    if count > 1 { return .threadCount(count - 1) }
    return .invalidCountTransition
  }
}
