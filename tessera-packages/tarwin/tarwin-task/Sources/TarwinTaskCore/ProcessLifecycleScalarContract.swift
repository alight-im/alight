/// Canonical scalar input of the process lifecycle calls in Tarwin §11.
/// `Process.current` has zero-width input; `Process.exit` carries one exit
/// code word; `Process.kill`, `Process.suspend`, `Process.resume` and the
/// train-private `Process.start` each carry one opaque process handle word.
///
/// This contract owns only width and field order. The bit pattern of an exit
/// code is exact signed scalar evidence, while every handle-like word remains
/// opaque object-owner evidence: handle existence, type, Manage rights,
/// process state and termination authority are proved after scalar assessment.
/// Centralizing even these small shapes keeps malformed input from consuming
/// object or scheduler authority merely to discover the public word count.
public enum ProcessLifecycleScalarOperation: Equatable, Sendable {
  /// `Process.current()`.
  case current
  /// `Process.exit(code)`. The stored value is the exact two's-complement
  /// signed interpretation of the input word.
  case exit(code: Int64)
  /// `Process.kill(process)`.
  case kill(process: UInt64)
  /// `Process.suspend(process)`.
  case suspend(process: UInt64)
  /// `Process.resume(process)`.
  case resume(process: UInt64)
  /// Train-private `Process.start(process)`.
  case start(process: UInt64)
}

/// Total scalar assessment of one process lifecycle invocation. Refusal means
/// malformed scalar input only; it never encodes object, authorization or
/// process-state failure.
public enum ProcessLifecycleScalarAssessment: Equatable, Sendable {
  case valid(ProcessLifecycleScalarOperation)
  case refused
}

/// Namespace for exact process lifecycle scalar shapes.
public enum ProcessLifecycleScalarContract {
  public static let zeroArgumentCount = 0
  public static let oneArgumentCount = 1

  /// Assess exact zero-word `Process.current` input.
  public static func assessCurrent(
    words: UnsafeBufferPointer<UInt64>
  ) -> ProcessLifecycleScalarAssessment {
    words.isEmpty ? .valid(.current) : .refused
  }

  /// Assess exact one-word `Process.exit` input. Every bit pattern is a valid
  /// signed exit code; whether the calling process may exit is not scalar
  /// evidence.
  public static func assessExit(
    words: UnsafeBufferPointer<UInt64>
  ) -> ProcessLifecycleScalarAssessment {
    guard words.count == oneArgumentCount else { return .refused }
    return .valid(.exit(code: Int64(bitPattern: unsafe words[0])))
  }

  /// Assess exact one-word `Process.kill` input. The process handle remains
  /// opaque at this boundary.
  public static func assessKill(
    words: UnsafeBufferPointer<UInt64>
  ) -> ProcessLifecycleScalarAssessment {
    guard words.count == oneArgumentCount else { return .refused }
    return .valid(.kill(process: unsafe words[0]))
  }

  /// Assess exact one-word `Process.suspend` input. The process handle
  /// remains opaque at this boundary.
  public static func assessSuspend(
    words: UnsafeBufferPointer<UInt64>
  ) -> ProcessLifecycleScalarAssessment {
    guard words.count == oneArgumentCount else { return .refused }
    return .valid(.suspend(process: unsafe words[0]))
  }

  /// Assess exact one-word `Process.resume` input. The process handle
  /// remains opaque at this boundary.
  public static func assessResume(
    words: UnsafeBufferPointer<UInt64>
  ) -> ProcessLifecycleScalarAssessment {
    guard words.count == oneArgumentCount else { return .refused }
    return .valid(.resume(process: unsafe words[0]))
  }

  /// Assess exact one-word train-private `Process.start` input. The process
  /// handle remains opaque object-owner evidence.
  public static func assessStart(
    words: UnsafeBufferPointer<UInt64>
  ) -> ProcessLifecycleScalarAssessment {
    guard words.count == oneArgumentCount else { return .refused }
    return .valid(.start(process: unsafe words[0]))
  }

  /// Write one valid operation in its exact public argument-word order. The
  /// output width must equal the operation's complete scalar width; false is
  /// returned before writing word one when it does not.
  @discardableResult
  public static func writeArguments(
    _ operation: ProcessLifecycleScalarOperation,
    into output: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    switch operation {
    case .current:
      return output.isEmpty
    case .exit(let code):
      guard output.count == oneArgumentCount else { return false }
      output[0] = UInt64(bitPattern: code)
      return true
    case .kill(let process), .suspend(let process), .resume(let process),
      .start(let process):
      guard output.count == oneArgumentCount else { return false }
      output[0] = process
      return true
    }
  }
}
