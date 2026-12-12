import TarwinSyscallExact

/// Independent mutable-evidence oracle for synchronous `Thread.sleep`. Every
/// deadline bit pattern is valid input; the mutable transaction is the exact
/// private-key queue arming, deadline sample, scheduler-block publication and
/// terminal park reason. The wait-table implementation remains evidence.

/// Terminal reason returned by the scheduler park primitive for an armed
/// sleep. Timeout and even a spurious non-cancellation wake are successful
/// sleep completion at this provider boundary; cancellation alone is the
/// Cancelled wire error.
public enum ThreadSleepTerminalEvidence: Equatable, Sendable {
  case woken
  case timeout
  case cancelled
}

public struct ThreadSleepControlEvidence: Equatable, Sendable {
  public var threadSlotValid: Bool
  /// Whether the serialized clock sample is before the deadline. The
  /// infinite deadline always passes this edge.
  public var deadlineOpen: Bool
  /// Both the sleeper's unpublished state and nonzero remaining serial
  /// supply. Either failure reaches the production provider as its uniform
  /// false result.
  public var sleeperAndSerialAvailable: Bool
  public var ticketSerial: UInt64
  public var terminal: ThreadSleepTerminalEvidence

  public init(
    threadSlotValid: Bool,
    deadlineOpen: Bool,
    sleeperAndSerialAvailable: Bool,
    ticketSerial: UInt64,
    terminal: ThreadSleepTerminalEvidence
  ) {
    self.threadSlotValid = threadSlotValid
    self.deadlineOpen = deadlineOpen
    self.sleeperAndSerialAvailable = sleeperAndSerialAvailable
    self.ticketSerial = ticketSerial
    self.terminal = terminal
  }
}

public enum ThreadSleepControlOutcome: Equatable, Sendable {
  /// Nil ticket serial means the deadline was already expired and no wait
  /// was published. A value is the exact armed sleep that later completed.
  case slept(ticketSerial: UInt64?)
  case refused(SyscallErrorCode)
}

public enum ThreadSleepControlStep: Equatable, Sendable {
  case validateOpaqueDeadlineWord
  case inspectThreadSlot
  case sampleDeadlineUnderPrivateKeyLock
  case inspectSleeperAndSerial
  case appendPrivateSleep
  case publishSchedulerBlock
  case parkUntilTerminalEnd
}

public struct ThreadSleepControlPlan: Equatable, Sendable {
  public var outcome: ThreadSleepControlOutcome
  public var steps: [ThreadSleepControlStep]

  public init(outcome: ThreadSleepControlOutcome, steps: [ThreadSleepControlStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate Thread.sleep. A deadline already reached is success before any
/// sleeper publication. Otherwise the sleeper uses a private odd-offset key
/// no address wake can reach, the scheduler block is published atomically
/// with insertion, and only a cancelled terminal park is a wire refusal.
public func assessThreadSleepControlWire(
  evidence: ThreadSleepControlEvidence
) -> ThreadSleepControlPlan {
  var steps: [ThreadSleepControlStep] = [
    .validateOpaqueDeadlineWord, .inspectThreadSlot,
  ]
  guard evidence.threadSlotValid else {
    return ThreadSleepControlPlan(outcome: .refused(.cancelled), steps: steps)
  }

  steps.append(.sampleDeadlineUnderPrivateKeyLock)
  guard evidence.deadlineOpen else {
    return ThreadSleepControlPlan(outcome: .slept(ticketSerial: nil), steps: steps)
  }

  steps.append(.inspectSleeperAndSerial)
  guard evidence.sleeperAndSerialAvailable else {
    return ThreadSleepControlPlan(outcome: .refused(.cancelled), steps: steps)
  }

  steps.append(.appendPrivateSleep)
  steps.append(.publishSchedulerBlock)
  steps.append(.parkUntilTerminalEnd)
  if evidence.terminal == .cancelled {
    return ThreadSleepControlPlan(outcome: .refused(.cancelled), steps: steps)
  }
  return ThreadSleepControlPlan(
    outcome: .slept(ticketSerial: evidence.ticketSerial), steps: steps)
}
