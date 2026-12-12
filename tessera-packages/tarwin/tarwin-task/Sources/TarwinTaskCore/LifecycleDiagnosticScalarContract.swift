/// Canonical scalar input of the process-lifecycle diagnostic calls in
/// Tarwin §11. `Debug.break` and `Debug.isAttached` have zero-width input;
/// `Crash.setReporter` carries one opaque channel handle word.
///
/// The scalar edge owns only exact width and field order. Reporter channel
/// existence, type, Write rights, crash entitlement, process state and
/// registration storage remain object and lifecycle-owner proofs; debugger
/// attachment state remains debug-machine evidence. Centralizing the shape
/// keeps malformed input ahead of those authorities without moving their
/// semantics into this byte-free contract.
public enum LifecycleDiagnosticScalarOperation: Equatable, Sendable {
  /// `Crash.setReporter(channel)`.
  case setCrashReporter(channel: UInt64)
  /// `Debug.break()`.
  case debugBreak
  /// `Debug.isAttached()`.
  case debugIsAttached
}

/// Total scalar assessment of one lifecycle diagnostic invocation. Refusal
/// means malformed scalar input only; it never encodes object, entitlement,
/// attachment or registration failure.
public enum LifecycleDiagnosticScalarAssessment: Equatable, Sendable {
  case valid(LifecycleDiagnosticScalarOperation)
  case refused
}

/// Namespace for exact lifecycle diagnostic scalar shapes.
public enum LifecycleDiagnosticScalarContract {
  public static let zeroArgumentCount = 0
  public static let oneArgumentCount = 1

  /// Assess exact one-word `Crash.setReporter` input. The channel handle is
  /// deliberately opaque here because zero may still be object-owner invalid
  /// handle evidence rather than a scalar-domain violation.
  public static func assessSetCrashReporter(
    words: UnsafeBufferPointer<UInt64>
  ) -> LifecycleDiagnosticScalarAssessment {
    guard words.count == oneArgumentCount else { return .refused }
    return .valid(.setCrashReporter(channel: unsafe words[0]))
  }

  /// Assess exact zero-word `Debug.break` input.
  public static func assessDebugBreak(
    words: UnsafeBufferPointer<UInt64>
  ) -> LifecycleDiagnosticScalarAssessment {
    words.isEmpty ? .valid(.debugBreak) : .refused
  }

  /// Assess exact zero-word `Debug.isAttached` input.
  public static func assessDebugIsAttached(
    words: UnsafeBufferPointer<UInt64>
  ) -> LifecycleDiagnosticScalarAssessment {
    words.isEmpty ? .valid(.debugIsAttached) : .refused
  }

  /// Write one valid operation in its exact public argument-word order. The
  /// output width must equal the operation's complete scalar width; false is
  /// returned before writing word one when it does not.
  @discardableResult
  public static func writeArguments(
    _ operation: LifecycleDiagnosticScalarOperation,
    into output: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    switch operation {
    case .setCrashReporter(let channel):
      guard output.count == oneArgumentCount else { return false }
      output[0] = channel
      return true
    case .debugBreak, .debugIsAttached:
      return output.isEmpty
    }
  }
}
