import TarwinSyscallExact

/// Independent mutable-evidence oracle for `System.info` after EX-269
/// has validated topic, version and the exact output span. The versioned
/// record is implementation data, but its production/copy order is externally
/// meaningful: the kernel materializes the complete record in scratch before
/// deciding that caller capacity is too small, and no partial record is ever
/// written.

/// The fault-recoverable user write of the validated output extent. Shape
/// validation has already happened; this is only memory-access evidence.
public enum SystemInfoUserWriteEvidence: Equatable, Sendable {
  case written
  case faulted
}

public enum SystemInfoControlOutcome: Equatable, Sendable {
  case answered(bytesWritten: UInt64)
  case bufferTooSmall(requiredBytes: UInt64)
  case refused(SyscallErrorCode)
}

public enum SystemInfoControlStep: Equatable, Sendable {
  case validateTopicVersionAndOutputSpan
  case materializeVersionedRecord
  case compareCallerCapacity
  case writeVersionedRecord
}

public struct SystemInfoControlPlan: Equatable, Sendable {
  public var outcome: SystemInfoControlOutcome
  public var steps: [SystemInfoControlStep]

  public init(outcome: SystemInfoControlOutcome, steps: [SystemInfoControlStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate one valid fixed System.info input. `validatedBytes` is the exact
/// min(available, required) extent proved by the operand-shape oracle. The
/// topic snapshot is made before the capacity decision even when the caller
/// cannot receive it; capacity smaller than the versioned record answers
/// BufferTooSmall with the complete required size and performs no user write.
public func assessSystemInfoControlWire(
  operand: SystemInfoWireAssessment,
  write: SystemInfoUserWriteEvidence
) -> SystemInfoControlPlan {
  var steps: [SystemInfoControlStep] = [.validateTopicVersionAndOutputSpan]
  guard case .valid(_, let requiredBytes, let validatedBytes) = operand else {
    return SystemInfoControlPlan(outcome: .refused(.invalidArgument), steps: steps)
  }

  steps.append(.materializeVersionedRecord)
  steps.append(.compareCallerCapacity)
  guard validatedBytes == requiredBytes else {
    return SystemInfoControlPlan(
      outcome: .bufferTooSmall(requiredBytes: requiredBytes), steps: steps)
  }

  steps.append(.writeVersionedRecord)
  guard write == .written else {
    return SystemInfoControlPlan(outcome: .refused(.invalidArgument), steps: steps)
  }
  return SystemInfoControlPlan(
    outcome: .answered(bytesWritten: requiredBytes), steps: steps)
}
