/// Canonical scalar input of the job lifecycle control calls in Tarwin §11.
/// `Job.kill`, `Job.freeze` and `Job.thaw` each carry exactly one job handle
/// word. The scalar edge owns only width and field order.
///
/// The job word is deliberately opaque at this boundary. Zero, type, Manage
/// rights, tree membership and object state are object-owner evidence with
/// their own public error mapping, not malformed scalar input. Terminal
/// standing, inherited freeze state, member kicks and exact-once tree
/// mutation likewise remain job-owner behavior. Centralizing even this small
/// shape keeps malformed input ahead of object authority and prevents the
/// lifecycle provider from privately restating public argument width.
public enum JobLifecycleScalarOperation: Equatable, Sendable {
  /// `Job.kill(job)`.
  case kill(job: UInt64)
  /// `Job.freeze(job)`.
  case freeze(job: UInt64)
  /// `Job.thaw(job)`.
  case thaw(job: UInt64)
}

/// Total scalar assessment of one job lifecycle control invocation. Refusal
/// means malformed scalar width only; it never encodes object, rights or
/// job-state failure.
public enum JobLifecycleScalarAssessment: Equatable, Sendable {
  case valid(JobLifecycleScalarOperation)
  case refused
}

/// Namespace for exact job lifecycle scalar shapes.
public enum JobLifecycleScalarContract {
  public static let argumentCount = 1

  /// Assess exact one-word `Job.kill` input. The handle remains opaque
  /// object-owner evidence.
  public static func assessKill(
    words: UnsafeBufferPointer<UInt64>
  ) -> JobLifecycleScalarAssessment {
    guard words.count == argumentCount else { return .refused }
    return .valid(.kill(job: unsafe words[0]))
  }

  /// Assess exact one-word `Job.freeze` input. The handle remains opaque
  /// object-owner evidence.
  public static func assessFreeze(
    words: UnsafeBufferPointer<UInt64>
  ) -> JobLifecycleScalarAssessment {
    guard words.count == argumentCount else { return .refused }
    return .valid(.freeze(job: unsafe words[0]))
  }

  /// Assess exact one-word `Job.thaw` input. The handle remains opaque
  /// object-owner evidence.
  public static func assessThaw(
    words: UnsafeBufferPointer<UInt64>
  ) -> JobLifecycleScalarAssessment {
    guard words.count == argumentCount else { return .refused }
    return .valid(.thaw(job: unsafe words[0]))
  }

  /// Write one valid operation in its exact public argument-word order. The
  /// output width must be exactly one; false is returned before writing the
  /// word when it is not, so a malformed destination cannot expose a prefix
  /// as a complete job-control input.
  @discardableResult
  public static func writeArguments(
    _ operation: JobLifecycleScalarOperation,
    into output: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    guard output.count == argumentCount else { return false }
    switch operation {
    case .kill(let job), .freeze(let job), .thaw(let job):
      output[0] = job
      return true
    }
  }
}
